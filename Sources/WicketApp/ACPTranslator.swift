import Foundation

/// An agent through the Agent Client Protocol v1: JSON-RPC 2.0 over stdio. The handshake is `initialize`
/// (with no file system or terminal of Wicket's, so the agent uses its own tools), then `session/new`,
/// or for a follow-up `session/resume` or `session/load`, whichever the agent offers; the history a load
/// replays is dropped, since the screen shows it already. The saved options are then set one at a time
/// in the agent's order, since a model can change what the others offer, and only then is the prompt
/// sent. Antigravity can append Wicket's instructions to its system prompt at each session start.
/// Instructions supplied by `AgentCLI` lead a new session's first prompt if there is no such hook.
/// Answers, tools, options and permission questions stream until the prompt's response gives its stop reason.
struct ACPTranslator: Translator {
  private let descriptor: AgentDescriptor
  private let folder: URL
  private let resume: String?
  private let settings: AgentConfiguration
  private let instructions: String
  private var loadSession = false
  private var canResume = false
  private var canAppendInstructions = false
  private var session: String?
  private var sessionPublished = false
  /// `session/load` is replaying the conversation, which the screen already shows.
  private var replaying = false
  private var options: [AgentConfigOption] = []
  /// All saved choices for this agent, verified again against the final options before prompting.
  private var saved: [String: String] = [:]
  /// Saved choices not yet applied, by option ID.
  private var overrides: [String: String] = [:]
  /// The option a `session/set_config_option` or `session/set_mode` request is setting.
  private var setting: (request: Int, option: String, value: String, legacyMode: Bool)?
  private var queued: String?
  private var promptRequest = 0
  private var nextID = 3
  private var cancelling = false
  /// The turn has reported its ending: nothing else ends it again.
  private var ended = false
  /// Tool calls by ID, as their updates left them: a permission request may name only its ID.
  private var tools: [String: JSONValue] = [:]
  /// `pi-acp` emits its CLI startup banner as an `agent_message_chunk` right after `session/new`.
  private var startupBanner: String?
  /// Messages without an ID of their own are numbered: each tool call starts the next.
  private var segment = 0
  /// The options a permission request offered, by its request ID.
  private var choices: [JSONValue: [JSONValue]] = [:]

  init(
    descriptor: AgentDescriptor, folder: URL, resume: String?, settings: AgentConfiguration,
    instructions: String = ""
  ) {
    self.descriptor = descriptor
    self.folder = folder
    self.resume = resume
    self.settings = settings
    self.instructions = instructions
  }

  /// What `initialize` sends: no file system or terminal of Wicket's.
  static let handshake: [String: JSONValue] = [
    "protocolVersion": .number(1),
    "clientCapabilities": .object(
      "fs", .object("readTextFile", .bool(false), "writeTextFile", .bool(false)),
      "terminal", .bool(false), "auth", .object("terminal", .bool(false))),
    "clientInfo": .object("name", .string("wicket"), "version", .string("1")),
  ]

  static func request(_ id: Int, _ method: String, _ params: [String: JSONValue]) -> JSONValue {
    .object(
      "jsonrpc", .string("2.0"), "id", .number(Double(id)), "method", .string(method), "params",
      .object(params))
  }
  private static func reply(_ id: JSONValue, _ result: JSONValue) -> JSONValue {
    .object("jsonrpc", .string("2.0"), "id", id, "result", result)
  }
  private static func outcome(_ option: String?) -> JSONValue {
    .object(
      "outcome",
      option.map { .object("outcome", .string("selected"), "optionId", .string($0)) }
        ?? .object("outcome", .string("cancelled")))
  }

  /// The options a session reports: its `configOptions`, or its modes from before them as a Mode option.
  /// A select's choices may come in groups; options of other types aren't shown.
  static func options(_ result: JSONValue) -> [AgentConfigOption] {
    let declared: [AgentConfigOption] = result["configOptions"].array.compactMap { option in
      guard let id = option["id"].string, option["type"].string == "select" else { return nil }
      let choices = option["options"].array.flatMap { $0["options"] == .null ? [$0] : $0["options"].array }
      return AgentConfigOption(
        id: id, name: option["name"].string ?? id, description: option["description"].string,
        category: option["category"].string, currentValue: option["currentValue"].string,
        choices: choices.compactMap { choice in
          choice["value"].string.map {
            .init(value: $0, name: choice["name"].string ?? $0, description: choice["description"].string)
          }
        })
    }
    if !declared.isEmpty { return declared }
    let modes = result["modes"]
    guard case .array(let available) = modes["availableModes"], !available.isEmpty else { return [] }
    return [
      AgentConfigOption(
        id: "mode", name: "Mode", category: "mode", currentValue: modes["currentModeId"].string,
        choices: available.compactMap { mode in
          mode["id"].string.map {
            .init(value: $0, name: mode["name"].string ?? $0, description: mode["description"].string)
          }
        }, isLegacyMode: true)
    ]
  }

  mutating func start() -> Step { Step(send: [Self.request(1, "initialize", Self.handshake)]) }

  /// Each process asks one question.
  mutating func prompt(_ text: String, settings: AgentConfiguration) -> Step {
    queued = text
    return advance()
  }

  mutating func receive(_ message: JSONValue) -> Step {
    let id = message["id"]
    if let method = message["method"].string {
      return id == .null
        ? notification(method, message["params"]) : serverRequest(id, method, message["params"])
    }
    let error = message["error"] == .null ? nil : message["error"]
    let failure = Self.errorMessage(error)
    let result = message["result"]
    if id == .number(1) {
      if let error {
        return signedOut(error) ?? end(.failed(failure ?? "\(descriptor.product) didn’t start"))
      }
      guard result["protocolVersion"] == .number(1) else {
        return end(.failed("\(descriptor.product) uses an unsupported ACP version."))
      }
      let capabilities = result["agentCapabilities"]
      loadSession = capabilities["loadSession"].bool
      canResume = capabilities["sessionCapabilities"]["resume"] != .null
      canAppendInstructions = capabilities["_meta"]["antigravity"]["systemPrompt"]["append"] == .bool(true)
      return setUp()
    } else if id == .number(2) {
      replaying = false
      if let error {
        if let step = signedOut(error) { return step }
        // Real ACP CLIs report a pruned or unknown session with varying codes (-32002 per spec, -32602 in
        // OpenCode and pi-acp). Invalid params alone says nothing about whether the session still exists.
        if resume != nil,
          error["code"] == .number(-32002)
            || failure?.localizedCaseInsensitiveContains("session not found") == true
            || failure?.localizedCaseInsensitiveContains("unknown sessionId:") == true
            || failure?.localizedCaseInsensitiveContains("unknown session:") == true
        {
          return end(.sessionMissing(failure ?? "Session not found"))
        }
        return end(.failed(failure ?? "\(descriptor.product) could not start a session"))
      }
      guard let session = result["sessionId"].string ?? resume else {
        return end(.failed("\(descriptor.product) could not start a session"))
      }
      self.session = session
      startupBanner = result["_meta"]["piAcp"]["startupInfo"].string
      options = Self.options(result)
      saved = settings.options[descriptor.id] ?? [:]
      overrides = saved
      var step = advance()
      step.events.insert(.catalog(AgentCatalog(configOptions: options, forOptions: saved)), at: 0)
      return step
    } else if let setting, id == .number(Double(setting.request)) {
      self.setting = nil
      let name = options.first { $0.id == setting.option }?.name ?? setting.option
      if let error {
        if let step = signedOut(error) { return step }
        return end(
          .failed(
            "\(descriptor.product) didn’t accept “\(setting.value.singleLineInput)” for \(name)\(failure.map { ": \($0)" } ?? ""). Choose another in Settings ▸ Agent."
          ))
      }
      var step = Step()
      if setting.legacyMode {
        if let index = options.firstIndex(where: { $0.id == setting.option }) {
          options[index].currentValue = setting.value
        }
      } else {
        guard result["configOptions"] != .null else {
          return end(
            .failed(
              "\(descriptor.product) didn’t confirm “\(setting.value.singleLineInput)” for \(name). Choose another in Settings ▸ Agent."
            ))
        }
        options = Self.options(result)
        step.events.append(.catalog(AgentCatalog(configOptions: options, forOptions: saved)))
      }
      guard options.first(where: { $0.id == setting.option })?.currentValue == setting.value else {
        let kept = end(
          .failed(
            "\(descriptor.product) kept another \(name) than “\(setting.value.singleLineInput)”. Choose another in Settings ▸ Agent."
          ))
        return Step(events: step.events + kept.events)
      }
      let next = advance()
      step.events += next.events
      step.send += next.send
      return step
    } else if promptRequest != 0, id == .number(Double(promptRequest)) {
      promptRequest = 0
      if let error {
        if let step = signedOut(error) { return step }
        if error["code"] == .number(-32800) { return end(.finished(cancelled: true)) }
        return end(.failed(failure ?? "\(descriptor.product) failed without a message"))
      }
      switch result["stopReason"].string {
      case "cancelled": return end(.finished(cancelled: true))
      case "refusal": return end(.failed("\(descriptor.product) refused this request."))
      default: return end(.finished(cancelled: cancelling))
      }
    }
    return Step()
  }

  private static func errorMessage(_ error: JSONValue?) -> String? {
    guard let error else { return nil }
    let message = error["message"].string
    let detail = error["data"].string
    if let message, let detail, !detail.isEmpty, !message.contains(detail) { return "\(message): \(detail)" }
    return detail ?? message
  }

  /// The agent requires a sign-in (`auth_required`): the turn ends with how to sign in, and Settings
  /// learns it.
  private mutating func signedOut(_ error: JSONValue) -> Step? {
    guard error["code"] == .number(-32000) else { return nil }
    var step = end(.failed(descriptor.signedOut))
    if !step.events.isEmpty { step.events.insert(.signedOut, at: 0) }
    return step
  }

  /// Reports how the turn ended, once.
  private mutating func end(_ event: AgentEvent) -> Step {
    guard !ended else { return Step() }
    ended = true
    queued = nil
    return Step(events: [event])
  }

  /// Never substitute a new session for a requested resume or load.
  private mutating func setUp() -> Step {
    if resume != nil, !canResume, !loadSession {
      return end(.sessionMissing("Earlier context was not available"))
    }
    var params: [String: JSONValue] = ["cwd": .string(folder.path), "mcpServers": .array([])]
    if let resume { params["sessionId"] = .string(resume) }
    if canAppendInstructions, !instructions.isEmpty {
      params["_meta"] = .object(
        "antigravity", .object("systemPrompt", .object("append", .string(instructions))))
    }
    let method = resume == nil ? "session/new" : canResume ? "session/resume" : "session/load"
    replaying = method == "session/load"
    return Step(send: [Self.request(2, method, params)])
  }

  /// Sets the next saved option that differs from the session's, in the agent's order, then sends the
  /// queued prompt. A saved choice the agent no longer offers fails the turn rather than run it on
  /// another model or permission mode than the user chose.
  private mutating func advance() -> Step {
    guard let session, setting == nil, !ended else { return Step() }
    while !overrides.isEmpty {
      guard let option = options.first(where: { overrides[$0.id] != nil }),
        let value = overrides.removeValue(forKey: option.id)
      else {
        let key = overrides.keys.sorted()[0]
        return end(
          .failed(
            "\(descriptor.product) no longer offers the setting “\(key.singleLineInput)”. Choose again in Settings ▸ Agent."
          ))
      }
      guard value != option.currentValue else { continue }
      guard option.choices.contains(where: { $0.value == value }) else {
        return end(
          .failed(
            "\(descriptor.product) doesn’t offer “\(value.singleLineInput)” for \(option.name). Choose another in Settings ▸ Agent."
          ))
      }
      setting = (nextID, option.id, value, option.isLegacyMode)
      nextID += 1
      return Step(send: [
        option.isLegacyMode
          ? Self.request(
            nextID - 1, "session/set_mode", ["sessionId": .string(session), "modeId": .string(value)])
          : Self.request(
            nextID - 1, "session/set_config_option",
            ["sessionId": .string(session), "configId": .string(option.id), "value": .string(value)])
      ])
    }
    // A later change (such as model) can revert an earlier one (such as permission mode): check all saved
    // choices against the final options before prompting.
    for key in saved.keys.sorted() {
      guard let wanted = saved[key] else { continue }
      guard let option = options.first(where: { $0.id == key }) else {
        return end(
          .failed(
            "\(descriptor.product) no longer offers the setting “\(key.singleLineInput)”. Choose again in Settings ▸ Agent."
          ))
      }
      guard option.currentValue == wanted else {
        return end(
          .failed(
            "\(descriptor.product) kept another \(option.name) than “\(wanted.singleLineInput)”. Choose another in Settings ▸ Agent."
          ))
      }
    }
    guard let text = queued else { return Step() }
    queued = nil
    var prompt: [JSONValue] = []
    if !canAppendInstructions, resume == nil, !instructions.isEmpty {
      prompt.append(.object("type", .string("text"), "text", .string(instructions)))
    }
    prompt.append(.object("type", .string("text"), "text", .string(text)))
    promptRequest = nextID
    nextID += 1
    var events: [AgentEvent] = []
    if !sessionPublished {
      sessionPublished = true
      events.append(.session(session))
    }
    return Step(
      events: events,
      send: [
        Self.request(
          promptRequest, "session/prompt", ["sessionId": .string(session), "prompt": .array(prompt)])
      ])
  }

  private mutating func notification(_ method: String, _ params: JSONValue) -> Step {
    guard method == "session/update", !replaying else { return Step() }
    let update = params["update"]
    switch update["sessionUpdate"].string {
    case "agent_message_chunk":
      guard promptRequest != 0, update["content"]["type"].string == "text",
        let text = update["content"]["text"].string
      else {
        return Step()
      }
      if let banner = startupBanner, text == banner {
        startupBanner = nil
        return Step()
      }
      startupBanner = nil
      return Step(events: [.text(text, message: update["messageId"].string ?? "m\(segment)")])
    case "tool_call", "tool_call_update":
      guard promptRequest != 0, let id = update["toolCallId"].string else { return Step() }
      let new = tools[id] == nil
      tools[id] = Self.merged(tools[id] ?? .null, update)
      // Only a new tool call ends the message before it: what came before it was narration.
      guard new else { return Step(events: [.activity]) }
      segment += 1
      return Step(events: [.tool(update["title"].string ?? "Use a tool")])
    case "config_option_update":
      options = Self.options(update)
      return Step(events: [.catalog(AgentCatalog(configOptions: options))])
    case "current_mode_update":
      guard let index = options.firstIndex(where: \.isLegacyMode) else { return Step() }
      options[index].currentValue = update["currentModeId"].string
      return Step(events: [.catalog(AgentCatalog(configOptions: options))])
    default:
      return Step(events: [.activity])
    }
  }

  /// A tool call's fields as its latest update left them.
  private static func merged(_ base: JSONValue, _ update: JSONValue) -> JSONValue {
    guard case .object(var fields) = base, case .object(let changes) = update else { return update }
    for (key, value) in changes where value != .null { fields[key] = value }
    return .object(fields)
  }

  private static let kinds: [String: AgentPermission.Kind] = [
    "read": .read, "search": .read, "fetch": .read, "edit": .edit, "move": .edit, "delete": .delete,
    "execute": .execute,
  ]

  private mutating func serverRequest(_ id: JSONValue, _ method: String, _ params: JSONValue) -> Step {
    guard method == "session/request_permission" else {
      return Step(send: [
        .object(
          "jsonrpc", .string("2.0"), "id", id, "error",
          .object("code", .number(-32601), "message", .string("Wicket does not handle this request")))
      ])
    }
    let offered = params["options"].array
    // A multi-choice menu (such as pi-acp extension select prompts) sends several allow_once options.
    // Wicket's Allow/Deny card cannot present distinct choices, so cancel instead of picking one blindly.
    if offered.filter({ $0["kind"].string == "allow_once" }).count > 1 {
      return Step(send: [Self.reply(id, Self.outcome(nil))])
    }
    let request = params["toolCall"]
    let call = Self.merged(request["toolCallId"].string.flatMap { tools[$0] } ?? .null, request)
    let kind = call["kind"].string.flatMap { Self.kinds[$0] } ?? .other
    choices[id] = offered
    return Step(events: [
      .permission(
        AgentPermission(
          id: id, title: call["title"].string ?? "Use a tool", kind: kind,
          paths: call["locations"].array.compactMap { $0["path"].string },
          command: kind == .execute ? call["rawInput"]["command"].string : nil, raw: call))
    ])
  }

  /// Allow is the agent's single-use approval and never one that would last; deny its single-use
  /// rejection, or cancelled where it has none.
  mutating func decide(_ id: JSONValue, _ decision: AgentPermission.Decision) -> Step {
    guard let offered = choices.removeValue(forKey: id) else { return Step() }
    func option(_ kind: String) -> String? {
      offered.first { $0["kind"].string == kind }?["optionId"].string
    }
    switch decision {
    case .cancelled:
      return Step(send: [Self.reply(id, Self.outcome(nil))])
    case .deny:
      return Step(send: [Self.reply(id, Self.outcome(option("reject_once")))])
    case .allow:
      guard let once = option("allow_once") else {
        var step = end(.failed("\(descriptor.product) didn’t offer single-use approval for this action."))
        step.send = [Self.reply(id, Self.outcome(nil))]
        return step
      }
      return Step(send: [Self.reply(id, Self.outcome(once))])
    }
  }

  /// A prompt in flight is cancelled by notification and ends with its stop reason; one not sent yet
  /// ends now.
  mutating func cancel() -> Step {
    cancelling = true
    if promptRequest != 0, let session {
      return Step(send: [
        .object(
          "jsonrpc", .string("2.0"), "method", .string("session/cancel"), "params",
          .object("sessionId", .string(session)))
      ])
    }
    return end(.finished(cancelled: true))
  }
}
