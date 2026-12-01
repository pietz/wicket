import Foundation
import Testing

@testable import WicketApp

func listed(_ agent: AgentConfiguration.Agent) throws -> [AgentModel] {
  let message = try recorded(agent.rawValue + "-models")[0]
  return try #require((agent == .claude ? ClaudeTranslator.listing : CodexTranslator.listing).models(message))
}
/// Lists models by running a recorded CLI conversation, through the real discovery code.
@MainActor private func discoverRecorded(_ agent: AgentConfiguration.Agent) async throws -> [AgentModel] {
  try await AgentDiscovery.models(
    command: [
      "/usr/bin/python3", fixtureURL("cli-peer.py").path, fixtureURL(agent.rawValue + "-models.jsonl").path,
    ],
    listing: agent == .claude ? ClaudeTranslator.listing : CodexTranslator.listing, timeout: .seconds(10))
}

@Test func defaultsAreSonnetOrTerraLowEffortAutoAndRegular() throws {
  let claude = AgentConfiguration()
  #expect(
    ["model", "effort", "mode", "speed"].map { AgentOptions.resolved(claude, key: $0, models: []) } == [
      "sonnet", "low", "auto", "off",
    ])
  var codex = AgentConfiguration()
  codex.agent = .codex
  #expect(
    ["model", "effort", "mode", "speed"].map {
      AgentOptions.resolved(codex, key: $0, models: try! listed(.codex))
    } == ["terra", "low", "agent", "off"])
  codex.model = "gpt-6-astra"
  codex.mode = "read-only"
  #expect(
    AgentOptions.resolved(codex, key: "model", models: []) == "gpt-6-astra"
      && AgentOptions.resolved(codex, key: "mode", models: []) == "read-only")
}

/// Settings saves the tier; each turn takes the tier's newest listed model, so no version is ever stored.
@Test func aSavedTierTakesItsNewestListedModelEachTurn() throws {
  var settings = AgentConfiguration()
  settings.agent = .codex
  let models = ["gpt-9.9-terra", "gpt-9.10-terra", "gpt-9-sol", "gpt-8-sol", "gpt-9-solar"].map {
    AgentModel(id: $0)
  }
  let choices = AgentOptions.choices(models, key: "model", for: settings)
  #expect(choices.map(\.value) == ["astra", "sol", "terra", "luna"])
  #expect(choices.map(\.available) == [false, true, true, false])
  #expect(AgentOptions.codexModel(settings, in: models) == "gpt-9.10-terra")
  settings.model = "sol"
  #expect(AgentOptions.codexModel(settings, in: models) == "gpt-9-sol")
  // A version saved by an earlier Wicket shows as its tier and moves to the newest one.
  settings.model = "gpt-8-sol"
  #expect(AgentOptions.tier(of: "gpt-8-sol", agent: .codex) == "sol")
  #expect(AgentOptions.codexModel(settings, in: models) == "gpt-9-sol")
  settings.model = "gpt-7-sol"
  // Without a listing, a tier is no Codex model: Codex picks; a full ID is still sent.
  #expect(AgentOptions.codexModel(settings, in: []) == "gpt-7-sol")
  settings.model = "sol"
  #expect(AgentOptions.codexModel(settings, in: []) == nil)
  // Only a tier or `gpt-<version>-<tier>` stands for a tier; the agent's other IDs are sent as saved.
  let custom = models + [AgentModel(id: "team-terra-preview")]
  settings.model = "team-terra-preview"
  #expect(AgentOptions.codexModel(settings, in: custom) == "team-terra-preview")
  settings.model = "terra"
  #expect(AgentOptions.codexModel(settings, in: custom) == "gpt-9.10-terra")
  #expect(AgentOptions.tier(of: "opus[1m]", agent: .claude) == nil)
  #expect(AgentOptions.tier(of: "claude-haiku-4-5-20251001", agent: .claude) == nil)
}

@Test func modelChoicesAreTierNamesLargestFirstWithOrWithoutAListing() throws {
  var settings = AgentConfiguration()
  for models in [try listed(.claude), []] {
    let claude = AgentOptions.choices(models, key: "model", for: settings)
    #expect(claude.map(\.title) == ["Fable", "Opus", "Sonnet", "Haiku"] && claude.allSatisfy(\.available))
    #expect(claude.map(\.value) == ["fable", "opus", "sonnet", "haiku"])
  }
  settings.agent = .codex
  for models in [try listed(.codex), []] {
    let chatGPT = AgentOptions.choices(models, key: "model", for: settings)
    #expect(chatGPT.map(\.title) == ["Astra", "Sol", "Terra", "Luna"] && chatGPT.allSatisfy(\.available))
    #expect(chatGPT.map(\.value) == ["astra", "sol", "terra", "luna"])
  }
}

@Test func effortSpeedAndModeChoicesFollowTheChosenModel() throws {
  var settings = AgentConfiguration()
  let models = try listed(.claude)
  func available(_ key: String) -> [String] {
    AgentOptions.choices(models, key: key, for: settings).filter(\.available).map(\.title)
  }
  #expect(available("effort") == ["Low", "Medium", "High", "X high"])
  #expect(available("speed") == ["Regular"] && !AgentOptions.offersFast(settings, models: models))
  settings.model = "opus"
  #expect(available("speed") == ["Regular", "Fast"] && AgentOptions.offersFast(settings, models: models))
  settings.model = "claude-haiku-4-5-20251001"
  #expect(available("effort").isEmpty)
  settings.model = "sonnet"
  settings.speed = "on"
  #expect(AgentOptions.offersFast(settings, models: models))
  let modes = AgentOptions.choices(models, key: "mode", for: settings)
  #expect(modes.map(\.title) == ["Ask", "Edits", "Auto", "Full"])
  #expect(modes.map(\.value) == ["default", "acceptEdits", "auto", "bypassPermissions"])
  settings.agent = .codex
  let codexModes = AgentOptions.choices([], key: "mode", for: settings)
  #expect(codexModes.map(\.title) == ["Ask", "Edits", "Auto", "Full"])
  #expect(codexModes.map(\.value) == ["read-only", "workspace-write", "agent", "agent-full-access"])
  #expect(AgentOptions.choices([], key: "speed", for: settings).first?.available == true)
}

@MainActor @Test func disconnectedAgentRoutesToSettingsAndLeavesExtensionActionsAvailable() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let broken = try extensionFolder(folder, name: "broken")
  try Data("{}".utf8).write(to: broken.appending(path: "wicket.json"))
  _ = try extensionFolder(folder, name: "failing", script: "exit 1", fields: ["fields": []])
  _ = try extensionFolder(folder, name: "ships", fields: ["fallback": true])

  let model = LauncherModel.testing(in: folder)
  let nav = model.navigator
  model.store.agentInstalled = { _ in false }
  model.store.discover = { _ in [] }
  model.agent.connect = { _, _, _ in
    Issue.record("A disconnected agent was started")
    return FakeAgent()
  }
  await model.extensions.reload()

  nav.input = "unmatched question"
  #expect(!nav.presentation.agentConnected && nav.presentation.searchPlaceholder == "Search…")
  #expect(nav.results.first?.row.id == "fallback")
  #expect(!nav.results.contains { $0.provider == "agent" })
  nav.input = "ships cargo"
  #expect(nav.results.first?.keywordArgument?.text == "cargo")
  #expect(!nav.results.contains { $0.provider == "agent" })
  let repair = try #require(nav.results.first { $0.row.id == "discovery-error" })
  nav.runRow(repair)
  #expect(nav.command?.id == "settings")
  #expect(nav.visibleCommand?.shown.fields["section"] == "extensions/broken")
  #expect(nav.results.contains { $0.row.title == "Needs repair" })
  #expect(nav.escape())

  nav.go(Address(id: "extension:failing"))
  await nav.settled()
  #expect(nav.presentation.problem != nil && !nav.presentation.agentConnected)
  #expect(nav.presentation.commandPlaceholder == "Ask about failing…")
  nav.input = "explain"
  #expect(!nav.presentation.returnAsksAgent)
  nav.run()
  #expect(nav.command?.id == "extension:failing" && !model.agent.active)
  nav.askAgent()
  #expect(nav.viewTitle == "Agent")
  #expect(nav.escape() && nav.command?.id == "extension:failing")

  let url = try #require(URL(string: "wicket://agent?input=draft"))
  nav.open(try #require(Address(url: url)))
  #expect(nav.viewTitle == "Agent" && nav.input.isEmpty && !model.agent.active)
  nav.go(SettingsCommand.address(""))
  nav.input = "unmatched question"
  #expect(nav.results.isEmpty)
  try Data("{".utf8).write(to: model.store.url)
  model.store.load()
  #expect(nav.page?.blocks.flatMap(\.rows).map(\.title) == ["Config needs attention", "Open Config Folder"])
  await model.store.discovery?.value
  await model.finish()
}

@MainActor
@Test(arguments: [(false, AgentCLI.SignIn.unknown, false), (true, .signedOut, false), (true, .unknown, true)])
func agentConnectionReflectsSignIn(installed: Bool, status: AgentCLI.SignIn, connected: Bool) async {
  let store = ConfigurationStore(url: .temporaryDirectory, agentInstalled: { _ in installed })
  store.checkSignIn = { _ in status }
  store.refreshSignIn()
  #expect(await eventually { store.signIn[.claude] == status })
  #expect(store.agentConnected == connected)
}

@MainActor @Test func reopeningProbesInstallationAndThrottlesSelectedAgentSignInChecks() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let model = LauncherModel.testing(in: folder)
  let nav = model.navigator
  let surface = RecordingSurface()
  nav.surface = surface
  var installed = true
  var probes = 0
  model.store.agentInstalled = { _ in
    probes += 1
    return installed
  }
  var signIn = AgentCLI.SignIn.signedOut
  model.store.checkSignIn = { _ in signIn }
  model.store.discover = { _ in [] }
  installed = false
  model.reopen()
  let probesAfterReopen = probes
  installed = true
  nav.input = "unmatched question"
  #expect(!nav.presentation.agentConnected && nav.results.isEmpty)
  #expect(probes == probesAfterReopen && model.store.signIn.isEmpty)

  model.reopen()
  #expect(probes == probesAfterReopen + 1)
  #expect(nav.presentation.agentConnected && nav.results.first?.provider == "agent")
  #expect(nav.presentation.searchPlaceholder == "Search or ask anything…")
  nav.go(SettingsCommand.address("agent", keepingPrevious: true))
  await model.store.discovery?.value
  #expect(!nav.presentation.agentConnected)
  #expect(nav.escape() && nav.results.isEmpty)

  let opened = Date()
  model.reopen(now: opened)
  #expect(Set(model.store.signInChecks.keys) == [.claude])
  await model.store.signInChecks[.claude]?.value
  #expect(!surface.presentation.agentConnected)

  model.reopen(now: opened.addingTimeInterval(30))
  #expect(model.store.signInChecks.isEmpty)
  var setup = OnboardingCommand.start
  setup.keepsPreviousScreen = true
  for address in [setup, SettingsCommand.address("agent", keepingPrevious: true)] {
    nav.go(address)
    #expect(Set(model.store.signInChecks.keys) == [.claude, .codex])
    for request in model.store.signInChecks.values { await request.value }
    #expect(nav.escape())
  }

  signIn = .signedIn
  model.reopen(now: opened.addingTimeInterval(59))
  #expect(model.store.signInChecks.isEmpty)
  model.reopen(now: opened.addingTimeInterval(60))
  #expect(Set(model.store.signInChecks.keys) == [.claude])
  #expect(!surface.presentation.agentConnected)
  #expect(await eventually { surface.presentation.agentConnected && nav.results.first?.provider == "agent" })
  await model.finish()
}

@MainActor @Test func discoveryCachesBothAgentsRefreshesStaleReportsAndIgnoresOldFormats() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  // A report from the ACP adapters has another shape. It reads as missing.
  try Data(#"{"configOptions":[{"id":"model"}],"updated":\#(Date().timeIntervalSince1970)}"#.utf8)
    .write(to: AgentDiscovery.url(.claude, in: folder))
  let store = ConfigurationStore(url: folder.appending(path: "config.json"))
  store.start()
  #expect(store.models.isEmpty)
  var agents: [AgentConfiguration.Agent] = []
  store.discover = { agent in
    agents.append(agent)
    return try await discoverRecorded(agent)
  }
  // Sign-in is checked with the options and remembered; questions never wait for it.
  store.checkSignIn = { $0 == .claude ? .signedIn : .signedOut }
  store.discoverOptions()
  store.discoverOptions()
  #expect(await eventually { store.catalogs.count == 2 })
  #expect(await eventually { store.signIn == [.claude: .signedIn, .codex: .signedOut] })
  #expect(Set(agents) == Set(AgentConfiguration.Agent.allCases))
  await store.discovery?.value
  store.discoverOptions()
  await store.discovery?.value
  #expect(agents.count == 2)
  #expect(store.models.contains { $0.id == "sonnet" })
  #expect(store.change { try $0.selectAgent("codex") })
  #expect(await eventually { store.configuration.agent.agent == .codex })
  #expect(store.models.contains { $0.id == "gpt-6.1-terra" })
  // A report older than an hour is refreshed.
  try JSONEncoder().encode(AgentCatalog(models: [], updated: 0)).write(
    to: AgentDiscovery.url(.claude, in: folder), options: .atomic)
  #expect(await eventually { store.catalogs[.claude]?.models.isEmpty == true })
  // Asking a CLI takes most of `eventually`'s second under load: await the discovery itself.
  store.discoverOptions()
  await store.discovery?.value
  #expect(store.catalogs[.claude]?.models.isEmpty == false, "\(store.discoveryStatus)")
  #expect(agents.count == 3)
}

@MainActor @Test func discoveryNotifiesOnceForItsCatalogWriteAndStillWatchesExternalEdits() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let store = ConfigurationStore(url: folder.appending(path: "config.json"))
  store.start()
  let discovered = [AgentModel(id: "discovered")]
  store.discover = { _ in discovered }
  store.checkSignIn = { _ in .unknown }
  var changes = 0
  store.onAgentOptionsChange = { _ in changes += 1 }
  store.discoverOptions()
  await store.discovery?.value
  #expect(store.catalogs[.claude]?.models == discovered && changes > 0)
  let discoveryChanges = changes

  try await Task.sleep(for: .milliseconds(500))
  #expect(changes == discoveryChanges)
  let external = [AgentModel(id: "external")]
  try AgentDiscovery.save(external, agent: .claude, in: folder)
  #expect(await eventually { changes == discoveryChanges + 1 && store.catalogs[.claude]?.models == external })
}

@MainActor @Test func discoveryTimeoutStopsTheCLIAndKeepsSavedValues() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let store = ConfigurationStore(url: folder.appending(path: "config.json"))
  store.start()
  #expect(await eventually { FileManager.default.fileExists(atPath: store.url.path) })
  #expect(store.change { try $0.set("model", to: "saved-model", in: "agent") })
  let pidFile = folder.appending(path: "pid")
  store.checkSignIn = { _ in .unknown }
  store.discover = { agent in
    try await AgentDiscovery.models(
      command: [
        "/usr/bin/python3", "-c",
        "import os,sys,time; open(sys.argv[1],'a').write(str(os.getpid())+'\\n'); sys.stdin.readline(); time.sleep(60)",
        pidFile.path,
      ],
      listing: ClaudeTranslator.listing, timeout: .milliseconds(150))
  }
  store.discoverOptions()
  #expect(await eventually { store.discoveryStatus["codex"]?.contains("Timed out") == true })
  #expect(store.configuration.agent.model == "saved-model")
  let pids = try String(contentsOf: pidFile, encoding: .utf8).split(separator: "\n").compactMap { pid_t($0) }
  #expect(pids.count == 2)
  #expect(await eventually { pids.allSatisfy { kill($0, 0) != 0 } })
  // A CLI that ends or lists nothing says so.
  await #expect(throws: AgentFailure.self) {
    try await AgentDiscovery.models(
      command: ["/usr/bin/false"], listing: ClaudeTranslator.listing, timeout: .seconds(5))
  }
  await #expect(throws: AgentFailure.self) {
    try await AgentDiscovery.models(
      command: ["/usr/bin/python3", fixtureURL("cli-peer.py").path, fixtureURL("claude-allow.jsonl").path],
      listing: Listing(arguments: [], send: [], models: { _ in [] }), timeout: .seconds(5))
  }
}

@MainActor @Test func slowOtherAgentDoesNotDelaySelectedAgentDiscovery() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let store = ConfigurationStore(url: root.appending(path: "config.json"))
  store.start()
  #expect(store.change { try $0.selectAgent("codex") })
  #expect(await eventually { store.configuration.agent.agent == .codex })
  let (blocked, release) = AsyncStream.makeStream(of: Void.self)
  var started: Set<AgentConfiguration.Agent> = []
  store.checkSignIn = { _ in .unknown }
  store.discover = { agent in
    started.insert(agent)
    if agent == .claude { for await _ in blocked {} }
    return try listed(agent)
  }
  store.discoverOptions()
  #expect(await eventually { store.catalogs[.codex] != nil })
  #expect(started == Set(AgentConfiguration.Agent.allCases) && store.catalogs[.claude] == nil)
  release.finish()
  await store.discovery?.value
  #expect(store.catalogs.count == 2)
}

@MainActor @Test(.enabled(if: ProcessInfo.processInfo.environment["WICKET_DISCOVER_OPTIONS"] == "1"))
func realCLIModelListingWithoutPrompt() async throws {
  for agent in [AgentConfiguration.Agent.claude, .codex] {
    let models = try await AgentDiscovery.discover(agent)
    print(
      "DISCOVERY ", agent.title, models.map { "\($0.id) (\($0.name)) efforts=\($0.efforts) fast=\($0.fast)" })
  }
}

@MainActor @Test func nonStreamingAnswersPublishOnlyAtMessageToolCompletionAndFailureBoundaries() async throws
{
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let fake = FakeAgent()
  let session = AgentSession(folder: folder)
  session.connect = { _, _, _ in fake }
  var settings = AgentConfiguration()
  settings.streamAnswers = false
  session.ask("Buffered", settings: settings)
  #expect(await eventually { fake.running })
  var changes = 0
  session.onChange = { changes += 1 }
  fake.text("First ")
  let started = changes
  fake.text("message")
  #expect(session.answer.isEmpty && changes == started)
  fake.tool("Search the web")
  // Text before a tool call is narration, never published.
  #expect(session.answer.isEmpty && session.status == "Search the web")
  fake.text("Second message", message: "a")
  #expect(session.answer.isEmpty)
  fake.text("Final ", message: "b")
  #expect(session.answer == "Second message")
  fake.text("answer", message: "b")
  let before = changes
  fake.end()
  #expect(await eventually { !session.busy })
  #expect(session.answer == "Second message\n\nFinal answer" && changes == before + 1)
  session.ask("Failure", settings: settings)
  #expect(await eventually { fake.running })
  fake.text("Partial answer")
  fake.onEvent(.failed("Failed"))
  #expect(await eventually { !session.busy })
  #expect(session.answer == "Partial answer" && session.problem == "Failed")
  await session.shutdown()
}

@MainActor @Test func bufferedAnswerLimitIncludesPreviouslyPublishedMessages() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let fake = FakeAgent()
  let session = AgentSession(folder: root)
  session.connect = { _, _, _ in fake }
  var config = AgentConfiguration()
  config.streamAnswers = false
  session.ask("Bound the whole answer", settings: config)
  #expect(await eventually { fake.running })
  // Cut off while hidden, the partial answer and its problem wait for the user like any ended turn.
  session.hidden()
  fake.text(String(repeating: "a", count: 600_000), message: "a")
  fake.text(String(repeating: "b", count: 500_000), message: "b")
  #expect(await eventually { !session.busy })
  #expect(session.problem == "Answer reached the 1 MB limit" && session.answer.utf8.count == 600_000)
  #expect(session.waiting)
  await session.shutdown()
}

@MainActor
@Test(arguments: [(false, AgentCLI.SignIn.unknown), (true, .signedOut), (true, .unknown), (true, .signedIn)])
func anUnreadyAgentShowsItsSignInCommandFirst(installed: Bool, status: AgentCLI.SignIn) async throws {
  let folder = try scratch()
  defer { removeHeadlessScratch(folder) }
  let model = LauncherModel.testing(in: folder)
  model.store.update { $0.agent.agent = .codex }
  model.store.agentInstalled = { _ in installed }
  model.store.checkSignIn = { _ in status }
  model.store.discover = { _ in [] }
  let nav = model.navigator
  let surface = RecordingSurface()
  nav.surface = surface
  nav.go(SettingsCommand.address("agent"))
  await model.store.discovery?.value

  let page = try #require(nav.page)
  let row = try #require(page.blocks.flatMap(\.rows).first { $0.target == "#row:cli-sign-in" })
  #expect(row.title?.hasPrefix("ChatGPT uses the Codex CLI") == true)
  if installed, status == .signedIn {
    #expect(nav.results.first?.row.id == "#field:agent" && row.target != nav.selectedTarget)
    #expect(nav.results.first { $0.row.id == row.target }?.row.actions.isEmpty == true)
  } else {
    #expect(nav.results.first?.row.id == row.target)
    nav.move(1)
    #expect(nav.presentation.returnLabel == "Copy Sign-in Command")
    let picked = nav.selected
    nav.run()
    #expect(surface.effects.contains(.run(.copy("codex login", title: "Copy Sign-in Command"), from: picked)))
  }
  await model.finish()
}
