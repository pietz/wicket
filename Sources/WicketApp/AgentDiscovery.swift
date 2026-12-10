import Foundation

/// What each agent offers, saved per agent: a direct CLI's models, asked without a model call, or the
/// options an ACP agent reported in a session (`ConfigurationStore.recordCatalog`) or to Settings
/// (`probeACP`).
@MainActor
enum AgentDiscovery {
  static func url(_ agent: AgentID, in folder: URL) -> URL {
    folder.appending(path: "agent-options-\(agent.rawValue).json")
  }
  /// Only a known agent's ID names a file: one typed into `config.json` could hold a path.
  static func save(_ catalog: AgentCatalog, agent: AgentID, in folder: URL) throws {
    guard AgentDescriptor.find(agent) != nil else { throw AgentFailure(AgentDescriptor.unknown(agent)) }
    try JSONEncoder().encode(catalog).write(to: url(agent, in: folder), options: .atomic)
  }
  static func load(_ agent: AgentID, in folder: URL) -> AgentCatalog? {
    guard AgentDescriptor.find(agent) != nil else { return nil }
    return try? JSONDecoder().decode(AgentCatalog.self, from: Data(contentsOf: url(agent, in: folder)))
  }

  /// How to ask the CLI for its models without a model call; nil for an ACP agent, whose options come
  /// with a session.
  static func listing(_ agent: AgentID) -> Listing? {
    switch AgentDescriptor.find(agent)?.kind {
    case .claude: ClaudeTranslator.listing
    case .codex: CodexTranslator.listing
    case .acp, nil: nil
    }
  }

  static func discover(_ agent: AgentID, timeout: Duration = .seconds(10)) async throws -> AgentCatalog {
    guard let listing = listing(agent) else {
      throw AgentFailure("\(agent.title) reports its settings only during a conversation.")
    }
    let environment = AgentCLI.environment(for: agent)
    let cli = try AgentCLI.executable(agent, in: environment)
    return AgentCatalog(
      models: try await models(
        command: [cli.path] + listing.arguments, listing: listing, timeout: timeout, environment: environment)
    )
  }

  /// What an ACP agent offers, asked only by Settings ▸ Agent: `initialize`, its own sign-in status if it
  /// reports one, then a session in `folder` (Wicket's working folder, so project-scoped configs like
  /// `opencode.jsonc` match real turns) with the `saved` choices applied so dependent choices match. The
  /// session is closed or deleted where the agent can. No prompt is sent and the process always stops. An
  /// agent that requires a sign-in is `signedOut`, with no options.
  static func probeACP(
    _ descriptor: AgentDescriptor, options saved: [String: String] = [:], folder: URL? = nil,
    timeout: Duration = .seconds(15), environment: [String: String]? = nil
  ) async throws -> (catalog: AgentCatalog, signIn: AgentCLI.SignIn) {
    guard case .acp(let arguments) = descriptor.kind else {
      throw AgentFailure("\(descriptor.title) doesn’t use the Agent Client Protocol.")
    }
    let environment = environment ?? AgentCLI.environment(for: descriptor.id)
    let command = [try AgentCLI.executable(descriptor.id, in: environment).path] + arguments
    let ephemeral =
      folder == nil
      ? FileManager.default.temporaryDirectory.appending(path: "wicket-options-" + UUID().uuidString)
      : nil
    let cwd = folder ?? ephemeral!
    try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
    defer { if let ephemeral { try? FileManager.default.removeItem(at: ephemeral) } }
    let lines = try JSONLines(command: command, folder: cwd, environment: environment)
    let rpc = RPC(lines, name: descriptor.product)
    let deadline = Task {
      guard (try? await Task.sleep(for: timeout)) != nil else { return }
      rpc.fail(AgentFailure("Timed out loading options. Check \(descriptor.cli) and its sign-in."))
    }
    defer { deadline.cancel() }
    do {
      let result = try await probe(rpc, descriptor, saved: saved, folder: cwd)
      await lines.stop()
      return result
    } catch {
      await lines.stop()
      throw error
    }
  }

  private static func probe(
    _ rpc: RPC, _ descriptor: AgentDescriptor, saved: [String: String], folder: URL
  ) async throws -> (catalog: AgentCatalog, signIn: AgentCLI.SignIn) {
    let signedOut = (AgentCatalog(), AgentCLI.SignIn.signedOut)
    let started = try await rpc.call("initialize", ACPTranslator.handshake)
    if RPC.requiresSignIn(started) { return signedOut }
    guard started["result"]["protocolVersion"] == .number(1) else {
      throw AgentFailure(
        started["error"]["message"].string ?? "\(descriptor.product) uses an unsupported ACP version.")
    }
    let capabilities = started["result"]["agentCapabilities"]
    if capabilities["auth"]["status"] != .null {
      let status = try await rpc.call("auth/status", [:])
      if RPC.requiresSignIn(status) || status["result"]["state"].string == "unauthenticated" {
        return signedOut
      }
    }
    let created = try await rpc.call("session/new", ["cwd": .string(folder.path), "mcpServers": .array([])])
    if RPC.requiresSignIn(created) { return signedOut }
    guard let session = created["result"]["sessionId"].string else {
      throw AgentFailure(
        created["error"]["message"].string ?? "\(descriptor.product) could not start a session")
    }
    let sessions = capabilities["sessionCapabilities"]
    func closeSession() async {
      guard
        let method = sessions["close"] != .null
          ? "session/close" : sessions["delete"] != .null ? "session/delete" : nil
      else { return }
      _ = try? await rpc.call(method, ["sessionId": .string(session)])
    }
    var current = ACPTranslator.options(created["result"])
    // In the agent's order, consuming pending keys by ID so a reordered configOptions response never skips
    // a saved choice. A choice it refuses is skipped, not fatal: Settings then shows what is offered, and
    // a turn still fails on it rather than run on another choice.
    var pending = saved
    while let option = current.first(where: { pending[$0.id] != nil }),
      let wanted = pending.removeValue(forKey: option.id)
    {
      guard wanted != option.currentValue,
        option.choices.contains(where: { $0.value == wanted })
      else { continue }
      if option.isLegacyMode {
        let set = try await rpc.call(
          "session/set_mode", ["sessionId": .string(session), "modeId": .string(wanted)])
        if RPC.requiresSignIn(set) {
          await closeSession()
          return signedOut
        }
        if set["error"] == .null, let index = current.firstIndex(where: { $0.id == option.id }) {
          current[index].currentValue = wanted
        }
      } else {
        let set = try await rpc.call(
          "session/set_config_option",
          ["sessionId": .string(session), "configId": .string(option.id), "value": .string(wanted)])
        if RPC.requiresSignIn(set) {
          await closeSession()
          return signedOut
        }
        if set["result"]["configOptions"] != .null { current = ACPTranslator.options(set["result"]) }
      }
    }
    // The agent may keep sessions in its own history: this one held no conversation.
    await closeSession()
    return (AgentCatalog(configOptions: current, forOptions: saved), .signedIn)
  }

  /// JSON-RPC calls that wait for their response. A request from the agent is refused, and the process
  /// ending or the deadline fails every call still waiting.
  @MainActor private final class RPC {
    private let lines: JSONLines
    private var waiting: [Int: CheckedContinuation<JSONValue, any Error>] = [:]
    private var nextID = 1
    private var failure: (any Error)?

    init(_ lines: JSONLines, name: String) {
      self.lines = lines
      lines.onMessage = { [weak self, weak lines] message in
        guard let self else { return }
        if message["method"] != .null {
          if message["id"] != .null {
            lines?.send(
              .object(
                "jsonrpc", .string("2.0"), "id", message["id"], "error",
                .object("code", .number(-32601), "message", .string("Wicket does not handle this request"))))
          }
        } else if case .number(let id) = message["id"], let waiter = waiting.removeValue(forKey: Int(id)) {
          waiter.resume(returning: message)
        }
      }
      lines.onClose = { [weak self] in self?.fail(AgentFailure("\(name) " + $0)) }
    }
    /// The whole response: its `result`, or its `error`.
    func call(_ method: String, _ params: [String: JSONValue]) async throws -> JSONValue {
      if let failure { throw failure }
      let id = nextID
      nextID += 1
      return try await withCheckedThrowingContinuation { waiter in
        waiting[id] = waiter
        lines.send(ACPTranslator.request(id, method, params))
      }
    }
    func fail(_ error: any Error) {
      failure = failure ?? error
      for waiter in waiting.values { waiter.resume(throwing: error) }
      waiting = [:]
    }
    static func requiresSignIn(_ response: JSONValue) -> Bool { response["error"]["code"] == .number(-32000) }
  }

  /// Runs `command`, sends the listing request and waits for the answer. The process always stops.
  static func models(
    command: [String], listing: Listing, timeout: Duration,
    environment: [String: String] = Launch.environment()
  ) async throws -> [AgentModel] {
    let folder = FileManager.default.temporaryDirectory.appending(path: "wicket-options-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let lines = try JSONLines(command: command, folder: folder, environment: environment)
    let (found, sink) = AsyncThrowingStream<[AgentModel], any Error>.makeStream()
    lines.onMessage = { message in
      if let models = listing.models(message) {
        sink.yield(models)
        sink.finish()
      }
    }
    lines.onClose = { sink.finish(throwing: AgentFailure("The CLI " + $0)) }
    let deadline = Task {
      try? await Task.sleep(for: timeout)
      sink.finish(throwing: AgentFailure("Timed out listing models. Check the CLI and its login."))
    }
    for line in listing.send { lines.send(line) }
    do {
      defer { deadline.cancel() }
      for try await models in found {
        await lines.stop()
        guard !models.isEmpty else { throw AgentFailure("The CLI listed no models.") }
        return models
      }
      throw AgentFailure("The CLI ended without listing models.")
    } catch {
      await lines.stop()
      throw error
    }
  }
}
