import Foundation
import Testing

@testable import WicketApp

// MARK: - The translator

private let openCode = AgentDescriptor.find(.opencode)!

private func acp(
  resume: String? = nil, options: [String: String] = [:], instructions: String = "Be brief."
) -> ACPTranslator {
  ACPTranslator(
    descriptor: openCode, folder: URL(fileURLWithPath: "/tmp/acp"), resume: resume,
    settings: acpSettings(options), instructions: instructions)
}
private func acpSettings(_ options: [String: String] = [:]) -> AgentConfiguration {
  var settings = AgentConfiguration()
  settings.agent = .opencode
  settings.options[.opencode] = options.isEmpty ? nil : options
  return settings
}
private func response(_ id: Int, _ result: JSONValue = .object([:])) -> JSONValue {
  .object("jsonrpc", .string("2.0"), "id", .number(Double(id)), "result", result)
}
private func failure(_ id: Int, _ code: Int, _ message: String = "No") -> JSONValue {
  .object(
    "jsonrpc", .string("2.0"), "id", .number(Double(id)), "error",
    .object("code", .number(Double(code)), "message", .string(message)))
}
private func initialized(
  _ session: [String: JSONValue] = [:], load: Bool = false, version: Double = 1,
  appendInstructions: Bool? = nil
) -> JSONValue {
  var capabilities: [String: JSONValue] = [
    "loadSession": .bool(load), "sessionCapabilities": .object(session),
  ]
  if let appendInstructions {
    capabilities["_meta"] = .object(
      "antigravity", .object("systemPrompt", .object("append", .bool(appendInstructions))))
  }
  return response(
    1,
    .object("protocolVersion", .number(version), "agentCapabilities", .object(capabilities)))
}
private func update(_ body: [String: JSONValue]) -> JSONValue {
  .object(
    "jsonrpc", .string("2.0"), "method", .string("session/update"), "params",
    .object("sessionId", .string("s1"), "update", .object(body)))
}
private func chunk(_ text: String, message: String? = nil) -> JSONValue {
  var body: [String: JSONValue] = [
    "sessionUpdate": .string("agent_message_chunk"),
    "content": .object("type", .string("text"), "text", .string(text)),
  ]
  if let message { body["messageId"] = .string(message) }
  return update(body)
}
private func select(_ id: String, _ current: String, _ values: [String], category: String? = nil) -> JSONValue
{
  var option: [String: JSONValue] = [
    "id": .string(id), "name": .string(id.capitalized), "type": .string("select"),
    "currentValue": .string(current),
    "options": .array(values.map { .object("value", .string($0), "name", .string($0.capitalized)) }),
  ]
  if let category { option["category"] = .string(category) }
  return .object(option)
}
/// The options the test peer reports: thinking offers High only on the large model, and Mode's choices
/// come in groups.
private func configOptions(model: String = "small", thinking: String = "low", mode: String = "ask")
  -> JSONValue
{
  .array([
    select("model", model, ["small", "large"], category: "model"),
    select(
      "thought_level", thinking, model == "large" ? ["low", "high"] : ["low"], category: "thought_level"),
    .object([
      "id": .string("mode"), "name": .string("Mode"), "type": .string("select"),
      "currentValue": .string(mode),
      "category": .string("mode"),
      "options": .array(
        [("safe", "ask"), ("auto", "auto")].map { group, value in
          .object(
            "group", .string(group), "name", .string(group.capitalized), "options",
            .array([.object("value", .string(value), "name", .string(value.capitalized))]))
        }),
    ]),
  ])
}
private func method(_ line: JSONValue) -> String { line["method"].string ?? "" }
/// A translator whose session `s1` has started, with what it sent and reported on the way.
private func started(
  _ translator: inout ACPTranslator, appendInstructions: Bool? = nil, result: JSONValue = .object([:])
) -> Step {
  var created = result
  if case .object(var fields) = result {
    fields["sessionId"] = .string("s1")
    created = .object(fields)
  }
  var all = translator.start()
  all.send += translator.prompt("Hi", settings: acpSettings()).send
  let rest = feed(&translator, [initialized(appendInstructions: appendInstructions), response(2, created)])
  all.events += rest.events
  all.send += rest.send
  return all
}

@Test(arguments: [true, false, nil] as [Bool?])
func acpStartsASessionWithWicketsInstructionsAsSystemPromptOrFirstPromptBlock(_ append: Bool?) throws {
  var translator = acp()
  let step = started(&translator, appendInstructions: append)
  #expect(step.send.map(method) == ["initialize", "session/new", "session/prompt"])
  #expect(step.send.allSatisfy { $0["jsonrpc"] == .string("2.0") })
  let initialize = step.send[0]["params"]
  #expect(initialize["protocolVersion"] == .number(1))
  #expect(initialize["clientCapabilities"]["fs"]["writeTextFile"] == .bool(false))
  #expect(initialize["clientCapabilities"]["terminal"] == .bool(false))
  let new = step.send[1]["params"]
  #expect(new["cwd"] == .string("/tmp/acp") && new["mcpServers"] == .array([]))
  #expect(
    new["_meta"]["antigravity"]["systemPrompt"]["append"] == (append == true ? .string("Be brief.") : .null))
  let prompt = step.send[2]["params"]
  #expect(prompt["sessionId"] == .string("s1"))
  #expect(
    prompt["prompt"].array.compactMap { $0["text"].string }
      == (append == true ? ["Hi"] : ["Be brief.", "Hi"]))
  #expect(step.events.contains(.session("s1")))
}

@Test func acpOmitsAntigravityMetadataWhenThereAreNoInstructions() {
  var translator = acp(instructions: "")
  let step = started(&translator, appendInstructions: true)
  #expect(step.send[1]["params"]["_meta"] == .null)
  #expect(step.send[2]["params"]["prompt"].array == [.object("type", .string("text"), "text", .string("Hi"))])
}

@Test(arguments: [("resume", "session/resume"), ("load", "session/load")])
func acpFollowUpsResumeOrLoadAndDropTheReplayedHistory(_ capability: String, _ expected: String) throws {
  var translator = acp(resume: "s1")
  _ = translator.start()
  let setup = translator.receive(
    initialized(
      capability == "resume" ? ["resume": .object([:])] : [:], load: capability == "load",
      appendInstructions: true))
  #expect(setup.send.map(method) == [expected])
  #expect(setup.send[0]["params"]["sessionId"] == .string("s1"))
  #expect(setup.send[0]["params"]["_meta"]["antigravity"]["systemPrompt"]["append"] == .string("Be brief."))
  // What a load replays is already on screen.
  let replay = feed(&translator, [chunk("Old answer", message: "old")])
  #expect(replay.events.isEmpty || capability == "resume")
  let prompt = translator.prompt("Again", settings: acpSettings())
  #expect(prompt.send.isEmpty)
  let resumed = translator.receive(response(2))
  #expect(resumed.events.contains(.session("s1")))
  #expect(resumed.send.map(method) == ["session/prompt"])
  #expect(resumed.send[0]["params"]["prompt"].array.compactMap { $0["text"].string } == ["Again"])
  #expect(translator.receive(chunk("New", message: "n1")).events == [.text("New", message: "n1")])
}

@Test func acpWithoutResumeOrLoadReportsAMissingSession() {
  var neither = acp(resume: "s1")
  _ = neither.start()
  #expect(neither.receive(initialized()).events == [.sessionMissing("Earlier context was not available")])
  var missing = acp(resume: "s1")
  _ = missing.start()
  _ = missing.receive(initialized(["resume": .object([:])]))
  #expect(
    missing.receive(failure(2, -32002, "Session not found: s1")).events == [
      .sessionMissing("Session not found: s1")
    ])
  // Without a session to resume, the same code is any other failure.
  var fresh = acp()
  _ = fresh.start()
  _ = fresh.receive(initialized())
  #expect(fresh.receive(failure(2, -32002, "Gone")).events == [.failed("Gone")])
}

@Test func acpSignInVersionAndPromptErrorsReadClearly() {
  var signedOut = acp()
  _ = signedOut.start()
  #expect(signedOut.receive(failure(1, -32000)).events == [.signedOut, .failed(openCode.signedOut)])
  var atSession = acp()
  _ = atSession.start()
  _ = atSession.receive(initialized())
  #expect(atSession.receive(failure(2, -32000)).events == [.signedOut, .failed(openCode.signedOut)])
  var old = acp()
  _ = old.start()
  #expect(
    old.receive(initialized(version: 2)).events == [.failed("OpenCode uses an unsupported ACP version.")])
  var other = acp()
  _ = other.start()
  #expect(other.receive(failure(1, -32603, "Broken")).events == [.failed("Broken")])

  for (message, ending) in [
    (response(3, .object("stopReason", .string("end_turn"))), AgentEvent.finished(cancelled: false)),
    (response(3, .object("stopReason", .string("max_tokens"))), .finished(cancelled: false)),
    (response(3, .object("stopReason", .string("cancelled"))), .finished(cancelled: true)),
    (response(3, .object("stopReason", .string("refusal"))), .failed("OpenCode refused this request.")),
    (failure(3, -32800), .finished(cancelled: true)),
    (failure(3, -32603, "Overloaded"), .failed("Overloaded")),
  ] {
    var translator = acp()
    _ = started(&translator)
    #expect(translator.receive(message).events == [ending])
    // The turn ends once.
    #expect(translator.receive(message).events.isEmpty)
  }
  var auth = acp()
  _ = started(&auth)
  #expect(auth.receive(failure(3, -32000)).events == [.signedOut, .failed(openCode.signedOut)])
}

@Test func acpAppliesSavedOptionsOneAtATimeInTheAgentsOrderBeforeThePrompt() throws {
  var translator = acp(options: ["mode": "auto", "thought_level": "high", "model": "large"])
  let start = started(&translator, result: .object("configOptions", configOptions()))
  // The saved choices differ: the model goes first, since it decides what thinking offers.
  #expect(start.send.map(method) == ["initialize", "session/new", "session/set_config_option"])
  #expect(
    start.send[2]["params"]
      == .object("sessionId", .string("s1"), "configId", .string("model"), "value", .string("large")))
  let catalog = try #require(
    start.events.compactMap { if case .catalog(let c) = $0 { c } else { nil } }.first)
  #expect(catalog.configOptions.map(\.id) == ["model", "thought_level", "mode"])
  // Grouped choices are flattened; an option that isn't a select is left out.
  #expect(catalog.configOptions[2].choices.map(\.value) == ["ask", "auto"])
  #expect(catalog.configOptions[1].choices.map(\.value) == ["low"])

  let model = translator.receive(response(3, .object("configOptions", configOptions(model: "large"))))
  #expect(model.send.map { $0["params"]["configId"] } == [.string("thought_level")])
  let refreshed = try #require(
    model.events.compactMap { if case .catalog(let c) = $0 { c } else { nil } }.first)
  #expect(refreshed.configOptions[1].choices.map(\.value) == ["low", "high"])
  let thinking = translator.receive(
    response(4, .object("configOptions", configOptions(model: "large", thinking: "high"))))
  #expect(thinking.send.map { $0["params"]["configId"] } == [.string("mode")])
  let mode = translator.receive(
    response(5, .object("configOptions", configOptions(model: "large", thinking: "high", mode: "auto"))))
  #expect(mode.send.map(method) == ["session/prompt"])
}

@Test func acpLegacyModesAreAModeOptionSetWithSetMode() throws {
  let modes = JSONValue.object(
    "currentModeId", .string("ask"), "availableModes",
    .array([
      .object("id", .string("ask"), "name", .string("Ask"), "description", .string("Asks first.")),
      .object("id", .string("code"), "name", .string("Code")),
    ]))
  let options = ACPTranslator.options(.object("modes", modes))
  #expect(options.count == 1 && options[0].isLegacyMode && options[0].id == "mode")
  #expect(options[0].currentValue == "ask" && options[0].choices.map(\.value) == ["ask", "code"])
  // Config options win over modes.
  #expect(
    ACPTranslator.options(.object("modes", modes, "configOptions", configOptions())).map(\.id)
      == ["model", "thought_level", "mode"])

  var translator = acp(options: ["mode": "code"])
  let start = started(&translator, result: .object("modes", modes))
  #expect(
    start.send.last
      == ACPTranslator.request(
        3, "session/set_mode", ["sessionId": .string("s1"), "modeId": .string("code")]))
  #expect(translator.receive(response(3)).send.map(method) == ["session/prompt"])
  // The agent changing mode itself updates what Settings shows.
  let changed = translator.receive(
    update(["sessionUpdate": .string("current_mode_update"), "currentModeId": .string("ask")]))
  #expect(changed.events.count == 1)
  if case .catalog(let catalog) = changed.events.first {
    #expect(catalog.configOptions[0].currentValue == "ask")
  }
}

@Test(arguments: [
  (["model": "huge"], "OpenCode doesn’t offer “huge” for Model. Choose another in Settings ▸ Agent."),
  (["agent": "plan"], "OpenCode no longer offers the setting “agent”. Choose again in Settings ▸ Agent."),
])
func acpNeverRunsOnAnotherChoiceThanTheSavedOne(_ saved: [String: String], _ problem: String) {
  var translator = acp(options: saved)
  let step = started(&translator, result: .object("configOptions", configOptions()))
  #expect(step.events.last == .failed(problem))
  #expect(!step.send.map(method).contains("session/prompt"))
}

@Test func acpAChoiceTheAgentRefusesOrDoesNotKeepFailsTheTurn() {
  var refused = acp(options: ["model": "large"])
  _ = started(&refused, result: .object("configOptions", configOptions()))
  let error = refused.receive(failure(3, -32602, "Invalid value"))
  #expect(
    error.events == [
      .failed("OpenCode didn’t accept “large” for Model: Invalid value. Choose another in Settings ▸ Agent.")
    ])
  #expect(error.send.isEmpty)
  var ignored = acp(options: ["model": "large"])
  _ = started(&ignored, result: .object("configOptions", configOptions()))
  let kept = ignored.receive(response(3, .object("configOptions", configOptions())))
  #expect(
    kept.events.last
      == .failed("OpenCode kept another Model than “large”. Choose another in Settings ▸ Agent."))
  #expect(kept.send.isEmpty)
}

@Test func acpStreamsMessagesToolsAndOptionsAndRefusesRequestsItDoesNotHandle() throws {
  var translator = acp()
  _ = started(&translator)
  let events = feed(
    &translator,
    [
      chunk("Let me look."),
      update([
        "sessionUpdate": .string("agent_thought_chunk"),
        "content": .object("type", .string("text"), "text", .string("Hmm")),
      ]),
      update([
        "sessionUpdate": .string("tool_call"), "toolCallId": .string("t1"), "title": .string("Read notes.md"),
        "kind": .string("read"),
      ]),
      update([
        "sessionUpdate": .string("tool_call_update"), "toolCallId": .string("t1"),
        "status": .string("completed"),
      ]),
      chunk("Done."),
      chunk(" Really.", message: "msg-9"),
      chunk(" Sure."),
      update([
        "sessionUpdate": .string("config_option_update"), "configOptions": configOptions(model: "large"),
      ]),
    ]
  ).events
  // Text without its own ID is one message until a tool call starts the next.
  #expect(
    Array(events.prefix(7)) == [
      .text("Let me look.", message: "m0"), .activity, .tool("Read notes.md"), .activity,
      .text("Done.", message: "m1"), .text(" Really.", message: "msg-9"), .text(" Sure.", message: "m1"),
    ])
  if case .catalog(let catalog) = events.last { #expect(catalog.configOptions[0].currentValue == "large") }
  let request = translator.receive(
    .object(
      "jsonrpc", .string("2.0"), "id", .number(7), "method", .string("fs/read_text_file"), "params",
      .object("path", .string("/etc/hosts"))))
  #expect(request.events.isEmpty)
  #expect(request.send == [failure(7, -32601, "Wicket does not handle this request")])
}

private func permissionRequest(_ kinds: [String], id: JSONValue = .string("p1")) -> JSONValue {
  .object(
    "jsonrpc", .string("2.0"), "id", id, "method", .string("session/request_permission"), "params",
    .object(
      "sessionId", .string("s1"), "toolCall",
      .object("toolCallId", .string("t1"), "status", .string("pending")),
      "options",
      .array(
        kinds.map { .object("optionId", .string("opt-" + $0), "name", .string($0), "kind", .string($0)) })))
}
private func outcome(_ step: Step) -> JSONValue { step.send.first?["result"]["outcome"] ?? .null }

@Test func acpPermissionsNameTheTrackedToolAndAnswerOnlyOnce() throws {
  var translator = acp()
  _ = started(&translator)
  _ = translator.receive(
    update([
      "sessionUpdate": .string("tool_call"), "toolCallId": .string("t1"), "title": .string("Run ls"),
      "kind": .string("execute"), "rawInput": .object("command", .string("ls -la")),
      "locations": .array([.object("path", .string("/tmp/a"))]),
    ]))
  let all = ["allow_once", "allow_always", "reject_once", "reject_always"]
  let asked = translator.receive(permissionRequest(all))
  guard case .permission(let permission) = try #require(asked.events.first) else {
    Issue.record("No permission: \(asked.events)")
    return
  }
  #expect(permission.id == .string("p1") && permission.title == "Run ls" && permission.kind == .execute)
  #expect(permission.paths == ["/tmp/a"] && permission.command == "ls -la")
  #expect(permission.raw["status"] == .string("pending"))
  // Allow is single use, never one that lasts.
  #expect(
    outcome(translator.decide(.string("p1"), .allow))
      == .object("outcome", .string("selected"), "optionId", .string("opt-allow_once")))
  _ = translator.receive(permissionRequest(all, id: .string("p2")))
  #expect(
    outcome(translator.decide(.string("p2"), .deny))
      == .object("outcome", .string("selected"), "optionId", .string("opt-reject_once")))
  _ = translator.receive(permissionRequest(all, id: .string("p3")))
  #expect(outcome(translator.decide(.string("p3"), .cancelled)) == .object("outcome", .string("cancelled")))
  // Without a single-use rejection, a denial is cancelled.
  _ = translator.receive(permissionRequest(["allow_always", "reject_always"], id: .string("p4")))
  #expect(outcome(translator.decide(.string("p4"), .deny)) == .object("outcome", .string("cancelled")))
}

@Test func acpAllowWithoutSingleUseApprovalCancelsAndFailsTheTurn() {
  var translator = acp()
  _ = started(&translator)
  _ = translator.receive(permissionRequest(["allow_always", "reject_always"]))
  let step = translator.decide(.string("p1"), .allow)
  #expect(outcome(step) == .object("outcome", .string("cancelled")))
  #expect(step.events == [.failed("OpenCode didn’t offer single-use approval for this action.")])
}

@Test(arguments: ["delete", "move", "fetch", "think"])
func acpToolKindsMapToTheCardsKinds(_ kind: String) throws {
  var translator = acp()
  _ = started(&translator)
  var request = permissionRequest(["allow_once"])
  if case .object(var message) = request, case .object(var params) = message["params"] {
    params["toolCall"] = .object(
      "toolCallId", .string("t9"), "kind", .string(kind), "title", .string("Do it"))
    message["params"] = .object(params)
    request = .object(message)
  }
  guard case .permission(let permission) = try #require(translator.receive(request).events.first) else {
    return
  }
  let expected: [String: AgentPermission.Kind] = [
    "delete": .delete, "move": .edit, "fetch": .read, "think": .other,
  ]
  #expect(permission.kind == expected[kind] && permission.command == nil)
}

@Test func acpCancelEndsAnUnsentPromptAtOnceAndNotifiesOneInFlight() {
  var waiting = acp()
  _ = waiting.start()
  _ = waiting.prompt("Hi", settings: acpSettings())
  #expect(waiting.cancel().events == [.finished(cancelled: true)])
  // The session that starts afterwards gets no prompt.
  _ = waiting.receive(initialized())
  #expect(waiting.receive(response(2, .object("sessionId", .string("s1")))).send.isEmpty)

  var running = acp()
  _ = started(&running)
  let cancel = running.cancel()
  #expect(cancel.events.isEmpty)
  #expect(
    cancel.send == [
      .object(
        "jsonrpc", .string("2.0"), "method", .string("session/cancel"), "params",
        .object("sessionId", .string("s1")))
    ])
  #expect(
    running.receive(response(3, .object("stopReason", .string("end_turn")))).events == [
      .finished(cancelled: true)
    ])
}

// MARK: - Through a real process

/// The test peer stands in for the agent on PATH, keeping its sessions and
/// a log of what it received in `state`.
@MainActor private final class Peer {
  let root: URL
  let state: URL
  let work: URL
  let model: LauncherModel
  let log: AgentLog
  let environment: [String: String]
  let cli: URL

  init(
    _ arguments: [String] = [], agent: AgentID = .opencode, options: [String: String] = [:],
    inheriting inherited: [String: String] = [:]
  ) throws {
    root = try scratch()
    state = root.appending(path: "state")
    work = root.appending(path: "work folder")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let bin = root.appending(path: "bin")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    cli = bin.appending(path: try #require(AgentDescriptor.find(agent)).executable)
    environment = inherited.merging([
      "PATH": bin.path, "WICKET_EXECUTABLE": "/test/Wicket", "WICKET_CONFIG_DIR": work.path,
    ]) { _, fixture in fixture }
    model = LauncherModel.testing(in: work)
    log = AgentLog(folder: root.appending(path: "logs"))
    let (environment, log, work) = (environment, log, work)
    model.agent.connect = {
      try AgentCLI.connect($0, folder: $1, resume: $2, log: log, environment: environment)
    }
    model.store.probeACP = {
      try await AgentDiscovery.probeACP($0, options: $1, folder: work, environment: environment)
    }
    model.store.update {
      $0.agent.agent = agent
      $0.agent.options[agent] = options.isEmpty ? nil : options
    }
    try use(arguments)
  }
  /// What the next process is started with.
  func use(_ arguments: [String]) throws {
    let quoted = ([fixtureURL("acp-peer.py").path, "--state", state.path] + arguments).map { "'\($0)'" }
    try Data("#!/bin/sh\nexec /usr/bin/python3 \(quoted.joined(separator: " ")) \"$@\"\n".utf8).write(to: cli)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
  }
  /// Every message the peer received, across its processes.
  var received: [JSONValue] {
    let text = (try? String(contentsOf: state.appending(path: "log.jsonl"), encoding: .utf8)) ?? ""
    return text.split(separator: "\n").compactMap {
      try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8))
    }
  }
  func methods() -> [String] { received.compactMap { $0["method"].string } }
  var prompts: [[String]] {
    received.filter { method($0) == "session/prompt" }.map {
      $0["params"]["prompt"].array.compactMap { $0["text"].string }
    }
  }
  func openCodeConfigs() throws -> [JSONValue] {
    let text = try String(contentsOf: state.appending(path: "opencode-config.jsonl"), encoding: .utf8)
    return try text.split(separator: "\n").map {
      try JSONDecoder().decode(JSONValue.self, from: Data($0.utf8))
    }
  }
  func ask(_ question: String) async -> Bool {
    model.navigator.send(question)
    return await eventually(within: .seconds(10)) { !model.agent.busy }
  }
  func finish() async {
    await model.finish()
    removeHeadlessScratch(root)
  }
}

@MainActor @Test(arguments: ["resume", "load"])
func acpConversationContinuesInAFreshProcessShowingOnlyTheNewAnswer(_ capability: String) async throws {
  let peer = try Peer(["--caps", capability], agent: .pi)
  #expect(await peer.ask("First"))
  #expect(peer.model.agent.answer == "Answer to: First" && peer.model.agent.problem == nil)
  let session = try #require(peer.model.agent.sessionID)
  #expect(await peer.ask("Second"))
  // A load replays the first answer; the screen shows only the new one.
  #expect(peer.model.agent.answer == "Answer to: Second" && peer.model.agent.problem == nil)
  #expect(peer.model.agent.sessionID == session && peer.model.agent.notice == nil)
  let methods = peer.methods()
  #expect(methods.filter { $0 == "initialize" }.count == 2)
  #expect(methods.contains("session/" + capability))
  let prompts = peer.prompts
  // Without a system prompt, the instructions lead only the new session's first prompt.
  #expect(prompts.count == 2 && prompts[0].count == 2 && prompts[0][0].contains("/test/Wicket"))
  #expect(prompts[1] == ["Second"])
  await peer.finish()
}

@MainActor @Test(arguments: ["resume", "load"])
func acpBusyKeepsTheDraftAndRetriesTheOriginalSession(_ capability: String) async throws {
  let peer = try Peer(["--caps", capability])
  #expect(await peer.ask("First"))
  let session = try #require(peer.model.agent.sessionID)
  try peer.use(["--caps", capability, "--busy"])
  #expect(await peer.ask("Second"))
  #expect(peer.model.agent.sessionID == session && peer.model.agent.problem == "Session busy")
  #expect(peer.model.navigator.input == "Second" && peer.prompts.count == 1)
  try peer.use(["--caps", capability])
  #expect(peer.model.activateReturn())
  #expect(await eventually { !peer.model.agent.busy })
  #expect(peer.model.agent.sessionID == session && peer.model.agent.notice == nil)
  #expect(peer.prompts.last == ["Second"])
  #expect(peer.methods().filter { $0 == "session/" + capability }.count == 2)
  await peer.finish()
}

@MainActor @Test func acpSessionTheAgentLostWaitsForExplicitSend() async throws {
  let peer = try Peer(["--caps", "resume,antigravity-append"], agent: .antigravity)
  #expect(await peer.ask("First"))
  try Data("Keep replies short.".utf8).write(to: peer.work.appending(path: "instructions.md"))
  try peer.use(["--caps", "resume,antigravity-append", "--missing"])
  #expect(await peer.ask("Second"))
  #expect(peer.model.navigator.input == "Second" && peer.prompts == [["First"]])
  #expect(peer.model.agent.notice?.contains("new session") == true)
  #expect(peer.model.activateReturn())
  #expect(await eventually { !peer.model.agent.busy })
  #expect(peer.model.agent.answer == "Answer to: Second" && peer.model.agent.notice == nil)
  let starts = peer.received.filter { ["session/new", "session/resume"].contains(method($0)) }
  #expect(starts.map(method) == ["session/new", "session/resume", "session/new"])
  let instructions = starts.compactMap {
    $0["params"]["_meta"]["antigravity"]["systemPrompt"]["append"].string
  }
  let updated = AgentCLI.instructions(in: peer.work, environment: peer.environment)
  #expect(
    instructions.count == 3 && instructions.first != updated
      && instructions.dropFirst() == [updated, updated])
  #expect(peer.prompts == [["First"], ["Second"]])
  await peer.finish()
}

@MainActor @Test func openCodeReadsFreshInstructionsFromTheSameFileEachTurn() async throws {
  let peer = try Peer(["--caps", "resume"])
  let additions = peer.work.appending(path: "instructions.md")
  try Data("Keep replies short.".utf8).write(to: additions)
  #expect(await peer.ask("First"))
  let config = try #require(peer.openCodeConfigs().first?.string)
  let inline = try JSONDecoder().decode([String: [String]].self, from: Data(config.utf8))
  let path = try #require(inline["instructions"]?.first)
  #expect(inline == ["instructions": [path]])
  let file = URL(fileURLWithPath: path)
  let directory = Edition.current.privateDirectory(environment: peer.environment)
  #expect(path.hasPrefix(directory.path + "/") && path.contains(" "))
  #expect(
    try String(contentsOf: file, encoding: .utf8)
      == AgentCLI.instructions(in: peer.work, environment: peer.environment))

  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
  try Data("Give detailed replies.".utf8).write(to: additions)
  #expect(await peer.ask("Second"))
  #expect(peer.methods().contains("session/resume"))
  #expect(
    try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int == 0o700)
  #expect(try peer.openCodeConfigs() == [.string(config), .string(config)])
  #expect(
    try String(contentsOf: file, encoding: .utf8)
      == AgentCLI.instructions(in: peer.work, environment: peer.environment))
  #expect(peer.prompts == [["First"], ["Second"]])
  await peer.finish()
}

@MainActor @Test func openCodeFailsATurnWhoseInstructionsCannotBeWritten() async throws {
  let peer = try Peer()
  // A file in place of the private directory keeps the instructions file from being written.
  try Data().write(to: Edition.current.privateDirectory(environment: peer.environment))
  #expect(await peer.ask("First"))
  #expect(peer.model.agent.problem != nil && peer.received.isEmpty)
  await peer.finish()
}

@MainActor @Test(arguments: [#"{"instructions":["user.md"]}"#, ""])
func openCodeKeepsInheritedConfigAndUsesTheFirstPromptBlock(_ config: String) async throws {
  let peer = try Peer(inheriting: ["OPENCODE_CONFIG_CONTENT": config])
  #expect(await peer.ask("First"))
  #expect(try peer.openCodeConfigs() == [.string(config)])
  #expect(peer.prompts == [[AgentCLI.instructions(in: peer.work, environment: peer.environment), "First"]])
  #expect(
    !FileManager.default.fileExists(
      atPath: Edition.current.privateDirectory(environment: peer.environment).path))
  await peer.finish()
}

@MainActor @Test func acpSavedOptionsCascadeAndRefreshSettingsAndAnUnofferedOneFailsClearly() async throws {
  let peer = try Peer(["--options", "config"], options: ["thought_level": "high", "model": "large"])
  #expect(await peer.ask("Think hard"))
  #expect(peer.model.agent.answer == "Answer to: Think hard" && peer.model.agent.problem == nil)
  let sets = peer.received.filter { $0["method"] == .string("session/set_config_option") }
  #expect(sets.map { $0["params"]["configId"] } == [.string("model"), .string("thought_level")])
  #expect(peer.methods().last == "session/prompt")
  // What the turn reported is what Settings offers.
  let catalog = try #require(peer.model.store.catalog)
  #expect(catalog.configOptions.map(\.currentValue) == ["large", "high", "ask"])
  #expect(AgentDiscovery.load(.opencode, in: peer.work) == catalog)
  let nav = peer.model.navigator
  nav.go(SettingsCommand.address("agent"))
  #expect(nav.page?.fields["option.thought_level"]?.definition.options?.map(\.value) == ["low", "high"])
  #expect(
    nav.page?.fields["option.model"]?.value == "large" && nav.page?.fields["option.mode"]?.value == "ask")
  #expect(nav.page?.fields["option.verbose"] == nil)

  peer.model.store.update { $0.agent.options[.opencode] = ["model": "huge"] }
  let before = peer.received.count
  #expect(await peer.ask("Again"))
  #expect(
    peer.model.agent.problem == "OpenCode doesn’t offer “huge” for Model. Choose another in Settings ▸ Agent."
  )
  #expect(!peer.received.dropFirst(before).contains { $0["method"] == .string("session/prompt") })
  await peer.finish()
}

@MainActor @Test func acpCancellingWhileAPermissionWaitsSettlesItAsCancelled() async throws {
  let peer = try Peer(["--permission", "ask"])
  let nav = peer.model.navigator
  nav.send("List files")
  #expect(await eventually(within: .seconds(10)) { nav.agentScreen?.permission != nil })
  let permission = try #require(nav.agentScreen?.permission)
  #expect(permission.title == "Run ls" && permission.kind == .execute && permission.command == "ls -la")
  nav.cancelTurn()
  #expect(await eventually(within: .seconds(10)) { !peer.model.agent.busy })
  #expect(peer.model.agent.status == "Cancelled" && peer.model.agent.problem == nil)
  // The agent hears of the cancel first, then the permission settles as cancelled.
  let tail = peer.received.suffix(2)
  #expect(tail.first?["method"] == .string("session/cancel"))
  #expect(tail.last?["result"]["outcome"] == .object("outcome", .string("cancelled")))
  #expect(
    await eventually(within: .seconds(5)) {
      (try? String(contentsOf: peer.log.file, encoding: .utf8))?.contains(" END cancelled") == true
    })
  #expect(try !String(contentsOf: peer.log.file, encoding: .utf8).contains(" END failed"))
  await peer.finish()
}

@MainActor @Test(arguments: [("ask", "Answer to: List files"), ("always-only", nil)])
func acpAllowIsSingleUseOrTheTurnFails(_ offered: String, _ answer: String?) async throws {
  let peer = try Peer(["--permission", offered])
  let nav = peer.model.navigator
  nav.send("List files")
  #expect(await eventually(within: .seconds(10)) { nav.agentScreen?.permission != nil })
  nav.decide(true)
  #expect(await eventually(within: .seconds(10)) { !peer.model.agent.busy })
  // A failed turn ends before the peer has read the reply.
  #expect(await eventually(within: .seconds(5)) { peer.received.contains { $0["id"] == .string("perm") } })
  let reply = try #require(peer.received.last { $0["id"] == .string("perm") })
  if let answer {
    #expect(peer.model.agent.answer == answer)
    #expect(reply["result"]["outcome"]["optionId"] == .string("once"))
  } else {
    #expect(peer.model.agent.problem == "OpenCode didn’t offer single-use approval for this action.")
    #expect(reply["result"]["outcome"] == .object("outcome", .string("cancelled")))
  }
  await peer.finish()
}

@MainActor @Test func acpSettingsLoadsOptionsInTheBackgroundWithoutAPromptAndRecoversFromSignOut()
  async throws
{
  let peer = try Peer(["--options", "config", "--caps", "close,auth-status"])
  try Data().write(to: peer.state.appending(path: "signed-out"))
  let nav = peer.model.navigator
  func open() async {
    nav.go(SettingsCommand.address("agent"))
    await peer.model.store.discovery?.value
  }
  nav.go(SettingsCommand.address("agent"))
  #expect(await eventually { peer.model.store.discoveryStatus[.opencode] == "Loading settings…" })
  await peer.model.store.discovery?.value
  #expect(peer.model.store.signIn[.opencode] == .signedOut && peer.model.store.catalog == nil)
  #expect(
    peer.methods() == ["initialize", "auth/status"] && peer.model.store.discoveryStatus[.opencode] == nil)
  #expect(nav.results.first { $0.row.id == "#row:cli-sign-in" }?.row.icon == "exclamationmark.triangle")
  // Signed in elsewhere: opening Settings again checks again.
  try FileManager.default.removeItem(at: peer.state.appending(path: "signed-out"))
  await open()
  #expect(
    peer.model.store.signIn[.opencode] == .signedIn && peer.model.store.discoveryStatus[.opencode] == nil)
  #expect(nav.page?.fields["option.model"]?.value == "small")
  #expect(nav.page?.fields["option.mode"]?.definition.options?.map(\.value) == ["ask", "auto"])
  let methods = peer.methods()
  #expect(
    !methods.contains("session/prompt") && !methods.contains("session/set_config_option")
      && methods.suffix(4) == ["initialize", "auth/status", "session/new", "session/close"])
  let new = try #require(peer.received.last { $0["method"] == .string("session/new") })
  #expect(new["params"]["cwd"] == .string(peer.work.path))
  #expect(try peer.openCodeConfigs() == [.null, .null])
  // Fresh options are not asked again.
  let asked = peer.received.count
  await open()
  #expect(peer.received.count == asked)
  await peer.finish()
}

@MainActor @Test func acpChangingAModelInSettingsReloadsTheThinkingLevelsItOffers() async throws {
  let peer = try Peer(["--options", "config", "--caps", "delete"])
  let nav = peer.model.navigator
  nav.go(SettingsCommand.address("agent"))
  await peer.model.store.discovery?.value
  #expect(nav.page?.fields["option.thought_level"]?.definition.options?.map(\.value) == ["low"])
  nav.changeField(.init(name: "option.model", value: "large", phase: .commit), turn: nav.pageTurn)
  #expect(await eventually { peer.model.store.discoveryStatus[.opencode] == "Loading settings…" })
  await peer.model.store.discovery?.value
  #expect(nav.page?.fields["option.thought_level"]?.definition.options?.map(\.value) == ["low", "high"])
  #expect(nav.page?.fields["option.model"]?.value == "large")
  // Thinking's new choice is applied after the model it depends on.
  nav.changeField(.init(name: "option.thought_level", value: "high", phase: .commit), turn: nav.pageTurn)
  await peer.model.store.discovery?.value
  #expect(
    peer.model.store.configuration.agent.options[.opencode] == ["model": "large", "thought_level": "high"])
  #expect(peer.model.store.catalog?.configOptions.map(\.currentValue) == ["large", "high", "ask"])
  let sets = peer.received.filter { $0["method"] == .string("session/set_config_option") }.map {
    [$0["params"]["configId"].string, $0["params"]["value"].string]
  }
  #expect(sets == [["model", "large"], ["model", "large"], ["thought_level", "high"]])
  let methods = peer.methods()
  #expect(!methods.contains("session/prompt") && methods.filter { $0 == "session/delete" }.count == 3)
  await peer.finish()
}

@MainActor @Test func acpChoicesChangedWhileOptionsLoadLoadThemOnceMoreAndAnUninstalledAgentIsNotAsked()
  async throws
{
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  var installed = false
  let store = ConfigurationStore(url: root.appending(path: "config.json"), agentInstalled: { _ in installed })
  store.start(watching: false)
  store.update { $0.agent.agent = .opencode }
  store.checkSignIn = { _ in .notChecked }
  let (blocked, release) = AsyncStream.makeStream(of: Void.self)
  var probed: [[String: String]] = []
  store.probeACP = { _, options in
    probed.append(options)
    if probed.count == 1 { for await _ in blocked {} }
    return (AgentCatalog(), .signedIn)
  }
  store.discoverOptions(force: true)
  #expect(store.discovery == nil)
  installed = true
  store.refreshAgentInstallation()
  store.discoverOptions()
  #expect(await eventually { probed.count == 1 })
  for (key, value) in [("model", "large"), ("mode", "auto")] {
    #expect(store.change { try $0.setAgentOption(key, to: value, for: .opencode) })
    store.discoverOptions(force: true)
  }
  release.finish()
  await store.discovery?.value
  #expect(probed == [[:], ["model": "large", "mode": "auto"]])
  // Saved without options, so the next visit asks nothing.
  #expect(store.catalogs[.opencode]?.configOptions == [] && store.signIn[.opencode] == .signedIn)
  store.discoverOptions()
  #expect(store.discovery == nil && probed.count == 2)
}

@MainActor @Test func acpSettingsShowsWhyOptionsFailedToLoadAndKeepsSavedOnes() async throws {
  let peer = try Peer(["--protocol", "2"])
  let saved = AgentCatalog(
    configOptions: [
      AgentConfigOption(
        id: "model", name: "Model", category: "model", currentValue: "a",
        choices: [.init(value: "a", name: "A")])
    ], updated: 0)
  peer.model.store.recordCatalog(saved, for: .opencode)
  peer.model.navigator.go(SettingsCommand.address("agent"))
  await peer.model.store.discovery?.value
  #expect(
    peer.model.store.discoveryStatus[.opencode]
      == "Couldn't load OpenCode settings: OpenCode uses an unsupported ACP version. Saved choices are kept.")
  #expect(peer.model.store.catalog == saved)
  #expect(peer.model.navigator.page?.fields["option.model"]?.value == "a")
  await peer.finish()
}

// MARK: - Settings search

@MainActor @Test func acpOptionsAreFoundInSettingsSearchAndAbsentClaudeFieldsNotInRootSearch() async throws {
  let peer = try Peer()
  let option = AgentConfigOption(
    id: "model", name: "Model", category: "model", currentValue: "a", choices: [.init(value: "a", name: "A")])
  peer.model.store.recordCatalog(AgentCatalog(configOptions: [option]), for: .opencode)
  let nav = peer.model.navigator
  nav.input = "model"
  await nav.settled()
  #expect(!nav.results.contains { $0.provider == "settings" && $0.row.title == "Model" })
  nav.go(SettingsCommand.address(""))
  nav.input = "model"
  await nav.settled()
  let row = try #require(nav.results.first { $0.row.title == "Model" })
  nav.select(row.id)
  nav.run()
  #expect(nav.viewTitle == "Agent" && nav.selectedTarget == "#field:option.model")
  await peer.finish()
}

@Test func acpLaterOptionRevertingAnEarlierOneOrMissingConfigOptionsFailsWithoutPrompting() throws {
  // Mode is listed first and already matches "ask"; changing model resets mode back to "auto".
  let modeChoices = JSONValue.array([
    .object("value", .string("ask"), "name", .string("Ask")),
    .object("value", .string("auto"), "name", .string("Auto")),
  ])
  let modelChoices = JSONValue.array([
    .object("value", .string("small"), "name", .string("Small")),
    .object("value", .string("large"), "name", .string("Large")),
  ])
  let initial = JSONValue.array([
    .object([
      "id": .string("mode"), "name": .string("Mode"), "type": .string("select"), "category": .string("mode"),
      "currentValue": .string("ask"), "options": modeChoices,
    ]),
    .object([
      "id": .string("model"), "name": .string("Model"), "type": .string("select"),
      "category": .string("model"), "currentValue": .string("small"), "options": modelChoices,
    ]),
  ])
  let reverted = JSONValue.array([
    .object([
      "id": .string("mode"), "name": .string("Mode"), "type": .string("select"), "category": .string("mode"),
      "currentValue": .string("auto"), "options": modeChoices,
    ]),
    .object([
      "id": .string("model"), "name": .string("Model"), "type": .string("select"),
      "category": .string("model"), "currentValue": .string("large"), "options": modelChoices,
    ]),
  ])
  var translator = acp(options: ["mode": "ask", "model": "large"])
  _ = translator.start()
  _ = translator.prompt("Hi", settings: acpSettings(["mode": "ask", "model": "large"]))
  _ = translator.receive(initialized())
  let setModel = translator.receive(
    response(2, .object("sessionId", .string("s1"), "configOptions", initial)))
  #expect(setModel.send.map(method) == ["session/set_config_option"])
  // Session ID is not published before the prompt is sent.
  #expect(!setModel.events.contains(.session("s1")))
  let afterModel = translator.receive(response(3, .object("configOptions", reverted)))
  #expect(afterModel.send.isEmpty)
  #expect(
    afterModel.events.contains(
      .failed("OpenCode kept another Mode than “ask”. Choose another in Settings ▸ Agent.")))

  // A set_config_option response that omits configOptions must also fail instead of assuming it applied.
  var missing = acp(options: ["model": "large"])
  _ = missing.start()
  _ = missing.prompt("Hi", settings: acpSettings(["model": "large"]))
  _ = missing.receive(initialized())
  _ = missing.receive(response(2, .object("sessionId", .string("s2"), "configOptions", initial)))
  let unconfirmed = missing.receive(response(3, .object([:])))
  #expect(unconfirmed.send.isEmpty)
  #expect(
    unconfirmed.events
      == [.failed("OpenCode didn’t confirm “large” for Model. Choose another in Settings ▸ Agent.")])
}

@MainActor @Test func acpFailedFirstTurnAndRemovedOptionRecoverCleanlyThroughSettings() async throws {
  let peer = try Peer(["--options", "config"], options: ["retired": "old"])
  // First turn fails on the removed option without sending a prompt or keeping an empty session ID.
  #expect(await peer.ask("Hello"))
  #expect(
    peer.model.agent.problem
      == "OpenCode no longer offers the setting “retired”. Choose again in Settings ▸ Agent.")
  #expect(peer.model.agent.sessionID == nil)
  #expect(!peer.methods().contains("session/prompt"))

  // Settings exposes Clear Unavailable Options, which removes the stale key so retrying succeeds with instructions.
  let nav = peer.model.navigator
  nav.go(SettingsCommand.address("agent"))
  let clear = try #require(nav.results.first { $0.row.id == "#row:clear-stale-options" })
  #expect(clear.row.title == "Clear Unavailable Options")
  nav.select(clear.id)
  nav.run()
  #expect(peer.model.store.configuration.agent.options[.opencode] == nil)
  #expect(nav.results.first { $0.row.id == "#row:clear-stale-options" } == nil)
  #expect(nav.escape())

  #expect(await peer.ask("Hello again"))
  #expect(peer.model.agent.answer == "Answer to: Hello again" && peer.model.agent.problem == nil)
  let prompt = try #require(peer.received.last { $0["method"] == .string("session/prompt") })
  let blocks = prompt["params"]["prompt"].array.compactMap { $0["text"].string }
  // The failed first turn had its instructions too: both processes were given the file.
  let configs = try peer.openCodeConfigs()
  #expect(configs.count == 2 && configs[0] != .null && configs[0] == configs[1])
  #expect(blocks == ["Hello again"])
  await peer.finish()
}

@Test func acpDropsPrePromptChunksAndPiStartupBannerWhileKeepingRealAnswer() {
  var translator = acp()
  _ = translator.start()
  _ = translator.receive(initialized())
  _ = translator.receive(
    response(
      2,
      .object(
        "sessionId", .string("s1"), "_meta",
        .object("piAcp", .object("startupInfo", .string("pi v1.0.0\n---\n## Skills"))))))
  // Out-of-turn chunks before session/prompt is sent never become answer text.
  #expect(translator.receive(chunk("before prompt")).events.isEmpty)
  _ = translator.prompt("Hi", settings: acpSettings())
  // A startup banner emitted right after session/prompt is dropped once, then the real answer streams.
  #expect(translator.receive(chunk("pi v1.0.0\n---\n## Skills")).events.isEmpty)
  #expect(translator.receive(chunk("Hello!")).events == [.text("Hello!", message: "m0")])
}

@Test func acpMissingSessionHandlesInvalidParamsAndErrorDataAndCancelsMultiChoiceAllowMenus() {
  // Real OpenCode and pi-acp return -32602 (with detail in error.data for pi-acp) for a deleted session.
  var missing = acp(resume: "gone")
  _ = missing.start()
  _ = missing.receive(initialized(["resume": .object([:])]))
  let piError = JSONValue.object(
    "jsonrpc", .string("2.0"), "id", .number(2), "error",
    .object(
      "code", .number(-32602), "message", .string("Invalid params"),
      "data", .string("Unknown sessionId: gone")))
  #expect(missing.receive(piError).events == [.sessionMissing("Invalid params: Unknown sessionId: gone")])

  // Multi-choice menus (multiple allow_once options) are cancelled immediately instead of picking option 1.
  var menu = acp()
  _ = started(&menu)
  let request = JSONValue.object(
    "jsonrpc", .string("2.0"), "id", .string("menu-1"), "method", .string("session/request_permission"),
    "params",
    .object(
      "toolCall",
      .object("toolCallId", .string("t1"), "title", .string("Pick one"), "kind", .string("other")),
      "options",
      .array([
        .object("optionId", .string("a"), "name", .string("First"), "kind", .string("allow_once")),
        .object("optionId", .string("b"), "name", .string("Second"), "kind", .string("allow_once")),
      ])))
  let reply = menu.receive(request)
  #expect(reply.events.isEmpty)
  #expect(reply.send.first?["result"]["outcome"] == .object("outcome", .string("cancelled")))

  // Duplicate option IDs in a catalog never crash staleKeys.
  var settings = acpSettings(["stale": "x"])
  settings.agent = .opencode
  let duplicate = AgentCatalog(configOptions: [
    AgentConfigOption(id: "model", name: "Model", category: "model", choices: [.init(value: "a", name: "A")]),
    AgentConfigOption(id: "model", name: "Model", category: "model", choices: [.init(value: "b", name: "B")]),
  ])
  #expect(AgentOptions.staleKeys(settings, catalog: duplicate) == ["stale"])
}
