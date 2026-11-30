import CryptoKit
import Foundation
import Observation

@MainActor @Observable
final class ConfigurationStore {
  let url: URL
  private(set) var configuration = Configuration()
  @ObservationIgnored private(set) var fingerprint: String?
  private(set) var problem: String?
  private(set) var writeProblem: String?
  var applyHotkey: (Shortcut) -> String? = { _ in nil }
  /// Why the launcher hotkey is not in effect, as its registration reports.
  var hotkeyProblem: String?
  /// Registers or removes a `hotkeys` binding before it is saved (`CommandHotKeys.set`).
  var applyBinding: (Shortcut?, HotkeyTarget) -> String? = { _, _ in nil }
  /// Why a `hotkeys` binding is not in effect, one line each, as registration reports.
  var bindingProblem: String?
  var bindingFailures: [HotkeyTarget: HotkeyRegistrations.Entry] = [:]
  /// Why the last hotkey recorded was not taken, for the launcher (no target) or a binding. The hotkeys in
  /// effect did not change, so it lasts only until the next recording starts or the panel hides.
  var rejection: (target: HotkeyTarget?, problem: String)?
  private(set) var catalogs: [AgentConfiguration.Agent: AgentCatalog] = [:]
  private(set) var discoveryStatus: [String: String] = [:]
  var models: [AgentModel] { catalogs[configuration.agent.agent]?.models ?? [] }
  var discover: (AgentConfiguration.Agent) async throws -> [AgentModel] = {
    try await AgentDiscovery.discover($0)
  }
  /// Each CLI's last sign-in check, kept while another check runs.
  private(set) var signIn: [AgentConfiguration.Agent: AgentCLI.SignIn] = [:]
  var agentInstalled: (AgentConfiguration.Agent) -> Bool {
    didSet { refreshAgentInstallation() }
  }
  private(set) var agentIsInstalled: Bool
  var agentConnected: Bool { agentIsInstalled && signIn[configuration.agent.agent] != .signedOut }
  var checkSignIn: (AgentConfiguration.Agent) async -> AgentCLI.SignIn = { await AgentCLI.signIn($0) }
  private(set) var signInChecks: [AgentConfiguration.Agent: Task<Void, Never>] = [:]
  private var lastAutomaticSignInCheck = Date.distantPast
  private(set) var discovery: Task<Void, Never>?
  var onAgentOptionsChange: (_ connectionChanged: Bool) -> Void = { _ in }
  /// After each load, with `configuration`: what was read, or when the file could not be read the
  /// stand-in (see `load`), so a broken file at launch still registers the launcher hotkey.
  var onChange: (Configuration) -> Void = { _ in }
  private var watcher: FileWatcher?
  private var optionsWatcher: FileWatcher?

  init(url: URL, agentInstalled: @escaping (AgentConfiguration.Agent) -> Bool = AgentCLI.installed) {
    self.url = url
    self.agentInstalled = agentInstalled
    agentIsInstalled = agentInstalled(AgentConfiguration().agent)
  }
  func refreshAgentInstallation() {
    let installed = agentInstalled(configuration.agent.agent)
    if installed != agentIsInstalled { changeAgentOptions { agentIsInstalled = installed } }
  }
  private func changeAgentOptions(_ update: () -> Void) {
    let wasConnected = agentConnected
    update()
    onAgentOptionsChange(wasConnected != agentConnected)
  }
  /// On first use, prefer Claude unless only Codex is installed.
  static func initialAgent(installed: (AgentConfiguration.Agent) -> Bool = AgentCLI.installed)
    -> AgentConfiguration.Agent
  {
    !installed(.claude) && installed(.codex) ? .codex : .claude
  }
  /// Creates the file when missing and reads it. Headless runs pass `watching: false`.
  func start(watching: Bool = true) {
    do {
      try ConfigurationFile(url: url).initializeIfNeeded { Self.initialAgent(installed: agentInstalled) }
    } catch { failed(error) }
    load()
    guard watching else { return }
    watcher = FileWatcher(paths: [url.path], latency: 0.15, filesOnly: true) {
      [weak self] _ in self?.reloadIfChanged()
    }
    optionsWatcher = FileWatcher(
      paths: AgentConfiguration.Agent.allCases.map {
        AgentDiscovery.url($0, in: url.deletingLastPathComponent()).path
      }, latency: 0.15, filesOnly: true
    ) { [weak self] _ in
      if let self, loadOptions() { onAgentOptionsChange(false) }
    }
    loadOptions()
  }
  @discardableResult private func loadOptions() -> Bool {
    let folder = url.deletingLastPathComponent()
    var options: [AgentConfiguration.Agent: AgentCatalog] = [:]
    for agent in AgentConfiguration.Agent.allCases {
      options[agent] = AgentDiscovery.load(agent, in: folder)
    }
    guard options != catalogs else { return false }
    catalogs = options
    return true
  }
  func discoverOptions() {
    refreshSignIn()
    guard discovery == nil else { return }
    discovery = Task { [weak self] in
      guard let self else { return }
      defer { discovery = nil }
      let requests = AgentConfiguration.Agent.allCases.map { agent in Task { await discoverOptions(agent) } }
      for request in requests { await request.value }
      for request in signInChecks.values { await request.value }
    }
  }
  func refreshSelectedSignIn(now: Date) {
    guard agentIsInstalled, !agentConnected, now.timeIntervalSince(lastAutomaticSignInCheck) >= 60,
      refreshSignIn(configuration.agent.agent)
    else { return }
    lastAutomaticSignInCheck = now
  }
  func refreshSignIn() {
    for agent in AgentConfiguration.Agent.allCases { refreshSignIn(agent) }
  }
  @discardableResult private func refreshSignIn(_ agent: AgentConfiguration.Agent) -> Bool {
    guard signInChecks[agent] == nil else { return false }
    signInChecks[agent] = Task { [weak self] in
      guard let self else { return }
      defer { signInChecks[agent] = nil }
      let status = await checkSignIn(agent)
      if signIn[agent] != status { changeAgentOptions { signIn[agent] = status } }
    }
    return true
  }

  private func discoverOptions(_ agent: AgentConfiguration.Agent) async {
    if catalogs[agent]?.isFresh == true { return }
    defer { onAgentOptionsChange(false) }
    discoveryStatus[agent.rawValue] = "Loading settings…"
    onAgentOptionsChange(false)
    do {
      try AgentDiscovery.save(try await discover(agent), agent: agent, in: url.deletingLastPathComponent())
      loadOptions()
      discoveryStatus[agent.rawValue] = nil
    } catch {
      discoveryStatus[agent.rawValue] =
        "Couldn't load \(agent.title) settings: \(error.localizedDescription) Saved choices are kept."
    }
  }
  @discardableResult func change(_ action: (ConfigurationFile) throws -> Void) -> Bool {
    do {
      try action(ConfigurationFile(url: url))
      writeProblem = nil
      load()
      return true
    } catch {
      writeProblem = "Couldn't save settings: \(error.localizedDescription)"
      return false
    }
  }
  func setHotkey(_ shortcut: Shortcut) {
    if let problem = applyHotkey(shortcut) {
      rejection = (nil, problem)
      return
    }
    rejection = nil
    hotkeyProblem = nil
    if !change({ try $0.set("hotkey", to: shortcut.description) }) {
      hotkeyProblem = applyHotkey(configuration.hotkey)
    }
  }
  /// The launcher's rule for a binding too: registered first, so a conflict keeps the working one and the
  /// file value; a failed save restores the registration.
  func bind(_ keys: Shortcut?, to target: HotkeyTarget) {
    if let problem = applyBinding(keys, target) {
      rejection = (target, problem)
      return
    }
    rejection = nil
    if !change({ try $0.bind(keys, to: target) }) {
      _ = applyBinding(configuration.hotkeys.first { $0.target == target }?.keys, target)
      rejection = writeProblem.map { (target, $0) }
    }
  }
  private func failed(_ error: any Error) {
    problem = "Config: \(error.localizedDescription)"
    onChange(configuration)
  }
  /// The watcher also reports the store's own writes, which `change` has loaded already. Loading the same
  /// file again redraws an open Settings page from it, so a slider step taken meanwhile would jump back.
  private func reloadIfChanged() {
    guard loaded, problem == nil, let data = try? Data(contentsOf: url), Self.fingerprint(data) == fingerprint
    else { return load() }
  }
  private static func fingerprint(_ data: Data) -> String {
    Data(SHA256.hash(data: data)).base64EncodedString()
  }
  /// Reads the file now. An invalid file keeps the last good configuration, or before one has loaded
  /// the defaults without extensions.
  func load() {
    do {
      let data = try Data(contentsOf: url)
      let updated = try JSONDecoder().decode(Configuration.self, from: data)
      if updated.agent.agent != configuration.agent.agent {
        agentIsInstalled = agentInstalled(updated.agent.agent)
      }
      configuration = updated
      fingerprint = Self.fingerprint(data)
      loaded = true
      problem = nil
      loadOptions()
      onChange(configuration)
    } catch {
      if !loaded { configuration.runsExtensions = false }
      failed(error)
    }
  }
  private var loaded = false
}
