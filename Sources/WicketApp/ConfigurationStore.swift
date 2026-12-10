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
  /// What each known agent last reported it offers (`AgentDiscovery`).
  private(set) var catalogs: [AgentID: AgentCatalog] = [:]
  private(set) var discoveryStatus: [AgentID: String] = [:]
  var catalog: AgentCatalog? { catalogs[configuration.agent.agent] }
  var models: [AgentModel] { catalog?.models ?? [] }
  var discover: (AgentID) async throws -> AgentCatalog = { try await AgentDiscovery.discover($0) }
  /// Asks an ACP agent with the user's saved choices for it.
  var probeACP:
    (AgentDescriptor, [String: String]) async throws -> (catalog: AgentCatalog, signIn: AgentCLI.SignIn) = {
      try await AgentDiscovery.probeACP($0, options: $1)
    }
  /// Each agent's last sign-in check, kept while another check runs.
  private(set) var signIn: [AgentID: AgentCLI.SignIn] = [:]
  var agentInstalled: (AgentID) -> Bool {
    didSet { refreshAgentInstallation() }
  }
  private(set) var agentIsInstalled: Bool
  /// Installed and not known to be signed out: an agent that can't be checked counts as connected.
  var agentConnected: Bool { agentIsInstalled && signIn[configuration.agent.agent] != .signedOut }
  var checkSignIn: (AgentID) async -> AgentCLI.SignIn = { await AgentCLI.signIn($0) }
  private(set) var signInChecks: [AgentID: Task<Void, Never>] = [:]
  private var lastAutomaticSignInCheck = Date.distantPast
  private(set) var discovery: Task<Void, Never>?
  /// The agent `discovery` lists, so selecting another one while it runs lists that one next.
  private var discovering: AgentID?
  /// Identifies the latest queued discovery task so an earlier run never clears a newer one.
  private var discoveryGeneration = 0
  /// Agents whose choices changed while their discovery ran, so it runs once more with the latest.
  private var rediscover: Set<AgentID> = []
  /// Agents whose forced discovery failed, so reopening Settings retries even while the old cache is fresh.
  private var staleDiscovery: Set<AgentID> = []
  var onAgentOptionsChange: (_ connectionChanged: Bool) -> Void = { _ in }
  /// After each load, with `configuration`: what was read, or when the file could not be read the
  /// stand-in (see `load`), so a broken file at launch still registers the launcher hotkey.
  var onChange: (Configuration) -> Void = { _ in }
  private var watcher: FileWatcher?
  private var optionsWatcher: FileWatcher?

  init(url: URL, agentInstalled: @escaping (AgentID) -> Bool = AgentCLI.installed) {
    self.url = url
    let folder = url.deletingLastPathComponent()
    probeACP = { try await AgentDiscovery.probeACP($0, options: $1, folder: folder) }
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
  /// On first use, the first installed agent in Settings' order, or Claude.
  static func initialAgent(installed: (AgentID) -> Bool = AgentCLI.installed) -> AgentID {
    AgentDescriptor.all.first { installed($0.id) }?.id ?? .claude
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
      paths: AgentDescriptor.all.map { AgentDiscovery.url($0.id, in: url.deletingLastPathComponent()).path },
      latency: 0.15, filesOnly: true
    ) { [weak self] _ in
      if let self, loadOptions() { onAgentOptionsChange(false) }
    }
    loadOptions()
  }
  @discardableResult private func loadOptions() -> Bool {
    let folder = url.deletingLastPathComponent()
    var options: [AgentID: AgentCatalog] = [:]
    for agent in AgentDescriptor.all { options[agent.id] = AgentDiscovery.load(agent.id, in: folder) }
    guard options != catalogs else { return false }
    catalogs = options
    return true
  }
  /// Checks the selected agent's sign-in and, when what it offers is stale or `force`d, asks it in the
  /// background: a direct CLI lists its models, and an installed ACP agent starts a session that sends no
  /// prompt (`AgentDiscovery.probeACP`), again while it is signed out. Only Settings ▸ Agent asks an ACP
  /// agent, forcing a new probe when a choice changes because one option's choices can depend on
  /// another's. Other agents are asked once selected.
  func discoverOptions(force: Bool = false) {
    let agent = configuration.agent.agent
    refreshSignIn()
    let acp = if case .acp = AgentDescriptor.find(agent)?.kind { agentIsInstalled } else { false }
    guard acp || AgentDiscovery.listing(agent) != nil else { return }
    if force { staleDiscovery.insert(agent) }
    if discovering == agent {
      if force { rediscover.insert(agent) }
      return
    }
    let optionsChanged =
      acp && catalogs[agent]?.forOptions != nil
      && catalogs[agent]?.forOptions != (configuration.agent.options[agent] ?? [:])
    guard
      force || staleDiscovery.contains(agent) || catalogs[agent]?.isFresh != true || optionsChanged
        || acp && signIn[agent] == .signedOut
    else { return }
    discovering = agent
    discoveryGeneration += 1
    let run = discoveryGeneration
    let before = discovery
    discovery = Task { [weak self] in
      await before?.value
      guard let self else { return }
      repeat {
        rediscover.remove(agent)
        await discoverOptions(agent)
        await signInChecks[agent]?.value
      } while rediscover.contains(agent)
      guard discoveryGeneration == run else { return }
      discovering = nil
      discovery = nil
    }
  }
  func refreshSelectedSignIn(now: Date) {
    guard agentIsInstalled, !agentConnected, now.timeIntervalSince(lastAutomaticSignInCheck) >= 60,
      refreshSignIn(configuration.agent.agent)
    else { return }
    lastAutomaticSignInCheck = now
  }
  /// Checks the selected agent's sign-in.
  func refreshSignIn() { refreshSignIn(configuration.agent.agent) }
  @discardableResult private func refreshSignIn(_ agent: AgentID) -> Bool {
    guard signInChecks[agent] == nil else { return false }
    signInChecks[agent] = Task { [weak self] in
      guard let self else { return }
      defer { signInChecks[agent] = nil }
      let status = await checkSignIn(agent)
      // An ACP agent has no offline status check; keep an observed sign-in or sign-out result.
      if status == .notChecked, signIn[agent] == .signedOut || signIn[agent] == .signedIn { return }
      recordSignIn(status, for: agent)
    }
    return true
  }
  /// What a check or a turn found out about the agent's sign-in.
  func recordSignIn(_ status: AgentCLI.SignIn, for agent: AgentID) {
    if signIn[agent] != status { changeAgentOptions { signIn[agent] = status } }
  }
  /// Saves what an agent reported it offers, as discovery does, so Settings shows it next.
  func recordCatalog(_ catalog: AgentCatalog, for agent: AgentID) {
    do {
      try AgentDiscovery.save(catalog, agent: agent, in: url.deletingLastPathComponent())
      if loadOptions() { onAgentOptionsChange(false) }
    } catch {
      discoveryStatus[agent] = "Couldn't save \(agent.title) settings: \(error.localizedDescription)"
    }
  }

  private func discoverOptions(_ agent: AgentID) async {
    defer { onAgentOptionsChange(false) }
    discoveryStatus[agent] = "Loading settings…"
    onAgentOptionsChange(false)
    do {
      let catalog: AgentCatalog
      if let descriptor = AgentDescriptor.find(agent), case .acp = descriptor.kind {
        let probedOptions = configuration.agent.options[agent] ?? [:]
        let (found, status) = try await probeACP(descriptor, probedOptions)
        recordSignIn(status, for: agent)
        // A signed-out agent reports no options: the ones it reported before stay.
        guard status != .signedOut else {
          discoveryStatus[agent] = nil
          return
        }
        // If config.json changed while probing (e.g. an external edit), re-probe with the latest choices
        // rather than saving options from an earlier model as fresh.
        if (configuration.agent.options[agent] ?? [:]) != probedOptions {
          rediscover.insert(agent)
          return
        }
        catalog = found
      } else {
        catalog = try await discover(agent)
      }
      // Saved even without options, so an agent that offers none isn't asked on every visit.
      try AgentDiscovery.save(catalog, agent: agent, in: url.deletingLastPathComponent())
      staleDiscovery.remove(agent)
      loadOptions()
      discoveryStatus[agent] = nil
    } catch {
      discoveryStatus[agent] =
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
    problem = "Config: " + decodingMessage(error)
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
