import AVFoundation
import AppKit
import CryptoKit
import ServiceManagement

/// The in-panel preferences, backed by the configuration store and extension catalog.
@MainActor final class SettingsCommand: HostCommand {
  nonisolated static let title = "Settings"
  nonisolated static let row: Result = {
    var address = Address(id: "settings")
    address.keepsPreviousScreen = true
    return Result(
      provider: "settings",
      row: Row(
        id: "open", title: title, icon: "gearshape", actions: [.run(address)], keywords: ["preferences"]))
  }()
  nonisolated static let descriptor = CommandDescriptor(
    name: title, fields: [.init(name: "query", type: .text, placeholder: "Search Settings…")],
    submits: false, restoresUnfilteredView: true, stopsAutomaticDictation: true,
    resumesAfterExternalAction: true, keepsRunningAnswer: true,
    refreshesOnClipboardChange: { $0["section"] == "extensions/clipboard" }, asksAbout: true)

  let id = "settings"
  let store: ConfigurationStore
  let extensions: ExtensionHost
  let runs: AgentHistory?
  let clipboard: ClipboardHistory?
  var microphoneStatus: () -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: .audio) }
  var automaticChecks: (() -> Bool)?
  var setAutomaticChecks: (Bool) -> Void = { _ in }
  var version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
  var loginStatus: () -> SMAppService.Status = { SMAppService.mainApp.status }
  private var loginProblem: String?
  private var writing = false
  var catalog: Catalog?
  private var catalogProgress: [String: String] = [:]
  var catalogChangeFinished: (String, String?) -> Void = { _, _ in }
  var extensionEnabled: ([Permission]) -> Void = { _ in }
  struct Recording {
    let target: HotkeyTarget?
    let rejected: Bool
  }
  var recording: Recording?

  init(
    store: ConfigurationStore, extensions: ExtensionHost, runs: AgentHistory?,
    clipboard: ClipboardHistory? = nil
  ) {
    self.store = store
    self.extensions = extensions
    self.runs = runs
    self.clipboard = clipboard
  }

  nonisolated static func isAvailable(in configuration: Configuration, extensions: [String]) -> Bool { true }

  nonisolated static func address(
    _ section: String, focus: String? = nil, keepingPrevious: Bool = false
  ) -> Address {
    var address = Address(id: "settings", input: section.isEmpty ? nil : section, focus: focus, link: true)
    address.keepsPreviousScreen = keepingPrevious
    return address
  }

  nonisolated static func extensionSection(_ id: String) -> String {
    let name = Address(id: id).extensionName ?? id
    let needsPrefix = builtins[name] != nil || name.hasPrefix("extension:")
    return "extensions/" + (needsPrefix ? id : name)
  }
  private static func source(in section: String) -> String? {
    guard section.hasPrefix("extensions/") else { return nil }
    let name = String(section.dropFirst("extensions/".count))
    return builtins[name] != nil || name.hasPrefix("extension:") ? name : "extension:" + name
  }

  nonisolated static func extensionAddress(_ id: String, keepingPrevious: Bool = false) -> Address {
    address(extensionSection(id), keepingPrevious: keepingPrevious)
  }

  private var directory: CommandDirectory { .init(extensions: extensions, hosts: [], store: store) }
  private var config: Configuration { store.configuration }
  private var configFolder: URL { store.url.deletingLastPathComponent() }
  private var sources: [Configuration.ProviderEntry] { config.sources(extensions: extensions.ids) }

  static func listAddress(
    _ folder: String, _ list: String, entry: String? = nil, keepingPrevious: Bool = false
  ) -> Address {
    address(
      "extensions/" + folder + "/" + list, focus: entry.map { "item:" + $0 }, keepingPrevious: keepingPrevious
    )
  }

  static func entryAddress(
    _ folder: String, _ list: SettingList, values: [String: String], entry: String? = nil
  ) -> Address {
    var address = listAddress(folder, list.name, keepingPrevious: true)
    var fields = ["section": address.input ?? "", "form": "true"]
    fields["entry"] = entry
    let initial = entry == nil ? list.valuesForNewEntry(values) : values
    for field in list.fields {
      fields["original-" + settingID(field.name)] = initial[field.name]
    }
    address.input = nil
    address.fields = fields
    return address
  }

  func route(_ address: Address, from origin: String?) -> Address {
    var address = address
    if address.fields == nil && address.action == nil || !address.link && origin != id {
      var section = address.input ?? ""
      // Website links address the original catalog checklist fields.
      if section == "extension-catalog",
        let entry = catalog?.entries.first(where: { address.focus == "field:" + Self.settingID($0.id) })
      {
        section = "extension-catalog/" + entry.id
        address.focus = nil
      }
      if address.focus == nil, catalogName(in: section) != nil { address.focus = "row:install" }
      let parts = section.split(separator: "/", omittingEmptySubsequences: false)
      if let (folder, list) = list(in: parts.count == 2 ? "extensions/" + section : section) {
        if let focus = address.focus, focus.hasPrefix("item:") {
          address.focus = "row:" + Self.entryID(list, String(focus.dropFirst("item:".count)))
        } else if address.focus == nil {
          address.focus =
            "row:"
            + (entries(in: list, folder: folder).first?["id"].map {
              Self.entryID(list, $0)
            } ?? Self.settingID(list.name))
        }
        section = Self.extensionSection("extension:" + folder)
      }
      address.fields = ["section": section]
      address.input = ""
      address.link = true
    }
    if address.fields?["section"] == "agent", address.link {
      store.discoverOptions()
    }
    return address
  }

  func refreshesAfterDataChange() -> Bool { !writing }

  func removeExtension(_ id: String, trash: Bool) throws -> Address? {
    guard store.problem == nil, let name = Address(id: id).extensionName else { return nil }
    if trash {
      try extensions.trash(id)
    } else {
      defer { extensions.rescan() }
      try Catalog.remove(name, in: configFolder)
    }
    return Self.address("extensions", focus: "item:" + id)
  }

  func restoreOriginal(_ id: String) {
    guard store.problem == nil, let catalog, let name = restoreCandidate(id) else { return }
    changeCatalog(name, in: Self.extensionSection(id), progress: "Restoring…") {
      try await catalog.restoreOriginal(name)
    }
  }

  private func restoreCandidate(_ id: String) -> String? {
    guard extensions.locations[id]?.changed == true, let name = Address(id: id).extensionName,
      catalogEntry(name) != nil
    else { return nil }
    return name
  }

  func rootActions(for result: Result) -> [RowAction] {
    guard Self.builtins[result.provider] != nil || extensions.ids.contains(result.provider) else { return [] }
    return [.run(Self.extensionAddress(result.provider, keepingPrevious: true), title: "Settings…")]
  }

  func preview(_ change: Page.Control.Change, in request: ProviderRequest) -> ProviderView {
    guard request.fields["section"] == "appearance", store.problem == nil else { return view(for: request) }
    return appearance(preview: appearancePreview(for: change))
  }

  func appearancePreview(for change: Page.Control.Change) -> PaletteSurfaceStyle? {
    guard change.name == "opacity", let value = Field.number(change.value) else { return nil }
    return .init(opacity: value)
  }

  func setup(for request: ProviderRequest, preview: PaletteSurfaceStyle? = nil) -> ProviderView {
    if let problem = store.problem { return brokenConfig(problem) }
    writing = true
    if config.onboarded == false { store.change { try $0.set("onboarded", to: true) } }
    if request.event == .action, let action = request.action {
      switch action {
      case "agent": apply(action, section: "agent", fields: request.fields)
      case "appearance", "opacity": apply(action, section: "appearance", fields: request.fields)
      default:
        if let entry = orderedCatalog.first(where: { Self.settingID($0.id) == action }),
          let enabled = request.fields[action].flatMap(Bool.init), catalogProgress[entry.id] == nil
        {
          let id = "extension:" + entry.id
          if extensions.locations[id] != nil {
            setEnabled(id, to: enabled)
          } else if enabled {
            install(entry, from: OnboardingCommand.commandID)
          }
        }
      }
    }
    writing = false

    var page = CommandPage(title: OnboardingCommand.title, owner: OnboardingCommand.commandID)
    page.heading("Shortcut")
    page.card(launcherHotkey(in: &page))
    page.heading("Appearance")
    page.card(appearanceFields(in: &page, preview: preview))
    page.heading("Agent")
    let (status, icon, tone) = setupAgentStatus()
    var agent = agentField(label: "Agent harness", description: status)
    agent.descriptionIcon = icon
    agent.descriptionTone = tone
    page.card(page.field(agent))
    page.heading("Featured Extensions")
    if catalog?.entries.isEmpty == false {
      setupCatalogRows(in: &page)
    } else {
      page.paragraph("No extensions available.")
    }
    var view = page.view
    view.surfaceStyle = preview
    view.keepsTurnOnRefresh = true
    return view
  }

  func agentContext(from shown: CommandScreen.Shown) -> AgentContext? {
    let section = shown.fields["section"] ?? ""
    let address =
      Address(id: id, input: section.isEmpty || section == "root" ? nil : section).linkComponents.string
      ?? "wicket://settings"
    let detail = "The user asked from \(address). Settings are in \(store.url.path.debugDescription)."
      .replacingOccurrences(
        of: #"<(?=/?context\b)"#, with: "&lt;", options: [.regularExpression, .caseInsensitive])
    return AgentContext(name: Self.title, text: "<context>\(detail)</context>")
  }

  func view(for request: ProviderRequest) -> ProviderView {
    var view = makeView(for: request)
    view.keepsTurnOnRefresh = true
    return view
  }

  private func makeView(for request: ProviderRequest) -> ProviderView {
    let section = request.fields["section"] ?? ""
    if let problem = store.problem { return brokenConfig(problem) }
    if request.event == .action, let action = request.action {
      writing = true
      defer { writing = false }
      apply(action, section: section, fields: request.fields)
      // Settings ▸ Agent offers the newly selected agent's options; Setup only shows its sign-in.
      if section == "agent", action == "agent" { store.discoverOptions() }
    }

    let view: ProviderView
    switch section {
    case "", "root": view = ProviderView(items: rootRows(), title: Self.title)
    case "aliases":
      if let address = request.fields["target"], let target = HotkeyTarget(address) {
        return aliasForm(target, fields: request.fields)
      }
      view = aliases()
    case "general": view = general()
    case "appearance": view = appearance()
    case "extensions": view = ProviderView(items: extensionRows(), title: "Extensions")
    case "extension-catalog": view = catalogPage()
    case "voice": view = voice()
    case "agent": view = agent()
    default:
      if let name = catalogName(in: section) {
        view = catalogDetail(name)
        break
      }
      if request.fields["form"] == "true", let (folder, list) = list(in: section) {
        return entryForm(folder, list, fields: request.fields)
      }
      view = extensionPage(Self.source(in: section) ?? "")
    }
    let query = request.input
    guard !query.allSatisfy(\.isWhitespace) else { return view }
    let candidates: [Row]
    if let page = view.nativePage {
      let targets: [Row] = page.targets.compactMap { target in
        guard target.id.hasPrefix("#field:") || target.id.hasPrefix("#row:") else { return nil }
        let focus = String(target.id.dropFirst())
        let alias = Self.settings.first { $0.section == section && $0.focus == focus }?.title
        return Self.searchRow(
          alias ?? target.title, section: section, subtitle: target.subtitle ?? view.title, focus: focus,
          tone: target.tone)
      }
      if let id = Self.source(in: section), let command = extensions.commands[id] {
        candidates =
          targets
          + command.manifest.settings.compactMap(\.list).map {
            Self.listSearchRow($0, in: command)
          }
      } else {
        candidates = targets
      }
    } else {
      candidates = view.items + (section.isEmpty || section == "root" ? searchRows() : [])
    }
    let index = SearchIndex(candidates)
    let matches =
      section == "extension-catalog"
      ? index.best(SearchQuery(query), limit: candidates.count).map(\.row)
      : index.matches(query)
    let items =
      matches.isEmpty && store.agentConnected
      ? [Row(id: "ask", title: "Ask agent", subtitle: query, icon: "sparkles", actions: [.send(query)])]
      : matches
    return ProviderView(items: items, title: view.title)
  }

  private func apply(_ action: String, section: String, fields: [String: String]) {
    let source = Self.source(in: section)
    let command = source.flatMap { extensions.commands[$0] }
    if action == "install", let name = catalogName(in: section), let entry = catalogEntry(name),
      extensions.locations["extension:" + name] == nil
    {
      install(entry, from: section)
      return
    }
    if action == "enabled", let id = fields["source"] ?? source,
      sources.contains(where: { $0.id == id }),
      let value = fields["enabled"], let enabled = Bool(value)
    {
      setEnabled(id, to: enabled)
      return
    }
    if action == "delete-entry", let command, let entry = fields["entry"],
      let list = command.manifest.settings.first(where: { $0.name == fields["list"] })?.list
    {
      store.change {
        try $0.changeEntry(in: list, folder: command.folder.lastPathComponent, id: entry, values: nil)
      }
    } else if section == "extensions/clipboard", action == "clear-clipboard" {
      clipboard?.clear()
    } else if section == "general" {
      switch action {
      case "resultsOnlyWhenTyping":
        if let value = fields[action].flatMap(Bool.init) { store.change { try $0.set(action, to: value) } }
      case "automaticChecks":
        if let value = fields[action].flatMap(Bool.init) { setAutomaticChecks(value) }
      case "launchAtLogin":
        if let value = fields[action].flatMap(Bool.init) {
          do {
            if value { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginProblem = nil
          } catch {
            loginProblem = "macOS couldn’t change Launch at Login. \(error.localizedDescription)"
          }
        }
      default: break
      }
    } else if section == "appearance", let value = fields[action] {
      switch action {
      case "appearance":
        if let mode = Configuration.Appearance(rawValue: value) {
          store.change { try $0.set(action, to: mode.rawValue) }
        }
      case "textSize":
        if let size = Configuration.TextSize(rawValue: value) {
          store.change { try $0.set(action, to: size.rawValue) }
        }
      case "opacity":
        if let number = Field.number(value), opacityField().canonical(value) != nil {
          store.change { try $0.set(action, to: number) }
        }
      default: break
      }
    } else if section == "voice", action == "listenOnOpen", let enabled = fields[action].flatMap(Bool.init) {
      store.change { try $0.set("enabled", to: enabled, in: "voice") }
    } else if section == "agent" {
      applyAgent(action, fields: fields)
    } else if let command,
      let setting = command.manifest.settings.first(where: { Self.settingID($0.name) == action }),
      case .field(let field) = setting,
      let value = fields[action], value.isEmpty || field.canonical(value) != nil
    {
      store.change {
        try $0.set(
          field.name, to: value.isEmpty || value == field.default ? nil : value,
          forExtension: command.folder.lastPathComponent)
      }
    }
  }

  private func setEnabled(_ id: String, to enabled: Bool) {
    guard config.isEnabled(id, extensions: extensions.ids) != enabled else { return }
    if store.change({ try $0.setProvider(id, enabled: enabled) }), enabled {
      notifyExtensionEnabled(id)
    }
  }

  private func notifyExtensionEnabled(_ id: String) {
    if let permissions = extensions.commands[id]?.manifest.permissions, !permissions.isEmpty,
      config.isEnabled(id, extensions: extensions.ids)
    {
      extensionEnabled(permissions)
    }
  }

  private func applyAgent(_ action: String, fields: [String: String]) {
    switch action {
    case "agent":
      guard let value = fields[action], let agent = AgentDescriptor.find(AgentID(rawValue: value))?.id,
        agent != config.agent.agent
      else { return }
      store.change { try $0.selectAgent(value) }
      store.refreshSignIn()
    case "streamAnswers":
      if let enabled = fields[action].flatMap(Bool.init) {
        store.change { try $0.set(action, to: enabled, in: "agent") }
      }
    case "clear-stale-options":
      let stale = AgentOptions.staleKeys(config.agent, catalog: store.catalog)
      if !stale.isEmpty { store.change { try $0.clearAgentOptions(stale, for: config.agent.agent) } }
    case "answerRetention":
      let steps = AgentConfiguration.AnswerRetention.allCases
      if let index = fields[action].flatMap(Int.init), steps.indices.contains(index) {
        store.change { try $0.set("answerRetentionSeconds", to: steps[index].rawValue, in: "agent") }
      }
    default:
      // The agent's own options: only a choice its field offers now is saved.
      guard action.hasPrefix(AgentOptions.actionPrefix),
        let field = AgentOptions.fields(config.agent, catalog: store.catalog).first(where: {
          $0.action == action
        }),
        let value = fields[field.name],
        field.options?.contains(where: { $0.value == value && $0.enabled }) == true
      else { return }
      let key = String(action.dropFirst(AgentOptions.actionPrefix.count))
      // One ACP option's choices can depend on another's, such as thinking levels on the model.
      if store.change({ try $0.setAgentOption(key, to: value, for: config.agent.agent) }),
        case .acp = AgentDescriptor.find(config.agent.agent)?.kind
      {
        store.discoverOptions(force: true)
      }
    }
  }

  private static func settingID(_ name: String) -> String {
    if name.wholeMatch(of: /[A-Za-z0-9_.-]{1,56}/) != nil { return "setting-" + name }
    // Manifest keys can use characters and lengths outside the page field name grammar.
    let digest = Data(SHA256.hash(data: Data(name.precomposedStringWithCanonicalMapping.utf8)))
      .base64EncodedString()
      .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    return "setting." + digest.dropLast()
  }

  private func row(
    _ id: String, _ title: String, _ subtitle: String, icon: String,
    keywords: [String]? = nil, action: RowAction
  ) -> Row {
    Row(id: id, title: title, subtitle: subtitle, icon: icon, actions: [action], keywords: keywords)
  }

  private func rootRows() -> [Row] {
    let enabled = sources.count(where: \.enabled)
    let login = loginStatus()
    let signs = store.signIn[config.agent.agent]
    let agentStatus =
      signs.map { $0 == .signedIn ? " · Signed in" : $0 == .signedOut ? " · Signed out" : "" } ?? ""
    let rows: [(String, String, String, String, RowAction)] = [
      (
        "general", "General", config.hotkey.symbols + (login == .enabled ? " · Opens at login" : ""),
        "gearshape", .run(Self.address("general", keepingPrevious: true), title: "Open")
      ),
      (
        "aliases", "Aliases",
        config.aliases.isEmpty ? "Set an alias with ⌘K on a result" : "\(config.aliases.count) saved",
        "textformat.abc", .run(Self.address("aliases", keepingPrevious: true), title: "Open")
      ),
      (
        "appearance", "Appearance",
        "\(config.appearance.rawValue.capitalized) · \(config.textSize.rawValue.capitalized) text",
        "circle.lefthalf.filled", .run(Self.address("appearance", keepingPrevious: true), title: "Open")
      ),
      (
        "voice", "Voice", config.voice.listenOnOpen ? "Listens when Wicket opens" : "Listens on demand",
        "waveform", .run(Self.address("voice", keepingPrevious: true), title: "Open")
      ),
      (
        "agent", "Agent", config.agent.agent.title + agentStatus, "sparkles",
        .run(Self.address("agent", keepingPrevious: true), title: "Open")
      ),
      (
        "extensions", "Extensions", "\(enabled) on · \(sources.count - enabled) off", "puzzlepiece.extension",
        .run(Self.address("extensions", keepingPrevious: true), title: "Open")
      ),
    ]
    let problems =
      [store.hotkeyProblem, store.bindingProblem].compactMap { $0 }.first.map {
        [
          row(
            "hotkey-problem", "Hotkey needs attention", $0, icon: "exclamationmark.triangle",
            action: .run(Self.address("general", keepingPrevious: true), title: "Open"))
        ]
      } ?? []
    var setup = OnboardingCommand.start
    setup.keepsPreviousScreen = true
    return problems + rows.map { row($0.0, $0.1, $0.2, icon: $0.3, action: $0.4) }
      + [
        Row(
          id: OnboardingCommand.commandID, title: OnboardingCommand.title,
          icon: OnboardingCommand.row.row.icon,
          actions: [.run(setup, title: "Open")])
      ]
  }

  private nonisolated static let settings: [(section: String, title: String, focus: String)] = [
    ("general", "Open Wicket", "row:launcher-hotkey"),
    ("general", "Launch at Login", "field:launchAtLogin"),
    ("general", "Only show results when typing", "field:resultsOnlyWhenTyping"),
    ("general", "Open Config Folder", "row:config-folder"),
    ("general", "Check for updates automatically", "field:automaticChecks"),
    ("general", "Check for Updates", "row:updates"),
    ("appearance", "Opacity", "field:opacity"),
    ("appearance", "Text size", "field:textSize"),
    ("voice", "Listen when Wicket opens", "field:listenOnOpen"),
    ("voice", "Microphone Permission", "row:microphone-permission"),
    ("voice", "Open Microphone Settings", "row:microphone-settings"),
    ("agent", "Model", "field:model"),
    ("agent", "Reasoning effort", "field:effort"),
    ("agent", "Permissions", "field:mode"),
    ("agent", "Speed", "field:speed"),
    ("agent", "Stream answers", "field:streamAnswers"),
    ("agent", "Return to search after", "field:answerRetention"),
    ("agent", "CLI Sign-in", "row:cli-sign-in"),
    ("agent", "Agent History", "row:saved-runs"),
    ("agent", "Clear History", "row:clear-history"),
    ("extensions/clipboard", "Clear Clipboard History", "row:clear-clipboard"),
  ]

  private nonisolated static func searchRow(
    _ title: String, section: String, subtitle: String?, focus: String, tone: ActionTone? = nil
  ) -> Row {
    Row(
      id: section + "/" + focus, title: title, subtitle: subtitle, icon: "gearshape",
      actions: [.run(address(section, focus: focus, keepingPrevious: true), title: "Open")], tone: tone)
  }

  // Individual settings compete with regular root results only for full names.
  // Keep extension-defined labels and settings that depend on services inside Settings search.
  private nonisolated static let rootIndex = SearchIndex(
    [
      Row(
        id: "extensions", title: "Extensions", icon: "puzzlepiece.extension",
        actions: [.run(address("extensions", keepingPrevious: true))])
    ]
      + settings.compactMap { section, title, focus in
        switch focus {
        case "field:automaticChecks", "row:updates", "field:speed", "row:saved-runs", "row:clear-history",
          "row:clear-clipboard":
          return nil
        default:
          return searchRow(
            title, section: section, subtitle: "Settings › " + section.capitalized, focus: focus)
        }
      })

  func rootMatches(_ query: SearchQuery) -> [SearchIndex.Match] {
    guard !query.scalars.isEmpty else { return [] }
    let matches = Self.rootIndex.scored(query)
    let needsAgentFields = matches.contains { $0.row.id.hasPrefix("agent/field:") }
    let agentFields =
      needsAgentFields
      ? Set(AgentOptions.fields(config.agent, catalog: store.catalog).map { "field:" + $0.name }) : []
    return matches.filter { match in
      if match.row.id == "extensions" { return true }
      guard store.problem == nil, match.quality?.tier == 2 else { return false }
      if match.row.id.hasPrefix("agent/field:"),
        let focus = match.row.id.split(separator: "/", maxSplits: 1).last.map(String.init),
        ["field:model", "field:effort", "field:mode"].contains(focus)
      {
        return agentFields.contains(focus)
      }
      return true
    }
  }

  private func searchRows() -> [Row] {
    let core = Self.settings.compactMap { section, title, focus -> Row? in
      switch focus {
      case "field:automaticChecks" where automaticChecks == nil, "row:updates" where automaticChecks == nil:
        return nil
      // The selected agent's own options are built dynamically below from its actual fields.
      case "field:model", "field:effort", "field:mode", "field:speed":
        return nil
      case "row:saved-runs" where runs == nil: return nil
      case "row:clear-history" where runs?.canClear != true: return nil
      case "row:clear-clipboard":
        guard clipboard?.canClear == true else { return nil }
        return Self.searchRow(
          title, section: section, subtitle: ClipboardHistory.title, focus: focus,
          tone: .destructive)
      default:
        return Self.searchRow(
          title, section: section, subtitle: section.capitalized, focus: focus,
          tone: focus == "row:clear-history" ? .destructive : nil)
      }
    }
    let options = extensions.commands.values.sorted { $0.manifest.name < $1.manifest.name }.flatMap {
      command in
      let section = Self.extensionSection(command.id)
      let subtitle = command.manifest.name
      return command.manifest.settings.flatMap { setting -> [Row] in
        switch setting {
        case .field(let field):
          if field.type == .choice, availableChoices(field)?.isEmpty == true { return [] }
          return [
            Self.searchRow(
              field.label ?? field.title, section: section, subtitle: subtitle,
              focus: "field:" + Self.settingID(field.name))
          ]
        case .entries(let list):
          return [Self.listSearchRow(list, in: command)]
            + entries(in: list, folder: command.folder.lastPathComponent).compactMap { values in
              guard let entry = values["id"] else { return nil }
              return Self.searchRow(
                Self.entryTitle(list, values, id: entry), section: section, subtitle: subtitle,
                focus: "row:" + Self.entryID(list, entry))
            }
        }
      }
    }
    let agentOptions = AgentOptions.fields(config.agent, catalog: store.catalog).map { field in
      Self.searchRow(
        field.label ?? field.name, section: "agent", subtitle: "Agent", focus: "field:" + field.name)
    }
    return core + agentOptions + extensionRows() + options
  }

  private static func listSearchRow(_ list: SettingList, in command: ExtensionCommand) -> Row {
    let address = listAddress(command.folder.lastPathComponent, list.name, keepingPrevious: true)
    return Row(
      id: command.id + "/" + list.name, title: list.label, subtitle: command.manifest.name,
      icon: "gearshape", actions: [.run(address, title: "Open")])
  }

  nonisolated private static let builtins = [
    "apps": ("Apps", "square.grid.2x2", "Finds the apps on this Mac by name."),
    "files": ("Files", "doc", "Finds files by name with Spotlight, from two characters on."),
    "clipboard": (
      ClipboardHistory.title, "doc.on.clipboard", "Keeps the texts and images you copy to paste them again."
    ),
  ]
  private func title(_ id: String) -> String {
    Self.builtins[id]?.0 ?? extensions.commands[id]?.manifest.name ?? extensions.problems[id]?.name
      ?? Address(id: id).extensionName ?? id
  }
  private func description(_ id: String) -> String? {
    Self.builtins[id]?.2 ?? extensions.commands[id]?.manifest.description
  }
  private func extensionRows() -> [Row] {
    let catalogRow = Row(
      id: "extension-catalog", title: "Get Extensions…", icon: "arrow.down.circle",
      actions: [.run(Self.address("extension-catalog", keepingPrevious: true), title: "Open")])
    let rows = sources.map { source in
      let id = source.id
      let command = extensions.commands[id]
      let problem = extensions.problems[id]
      let icon =
        problem != nil ? "exclamationmark.triangle" : Self.builtins[id]?.1 ?? command?.manifest.icon
      var row = Row(
        id: id, title: title(id), subtitle: description(id),
        icon: icon ?? "puzzlepiece.extension",
        actions: [
          .run(Self.extensionAddress(id, keepingPrevious: true), title: "Open"),
          .run(
            toggleSource(id, enabled: !source.enabled), title: source.enabled ? "Turn Off" : "Turn On"),
        ], keywords: [Address(id: id).extensionName ?? id])
      if problem == nil { row.iconProvider = command?.id }
      row.status =
        if problem != nil { "Needs repair" } else if extensions.locations[id]?.changed == true {
          updateAvailable(id) ? "Edited · Update available" : "Edited"
        } else if !source.enabled { "Off" } else { nil }
      return row
    }.sorted {
      let order = $0.title.localizedStandardCompare($1.title)
      return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
    }
    return [catalogRow] + rows
      + [
        Row(
          id: "extensions-folder", title: "Extensions Folder", icon: "folder",
          actions: [.open(extensions.folder.appending(path: "extensions"))])
      ]
  }

  private func toggleSource(_ source: String, enabled: Bool) -> Address {
    var address = Address(id: id, fields: ["source": source, "enabled": String(enabled)], action: "enabled")
    address.keepsSelection = true
    return address
  }

  private func catalogName(in section: String) -> String? {
    let prefix = "extension-catalog/"
    guard section.hasPrefix(prefix) else { return nil }
    return String(section.dropFirst(prefix.count))
  }

  private func catalogEntry(_ name: String) -> Catalog.Entry? {
    catalog?.entries.first { $0.id == name }
  }

  private func updateAvailable(_ id: String) -> Bool {
    guard let install = extensions.locations[id]?.install, let name = Address(id: id).extensionName
    else { return false }
    return catalogEntry(name)?.hasUpdate(for: install) == true
  }

  private var orderedCatalog: [Catalog.Entry] {
    catalog?.entries.sorted {
      let first = $0.order ?? Int.max
      let second = $1.order ?? Int.max
      if first != second { return first < second }
      return $0.manifest.name.localizedStandardCompare($1.manifest.name) == .orderedAscending
    } ?? []
  }

  private func catalogPage() -> ProviderView {
    let rows = orderedCatalog.map { entry in
      let manifest = entry.manifest
      var row = Row(
        id: entry.id, title: manifest.name, subtitle: manifest.description,
        icon: Page.symbol(manifest.icon) ?? "puzzlepiece.extension",
        actions: [.run(Self.address("extension-catalog/" + entry.id, keepingPrevious: true), title: "Open")],
        keywords: [entry.id] + (manifest.keyword.map { [$0] } ?? []))
      if extensions.locations["extension:" + entry.id] != nil { row.status = "Installed" }
      return row
    }
    return ProviderView(items: rows, title: "Get Extensions")
  }

  private func catalogDetail(_ name: String) -> ProviderView {
    guard let entry = catalogEntry(name) else {
      var page = CommandPage(title: "Get Extensions")
      page.paragraph("This extension is no longer in the catalog.")
      return page.view
    }
    let manifest = entry.manifest
    let source = "extension:" + name
    var page = CommandPage(title: "Get Extensions › " + manifest.name)
    if let description = manifest.description { page.paragraph(description) }
    if let progress = catalogProgress[name] {
      page.card(page.row(progress, id: "install", icon: "arrow.down.circle"))
    } else if extensions.locations[source] != nil {
      page.card(
        page.row(
          "Open in Extensions", id: "install", value: "Installed", icon: "gearshape",
          action: .run(Self.extensionAddress(source, keepingPrevious: true), title: "Open")))
    } else {
      var install = Address(id: id, action: "install")
      install.keepsSelection = true
      page.card(
        page.row("Install", id: "install", icon: "arrow.down.circle", action: .run(install, title: "Install"))
      )
    }
    var additions = (manifest.items ?? []).map { ($0.title, Page.symbol($0.icon)) }
    if manifest.hasCommandPage { additions.insert((manifest.name, Page.symbol(manifest.icon)), at: 0) }
    if !additions.isEmpty {
      page.heading("Adds to Wicket")
      page.card(additions.map { page.row($0.0, icon: $0.1) })
    }
    if !manifest.permissions.isEmpty {
      page.heading("Required permissions")
      page.card(manifest.permissions.map { page.row($0.title) })
    }
    return page.view
  }

  private func setupCatalogRows(in page: inout CommandPage) {
    let rows = orderedCatalog.map { entry in
      let id = "extension:" + entry.id
      let location = extensions.locations[id]
      let progress = catalogProgress[entry.id]
      let description =
        location?.source == .local ? "Local copy" : entry.manifest.description?.singleLineInput
      let field = toggle(
        Self.settingID(entry.id), entry.manifest.name,
        location != nil && config.isEnabled(id, extensions: extensions.ids),
        description: progress ?? description)
      return page.field(
        field, icon: Page.symbol(entry.manifest.icon) ?? "puzzlepiece.extension", busy: progress != nil,
        extra: location != nil
          ? [.run(Self.extensionAddress(id, keepingPrevious: true), title: "Settings…")] : [])
    }
    page.card(rows)
  }

  private func install(_ entry: Catalog.Entry, from section: String) {
    guard let catalog else { return }
    changeCatalog(entry.id, in: section, progress: "Installing…", enablesExtension: true) {
      try await catalog.install(entry.id)
    }
  }

  private func changeCatalog(
    _ name: String, in section: String, progress: String, enablesExtension: Bool = false,
    _ operation: @escaping @Sendable () async throws -> Void
  ) {
    guard catalogProgress[name] == nil else { return }
    catalogProgress[name] = progress
    Task { [weak self] in
      let result = await Task.detached(priority: .utility, operation: operation).result
      guard let self else { return }
      if case .success = result {
        store.load()
        await extensions.reload()
      }
      catalogProgress[name] = nil
      switch result {
      case .success:
        catalogChangeFinished(section, nil)
        if enablesExtension { notifyExtensionEnabled("extension:" + name) }
      case .failure(let error): catalogChangeFinished(section, error.localizedDescription)
      }
    }
  }

  static func aliasAction(_ target: HotkeyTarget, current: String?) -> RowAction {
    var address = Self.address("", keepingPrevious: true)
    address.fields = ["section": "aliases", "target": target.description]
    address.fields?["original"] = current
    return .run(address, title: current == nil ? "Set Alias…" : "Edit Alias…")
  }

  private func aliases() -> ProviderView {
    var page = CommandPage(title: "Aliases")
    page.paragraph(
      "Select a command or saved item in search, press ⌘K and choose Set Alias. Type the alias to put that result first."
    )
    let rows = config.aliases.sorted { $0.key < $1.key }.compactMap { name, address -> PageBlock? in
      guard let target = HotkeyTarget(address) else { return nil }
      let available = directory.aliasResult(target, in: config) != nil
      return page.row(
        directory.hotkeyTitle(target) ?? address, id: Self.settingID(address),
        subtitle: available ? nil : "Unavailable", value: name,
        action: Self.aliasAction(target, current: name))
    }
    if !rows.isEmpty { page.card(rows) }
    return page.view
  }

  private func aliasForm(_ target: HotkeyTarget, fields: [String: String]) -> ProviderView {
    let current = fields["original"]
    let title = directory.hotkeyTitle(target) ?? target.description
    var page = CommandPage(title: "Aliases › " + title)
    let hint =
      current == nil
      ? "Use one word. An exact alias takes priority over other results."
      : "Clear the field and save to remove this alias."
    page.card(
      page.field(
        Field(
          name: "alias", type: .text, label: "Alias", description: hint,
          placeholder: "Type an alias", value: fields["alias"] ?? current)))
    var view = page.view
    view.form = .init(action: "save-alias", title: "Save", values: nil)
    return view
  }

  private func commitAlias(_ fields: [String: String]) -> FormProblem? {
    if let problem = store.problem { return FormProblem(message: problem) }
    guard let address = fields["target"], let target = HotkeyTarget(address) else {
      return FormProblem(message: "This alias is no longer available.")
    }
    let name = (fields["alias"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let original = fields["original"]
    guard Configuration.validAlias(name) || name.isEmpty && original != nil else {
      return FormProblem(message: "Enter one word without spaces.", field: "alias")
    }
    if let other = config.aliases[name.lowercased()], other != address, let owner = HotkeyTarget(other) {
      return FormProblem(
        message: "“\(name)” is already assigned to \(directory.hotkeyTitle(owner) ?? other).", field: "alias")
    }
    writing = true
    defer { writing = false }
    var validation: FormProblem?
    store.change {
      do { try $0.setAlias(name, for: target, replacing: original) } catch let problem as FormProblem {
        validation = problem
      }
    }
    return validation ?? store.writeProblem.map { FormProblem(message: $0) }
  }

  private func general() -> ProviderView {
    var page = CommandPage(title: "General")
    let login = loginStatus()
    let loginDetail =
      loginProblem ?? (login == .requiresApproval ? "Waiting for approval in Login Items." : nil)
    let loginField = toggle(
      "launchAtLogin", "Launch at Login", login == .enabled || login == .requiresApproval,
      description: loginDetail)
    let typing = toggle(
      "resultsOnlyWhenTyping", "Only show results when typing", config.resultsOnlyWhenTyping)
    page.card(
      launcherHotkey(in: &page),
      page.field(loginField),
      login == .requiresApproval
        ? page.row("Open Login Items", id: "login-items", action: .init(.loginItems)) : nil,
      page.field(typing))
    if let automaticChecks {
      page.heading("Updates")
      page.card(
        page.field(toggle("automaticChecks", "Check for updates automatically", automaticChecks())),
        page.row(
          version.map { "Version \($0)" } ?? "Check for Updates…", id: "updates",
          value: version == nil ? nil : "Check for Updates…",
          action: .init(.checkForUpdates, title: "Check for Updates…")))
    } else if let version {
      page.card(page.row("Version", value: version))
    }
    let sourceIDs = Set(sources.map(\.id))
    let unavailable = config.hotkeys.filter {
      store.bindingFailures[$0.target] != nil
        || $0.target.target.map { !sourceIDs.contains($0) } != false
          && directory.resolveHotkey($0.target).resolution != .ok
    }
    if !unavailable.isEmpty {
      page.heading("Hotkeys")
      let rows = unavailable.map { binding in
        hotkey(
          binding.target, title: directory.hotkeyTitle(binding.target) ?? binding.target.description,
          keys: binding.keys, problem: hotkeyProblem(binding.target), page: &page)
      }
      page.card(rows)
    }
    page.card(
      page.row("Open Config Folder", id: "config-folder", icon: "folder", action: .open(configFolder)))
    return page.view
  }

  private func launcherHotkey(in page: inout CommandPage) -> PageBlock {
    hotkey(nil, title: "Open Wicket", keys: config.hotkey, problem: store.hotkeyProblem, page: &page)
  }

  private func appearance(preview: PaletteSurfaceStyle? = nil) -> ProviderView {
    var page = CommandPage(title: "Appearance")
    let sizes = Configuration.TextSize.allCases.map {
      Field.Option($0.rawValue, label: $0.rawValue.capitalized)
    }
    let fields = appearanceFields(in: &page, preview: preview)
    page.card(
      fields + [
        page.field(
          .init(
            name: "textSize", type: .choice, label: "Text size", options: sizes,
            value: config.textSize.rawValue, action: "textSize"))
      ])
    var view = page.view
    view.surfaceStyle = preview
    view.keepsTurnOnRefresh = true
    return view
  }

  private func appearanceFields(
    in page: inout CommandPage, preview: PaletteSurfaceStyle?
  ) -> [PageBlock?] {
    let modes = Configuration.Appearance.allCases.map {
      Field.Option($0.rawValue, label: $0.rawValue.capitalized)
    }
    return [
      page.field(
        .init(
          name: "appearance", type: .choice, label: "Appearance", options: modes,
          value: config.appearance.rawValue, action: "appearance")),
      page.field(opacityField(preview: preview?.opacity)),
    ]
  }

  private func opacityField(preview: Double? = nil) -> Field {
    var field = Field(
      name: "opacity", type: .number, label: "Opacity", min: Configuration.opacityRange.lowerBound,
      max: Configuration.opacityRange.upperBound,
      value: Field.wire(preview ?? config.opacity), action: "opacity")
    field.sliderStep = 0.1
    field.sliderPercent = true
    field.showsSliderValue = false
    field.keyStepCommitDelay = .milliseconds(180)
    return field
  }

  private func voice() -> ProviderView {
    var page = CommandPage(title: "Voice")
    page.card(
      page.field(
        toggle(
          "listenOnOpen", "Listen when Wicket opens", config.voice.listenOnOpen,
          description: "Click the microphone to dictate on demand. Start typing to stop listening.")))
    let status =
      switch microphoneStatus() {
      case .authorized: "Allowed"
      case .denied: "Denied"
      case .restricted: "Restricted by macOS"
      case .notDetermined: "Not requested yet"
      @unknown default: "Unknown"
      }
    page.heading("Microphone")
    page.card(
      page.row("Permission", id: "microphone-permission", value: status),
      page.row(
        "Open Microphone Settings", id: "microphone-settings", icon: "mic",
        action: .open(
          URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)))
    page.paragraph(
      "Wicket transcribes speech on your Mac using the input selected in Sound settings. When that input "
        + "is a Bluetooth headset, automatic listening uses another microphone if available. "
        + "Click the microphone to use the headset.")
    return page.view
  }

  private func agent() -> ProviderView {
    var page = CommandPage(title: "Agent")
    let settings = config.agent
    let signIn = store.signIn[settings.agent]
    // An agent whose sign-in can't be checked shows its status calmly, after the settings.
    let ready = store.agentIsInstalled && (signIn == .signedIn || signIn == .notChecked)
    let (status, hint, icon) = agentStatus()
    let copy = AgentDescriptor.find(settings.agent).map {
      RowAction.copy($0.signIn, title: "Copy Sign-in Command")
    }
    func signInCard(in page: inout CommandPage) {
      page.card(
        page.row(
          status, id: "cli-sign-in", subtitle: hint, icon: icon,
          action: store.agentIsInstalled && signIn == .signedIn ? nil : copy))
    }
    if !ready { signInCard(in: &page) }
    page.card(
      [page.field(agentField())]
        + AgentOptions.fields(settings, catalog: store.catalog).map { page.field($0) }
        + [
          clearStaleOptions(in: &page),
          page.field(toggle("streamAnswers", "Stream answers", settings.streamAnswers)),
        ])
    page.paragraph("Changes apply on the next turn. Switching agent starts a new conversation.")
    if store.agentIsInstalled, signIn != .signedOut,
      case .acp = AgentDescriptor.find(settings.agent)?.kind,
      let catalog = store.catalog,
      !catalog.configOptions.contains(where: { $0.category == "mode" && !$0.choices.isEmpty })
    {
      page.paragraph("\(settings.agent.title) doesn’t offer a permission mode in Wicket.")
    }
    if let status = store.discoveryStatus[settings.agent] { page.paragraph(status) }
    page.card(page.field(answerRetention(settings.answerRetention)))
    if ready { signInCard(in: &page) }
    if let runs {
      page.heading(AgentHistory.title)
      page.paragraph(
        "Keeps your last \(AgentHistory.maxEntries) runs for \(AgentHistory.maxDays) days on this Mac, "
          + "outside the agent’s working folder. Type history to reopen a run and follow up.")
      let content = ConfirmationContent(
        title: "Clear agent history?",
        body: "Deletes every saved run and Wicket’s agent logs. This can’t be undone.",
        allow: "Clear History", decline: "Cancel", destructive: true)
      let canClear = runs.canClear
      page.card(
        page.row("Saved runs", id: "saved-runs", value: String(runs.runs.count)),
        page.row(
          "Clear History…", id: canClear ? "clear-history" : nil, icon: "trash",
          action: canClear
            ? .init(
              .confirm(content, then: .init(.clearAgentHistory)),
              title: "Clear History…", tone: .destructive) : nil))
    }
    return page.view
  }

  /// Clears saved ACP overrides the agent's current catalog no longer offers.
  private func clearStaleOptions(in page: inout CommandPage) -> PageBlock? {
    let stale = AgentOptions.staleKeys(config.agent, catalog: store.catalog)
    guard !stale.isEmpty else { return nil }
    var reset = Address(id: id, action: "clear-stale-options")
    reset.keepsSelection = true
    let names = stale.map(\.singleLineInput).joined(separator: ", ")
    return page.row(
      "Clear Unavailable Options", id: "clear-stale-options",
      subtitle: "Clears \(names) so \(config.agent.agent.title) uses its defaults.",
      icon: "arrow.counterclockwise", action: .run(reset, title: "Clear"))
  }

  /// Every agent Wicket knows, and an unknown one the file names, so Settings never drops it.
  private func agentField(label: String = "Agent", description: String? = nil) -> Field {
    let current = config.agent.agent
    var options = AgentDescriptor.all.map { Field.Option($0.id.rawValue, label: $0.title) }
    if AgentDescriptor.find(current) == nil {
      options.append(.init(current.rawValue, label: current.rawValue.singleLineInput, enabled: false))
    }
    return .init(
      name: "agent", type: .choice, label: label, description: description, options: options,
      value: current.rawValue, action: "agent")
  }

  /// Concise single-line status for the Setup card, paired with an SF Symbol and semantic tone.
  private func setupAgentStatus() -> (text: String, icon: String?, tone: String?) {
    let agent = config.agent.agent
    guard let descriptor = AgentDescriptor.find(agent) else {
      return (
        "Unknown agent “\(agent.rawValue.singleLineInput)” — choose another.",
        "exclamationmark.triangle.fill", "warning"
      )
    }
    guard store.agentIsInstalled else {
      let hint =
        descriptor.product == descriptor.executable
        ? "Not installed — install \(descriptor.signIn) and \(descriptor.executable)."
        : "Not installed — install \(descriptor.product) (\(descriptor.executable))."
      return (hint, "exclamationmark.triangle.fill", "warning")
    }
    return switch store.signIn[agent] {
    case .signedIn:
      ("\(descriptor.product) is installed and signed in.", "checkmark.circle.fill", "positive")
    case .signedOut:
      ("Not signed in — run \(descriptor.signIn) in Terminal.", "exclamationmark.triangle.fill", "warning")
    case .notChecked:
      ("\(descriptor.product) is installed.", "checkmark.circle.fill", "positive")
    case .unknown:
      (
        "Couldn’t check sign-in — run \(descriptor.signIn) if needed.",
        "exclamationmark.triangle.fill", "warning"
      )
    case nil:
      ("Checking \(descriptor.product) sign-in…", nil, nil)
    }
  }

  private func agentStatus() -> (String, String?, String) {
    let agent = config.agent.agent
    guard let descriptor = AgentDescriptor.find(agent) else {
      return (
        "Wicket doesn’t know the agent “\(agent.rawValue.singleLineInput)”", "Choose another agent.",
        "exclamationmark.triangle"
      )
    }
    guard store.agentIsInstalled else {
      return (descriptor.notInstalled, descriptor.installHint, "exclamationmark.triangle")
    }
    return switch store.signIn[agent] {
    case .signedIn: ("\(descriptor.usesCLI), which is installed and signed in", nil, "checkmark.circle")
    case .signedOut: (descriptor.notSignedIn, descriptor.signInHint, "exclamationmark.triangle")
    case .notChecked:
      (
        "\(descriptor.usesCLI), which is installed",
        "If it asks you to sign in, run \(descriptor.signIn) in Terminal.", "info.circle"
      )
    case .unknown:
      (descriptor.usesCLI, "Couldn’t check sign-in. \(descriptor.signInHint)", "exclamationmark.triangle")
    case nil: (descriptor.usesCLI, "Checking sign-in…", "checkmark.circle")
    }
  }

  private func answerRetention(_ retention: AgentConfiguration.AnswerRetention) -> Field {
    let steps = AgentConfiguration.AnswerRetention.allCases
    var field = Field(
      name: "answerRetention", type: .number, label: "Return to search after",
      description: "How long Wicket keeps an idle conversation after you close the launcher.",
      min: 0, max: Double(steps.count - 1), step: 1, value: String(steps.firstIndex(of: retention)!),
      action: "answerRetention")
    field.sliderLabels = Dictionary(uniqueKeysWithValues: steps.enumerated().map { (String($0), $1.label) })
    return field
  }

  private func brokenConfig(_ problem: String) -> ProviderView {
    var page = CommandPage(title: "Settings")
    page.card(
      page.row("Config needs attention", subtitle: problem, icon: "exclamationmark.triangle"),
      page.row("Open Config Folder", id: "config-folder", icon: "folder", action: .open(configFolder)),
      store.agentConnected
        ? page.row("Ask agent", icon: "sparkles", action: .init(.ask, title: "Ask agent")) : nil
    )
    return page.view
  }

  private func problemSummary(_ problem: ExtensionHost.Problem) -> String {
    let lines = problem.detail.split(separator: "\n")
    return lines.first(where: { !$0.hasPrefix("/") }).map(String.init) ?? problem.detail
  }

  private func extensionPage(_ id: String) -> ProviderView {
    var page = CommandPage(title: id.isEmpty ? "Extensions" : "Extensions › " + title(id))
    guard sources.contains(where: { $0.id == id }) else {
      page.card(page.row("Extension unavailable", subtitle: "This extension is no longer installed."))
      return page.view
    }
    let command = extensions.commands[id]
    if let about = description(id) {
      page.paragraph(about)
    }
    page.card(page.field(toggle("enabled", "On", config.isEnabled(id, extensions: extensions.ids))))
    if let problem = extensions.problems[id] {
      page.card(
        page.row(
          "Needs repair", id: "repair", subtitle: problemSummary(problem), icon: "exclamationmark.triangle",
          action: .init(.detail("## Needs repair\n\n" + AnswerMarkdown.literal(problem.detail)))))
    }
    if let command {
      var controls: [PageBlock?] = []
      let folder = command.folder.lastPathComponent
      for case .field(var field) in command.manifest.settings {
        field.label = field.label ?? field.title
        let saved = field.savedSettingText(config.extensions[folder]?[field.name])
        if field.type == .choice {
          field.options = availableChoices(field)
          if field.options?.isEmpty == true { continue }
          if let fallback = field.default, field.canonical(fallback) == nil { field.default = nil }
          field.optional = field.default == nil
        }
        field.value = saved.flatMap(field.canonical)
        let action = Self.settingID(field.name)
        field.name = action
        field.action = action
        controls.append(page.field(field))
      }
      if !controls.isEmpty { page.card(controls) }
      for case .entries(let list) in command.manifest.settings {
        listSection(command.folder.lastPathComponent, list, page: &page)
      }
    }
    var keys: [(String, HotkeyTarget)] = []
    if let command {
      if let target = command.commandHotkeyTarget { keys.append((command.manifest.name, target)) }
      keys += (command.manifest.items ?? []).compactMap { item in
        directory.itemHotkeyTarget(item, in: id).map { (item.title, $0) }
      }
    } else if id == "clipboard" {
      keys.append((ClipboardHistory.title, HotkeyTarget(target: id)))
    }
    if id == "clipboard", let clipboard { clipboardRows(clipboard, page: &page) }
    let known = Set(keys.map(\.1))
    keys += config.hotkeys.compactMap { binding in
      guard binding.target.target == id, !known.contains(binding.target),
        hotkeyProblem(binding.target) != nil
      else { return nil }
      if let name = binding.target.entryList, let entry = binding.target.item,
        let command, let list = command.manifest.settings.first(where: { $0.name == name })?.list,
        entries(in: list, folder: command.folder.lastPathComponent).contains(where: { $0["id"] == entry })
      {
        return nil
      }
      return (directory.hotkeyTitle(binding.target) ?? binding.target.description, binding.target)
    }
    if !keys.isEmpty {
      page.heading("Hotkeys")
      let rows = keys.map { title, target in
        hotkey(
          target, title: title, keys: config.hotkeys.first { $0.target == target }?.keys,
          problem: hotkeyProblem(target), page: &page)
      }
      page.card(rows)
    }
    if let folder = extensions.locations[id]?.folder {
      let restore: PageBlock? =
        if let name = restoreCandidate(id) {
          catalogProgress[name] != nil
            ? page.row("Restoring Original…", icon: "arrow.counterclockwise")
            : page.row(
              "Restore Original…", id: "restore-original",
              value: updateAvailable(id) ? "Update available" : nil, icon: "arrow.counterclockwise",
              action: destructive(
                "Restore Original…", question: "Restore the original “\(title(id))”?",
                message:
                  "Replaces edited catalog files with the current catalog version. Your personal files and settings stay.",
                allow: "Restore Original", then: .init(.restoreExtension(id))))
        } else { nil }
      let location = extensions.locations[id]
      let trash = location?.source != .installed || location?.changed == true
      let removal =
        trash
        ? destructive(
          "Move to Trash…", question: "Move “\(title(id))” to the Trash?",
          message:
            "Your settings, aliases and hotkeys stay in config.json. You can restore the extension from the Trash.",
          allow: "Move to Trash", then: .init(.removeExtension(id, trash: true)))
        : destructive(
          "Remove", question: "Remove “\(title(id))”?",
          message:
            "This removes the catalog’s files. Your settings, aliases and hotkeys stay in config.json.",
          allow: "Remove", then: .init(.removeExtension(id, trash: false)))
      page.card([
        restore,
        page.row(
          trash ? "Move to Trash…" : "Remove", id: trash ? "trash" : "remove", icon: "trash",
          action: removal),
        page.row("Show in Finder", id: "finder", icon: "folder", action: .reveal(folder)),
      ])
    }
    return page.view
  }

  private func list(in section: String) -> (String, SettingList)? {
    let parts = section.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[0] == "extensions",
      let list = extensions.commands["extension:" + parts[1]]?.manifest.settings
        .first(where: { $0.name == parts[2] })?.list
    else { return nil }
    return (String(parts[1]), list)
  }

  private func entries(in list: SettingList, folder: String) -> [[String: String]] {
    config.extensions[folder].map { list.read($0[list.name], keepingRuleFailures: true).entries } ?? []
  }

  private static func entryID(_ list: SettingList, _ entry: String) -> String {
    settingID(list.name) + "/" + entry
  }

  private static func entryTitle(_ list: SettingList, _ values: [String: String], id: String) -> String {
    // A page drops a row without a title, which would leave the entry unreachable to edit or delete.
    let title = list.title(values)
    return title.allSatisfy(\.isWhitespace) ? id : title
  }

  private func listSection(_ folder: String, _ list: SettingList, page: inout CommandPage) {
    page.heading(list.label)
    let owner = "extension:" + folder
    var rows = entries(in: list, folder: folder).compactMap { values -> PageBlock? in
      guard let entry = values["id"] else { return nil }
      let name = Self.entryTitle(list, values, id: entry)
      let target = list.row(values).flatMap { directory.itemHotkeyTarget($0, in: owner) }
      let binding = config.hotkeys.first { binding in
        binding.target.target == owner && binding.target.item == entry
          && binding.target.entryList == list.name
      }
      let hotkeyTarget = target ?? binding?.target
      let problem = hotkeyTarget.flatMap { target in
        store.rejection.flatMap { $0.target == target ? $0.problem : nil }
          ?? hotkeyProblem(target, includingDisabled: binding != nil)
      }
      let value =
        if let target, let recording, recording.target == target {
          recording.rejected
            ? "Use ⌘, ⌃, ⌥ or an F-key"
            : binding == nil ? "Press a shortcut" : "Press a shortcut · ⌫ removes"
        } else { binding?.keys.symbols ?? target.map { _ in "No hotkey" } }
      var extra = target.map { [RowAction(.hotkey($0, record: true))] } ?? []
      if let binding { extra.append(.init(.hotkey(binding.target, record: false))) }
      var remove = Address(id: id, fields: ["entry": entry, "list": list.name], action: "delete-entry")
      remove.keepsSelection = true
      extra.append(
        destructive(
          "Delete", question: "Delete “\(name)”?",
          message: "This deletes the saved entry, its alias and its hotkey. This can’t be undone.",
          then: .run(remove)))
      return page.row(
        name, id: Self.entryID(list, entry),
        subtitle: list.ruleProblem(values)?.message ?? problem ?? list.urlProblem(values)?.message,
        value: value,
        action: .run(Self.entryAddress(folder, list, values: values, entry: entry), title: "Edit"),
        extra: extra)
    }
    if list.addable {
      rows.append(
        page.row(
          "Add " + list.entryName, id: Self.settingID(list.name),
          subtitle: list.description.components(separatedBy: " — ").dropFirst().first, icon: "plus",
          action: .run(Self.entryAddress(folder, list, values: [:]), title: "Add")))
    } else if rows.isEmpty {
      rows.append(page.row("No entries", id: Self.settingID(list.name)))
    }
    page.card(rows)
  }

  private func entryForm(_ folder: String, _ list: SettingList, fields: [String: String]) -> ProviderView {
    let verb = fields["entry"] == nil ? "Add " : "Edit "
    var page = CommandPage(
      title: "Extensions › " + title("extension:" + folder) + " › " + verb + list.entryName)
    page.card(
      list.editableFields.map { original in
        var field = original
        field.label = field.label ?? field.title
        if field.description == field.label { field.description = nil }
        if field.placeholder == field.label { field.placeholder = nil }
        field.name = Self.settingID(field.name)
        let value = fields[field.name] ?? fields["original-" + field.name]
        field.default = nil
        field.validation = nil
        field.usesNumberText = true
        if field.type == .bool, field.optional == true {
          field = Field(
            name: field.name, type: .choice, label: field.label, description: field.description,
            options: [.init("true", label: "On"), .init("false", label: "Off")])
          field.optional = true
        } else if field.type == .choice, value.flatMap(field.canonical) == nil, field.optional != true {
          field.optional = true
          field.unsetLabel = "Choose…"
        }
        field.value = value.flatMap(field.canonical)
        return page.field(field)
      })
    var view = page.view
    // Return saves natively (`saveForm`), so the action name never reaches a program.
    view.form = .init(action: "save-entry", title: "Save", values: nil)
    return view
  }

  func saveForm(_ screen: CommandScreen) -> FormProblem? {
    let fields = screen.request().fields
    if fields["section"] == "aliases" { return commitAlias(fields) }
    return screen.invalidTextField.map {
      FormProblem(message: "Enter a valid value for \($0.label).", field: $0.name)
    } ?? commitEntry(fields)
  }

  private func commitEntry(_ fields: [String: String]) -> FormProblem? {
    if let problem = store.problem { return FormProblem(message: problem) }
    guard fields["form"] == "true", let (folder, list) = list(in: fields["section"] ?? "") else {
      return FormProblem(message: "This list is no longer available.")
    }
    let entry = fields["entry"]
    let original = Dictionary(
      uniqueKeysWithValues: list.fields.compactMap { field in
        fields["original-" + Self.settingID(field.name)].map { (field.name, $0) }
      })
    var values = original
    for field in list.editableFields {
      let value = fields[Self.settingID(field.name)] ?? ""
      if value != (original[field.name].map { field.canonical($0) ?? $0 } ?? "") {
        values[field.name] = value.isEmpty ? nil : value
      }
    }
    if let field = list.fields.first(where: { field in
      guard let value = values[field.name], !value.isEmpty else { return field.optional != true }
      return field.canonical(value) == nil || field.optional != true && value.allSatisfy(\.isWhitespace)
    }) {
      return FormProblem(
        message: "Enter a valid value for \(field.label ?? field.title).", field: Self.settingID(field.name))
    }
    writing = true
    defer { writing = false }
    var validation: FormProblem?
    store.change {
      do {
        try $0.changeEntry(
          in: list, folder: folder, id: entry ?? UUID().uuidString.lowercased(), values: values,
          original: entry == nil ? nil : original, inserting: entry == nil)
      } catch var problem as FormProblem {
        problem.field = problem.field.map(Self.settingID)
        validation = problem
      }
    }
    if let validation { return validation }
    return store.writeProblem.map { FormProblem(message: $0) }
  }

  private func clipboardRows(_ clipboard: ClipboardHistory, page: inout CommandPage) {
    func size(_ bytes: Int) -> String {
      ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
    page.paragraph(
      """
      Stores up to \(ClipboardHistory.maxEntries) texts and images on this Mac for \(ClipboardHistory.maxDays) days, \
      outside the agent’s working folder. Skips concealed items and images over \(size(ClipboardHistory.imageLimits.each)). \
      Above \(size(ClipboardHistory.imageLimits.total)) of images, the oldest go. Type clip to search history.
      """)
    if config.isEnabled("clipboard", extensions: []), !clipboard.readable {
      page.card(
        page.row(
          "Clipboard access", subtitle: "Allow Wicket under Paste from Other Apps in Privacy & Security.",
          icon: "exclamationmark.triangle"))
    }
    page.card(
      page.row("Saved clips", value: String(clipboard.clips.count)),
      page.row("Image storage", value: clipboard.imageBytes == 0 ? "0 KB" : size(clipboard.imageBytes)),
      page.row(
        "Clear Clipboard History", id: "clear-clipboard", icon: "trash",
        action: clipboard.canClear
          ? destructive(
            "Clear Clipboard History", question: "Clear clipboard history?",
            message: "Deletes every saved text and image. This can't be undone.", allow: "Clear History",
            then: .run(Address(id: id, action: "clear-clipboard")))
          : nil))
  }

  private func destructive(
    _ title: String, question: String, message: String, allow: String? = nil, then action: RowAction
  ) -> RowAction {
    let content = ConfirmationContent(
      title: question, body: message, allow: allow ?? title, decline: "Cancel", destructive: true)
    return .init(.confirm(content, then: action), title: title, tone: .destructive)
  }

  private func availableChoices(_ field: Field) -> [Field.Option]? {
    field.availableOptions { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
  }

  private func toggle(_ name: String, _ label: String, _ value: Bool, description: String? = nil) -> Field {
    Field(
      name: name, type: .bool, label: label, description: description, value: String(value),
      action: name)
  }

  private func hotkeyProblem(_ target: HotkeyTarget, includingDisabled: Bool = false) -> String? {
    let resolution = directory.resolveHotkey(target).resolution
    if let registration = store.bindingFailures[target], let problem = registration.problem {
      if let inEffect = registration.inEffect, let old = try? Shortcut(inEffect) {
        return "\(problem) \(old.symbols) still works."
      }
      return problem
    }
    if resolution != .ok && (resolution != .disabled || includingDisabled) {
      return "Hotkey unavailable: \(resolution.rawValue)."
    }
    return nil
  }

  private func hotkey(
    _ target: HotkeyTarget?, title: String, keys: Shortcut?, problem: String?, page: inout CommandPage
  ) -> PageBlock {
    let canRemove = target != nil && keys != nil
    let rejection = store.rejection.flatMap { $0.target == target ? $0.problem : nil }
    var value = keys?.symbols ?? "Record Hotkey"
    if let recording, recording.target == target {
      value =
        recording.rejected
        ? "Use ⌘, ⌃, ⌥ or an F-key" : canRemove ? "Press a shortcut · ⌫ removes" : "Press a shortcut"
    }
    return page.row(
      title, id: target.map { Self.settingID($0.description) } ?? "launcher-hotkey",
      subtitle: rejection ?? problem, value: value,
      action: .init(.hotkey(target, record: true), title: "Record"),
      extra: canRemove ? [.init(.hotkey(target, record: false))] : [])
  }
}

private struct CommandPage {
  let title: String
  private let owner: Page.Owner
  private var page = Page()
  private var nextID = 0

  init(title: String, owner: String = "settings") {
    self.title = title
    self.owner = .command(owner)
  }

  var view: ProviderView {
    var view = ProviderView(title: title)
    view.nativePage = page
    return view
  }

  mutating func paragraph(_ text: String) { page.blocks.append(.paragraph(PageInline(text))) }
  mutating func heading(_ text: String) { page.blocks.append(.heading(3, PageInline(text))) }

  mutating func card(_ rows: PageBlock?...) { card(rows) }
  mutating func card(_ rows: [PageBlock?]) {
    var blocks: [PageBlock] = []
    for row in rows.compactMap({ $0 }) { PageBlock.append(row, to: &blocks) }
    page.blocks.append(.card(icon: nil, blocks))
  }

  mutating func field(
    _ field: Field, icon: String? = nil, busy: Bool = false, extra: [RowAction] = []
  ) -> PageBlock? {
    guard var control = Page.Control(field), page.fields[control.name] == nil else { return nil }
    control.icon = icon
    control.busy = busy
    return page.addField(control, owner: owner, extra: extra)
  }

  mutating func row(
    _ title: String, id: String? = nil, subtitle: String? = nil, value: String? = nil, icon: String? = nil,
    action: RowAction? = nil, extra: [RowAction] = []
  ) -> PageBlock {
    let target: Row?
    if id != nil || action != nil {
      let key = id.map { "#row:" + $0 } ?? "#\(nextID)"
      if id == nil { nextID += 1 }
      let row = Row(
        id: key, title: title, subtitle: subtitle, icon: icon, actions: action.map { [$0] + extra } ?? [],
        tone: action?.tone)
      page.addTarget(row, owner: owner)
      target = row
    } else {
      target = nil
    }
    return .rows([
      PageItem(
        target: target?.id, title: title.singleLineInput, subtitle: subtitle?.singleLineInput,
        disclosure: target.map(Page.discloses) == true, value: value?.singleLineInput,
        tone: action?.tone?.rawValue, icon: icon, file: target.flatMap(Page.file))
    ])
  }
}
