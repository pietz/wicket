import AppKit
import CryptoKit
import ServiceManagement

/// The in-panel preferences. Values are read from the same store and extension catalog as the window.
@MainActor final class SettingsCommand: HostCommand {
  nonisolated static let title = "Settings"
  nonisolated static let row = Ranking.host("settings", title, icon: "gearshape", keywords: ["preferences"])
  nonisolated static let descriptor = CommandDescriptor(
    name: title, fields: [.init(name: "query", type: .text, placeholder: "Search Settings…")],
    submits: false, asksAbout: true)

  let id = "settings"
  let store: ConfigurationStore
  let extensions: ExtensionHost
  var automaticChecks: (() -> Bool)?
  var setAutomaticChecks: (Bool) -> Void = { _ in }
  var version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
  var loginStatus: () -> SMAppService.Status = { SMAppService.mainApp.status }
  private var loginProblem: String?
  private var writing = false
  struct Recording {
    let target: HotkeyTarget?
    let rejected: Bool
  }
  var recording: Recording?

  init(store: ConfigurationStore, extensions: ExtensionHost) {
    self.store = store
    self.extensions = extensions
  }

  nonisolated static func isAvailable(in configuration: Configuration, extensions: [String]) -> Bool { true }

  static func address(_ section: String, back: String? = nil) -> Address {
    Address(id: "settings", input: "", fields: location(section, back: back), link: true)
  }

  private static func location(_ section: String, back: String? = nil) -> [String: String] {
    var fields = ["section": section]
    fields["parent"] = back.map { $0.isEmpty ? "root" : $0 }
    return fields
  }

  private static func extensionSection(_ id: String) -> String {
    let name = Address(id: id).extensionName ?? id
    let needsPrefix = builtins[name] != nil || name.hasPrefix("extension:")
    return "extensions/" + (needsPrefix ? id : name)
  }
  private static func source(in section: String) -> String? {
    guard section.hasPrefix("extensions/") else { return nil }
    let name = String(section.dropFirst("extensions/".count))
    return builtins[name] != nil || name.hasPrefix("extension:") ? name : "extension:" + name
  }

  static func extensionAddress(_ id: String, back: String? = nil) -> Address {
    address(extensionSection(id), back: back)
  }

  private var directory: CommandDirectory { .init(extensions: extensions, hosts: [], store: store) }
  private var config: Configuration { store.configuration }
  private var configFolder: URL { store.url.deletingLastPathComponent() }
  private var sources: [Configuration.ProviderEntry] { config.sources(extensions: extensions.ids) }

  func route(_ address: Address, from origin: String?) -> CommandRoute {
    guard address.fields == nil && address.action == nil || !address.link && origin != id else {
      return .open(address)
    }
    if let input = address.input, let destination = SettingsListDestination(path: input),
      !input.hasPrefix("extensions/")
        || extensions.commands["extension:" + destination.folder]?.manifest.settings
          .contains(where: { $0.list?.name == destination.setting }) == true
    {
      return .effect(.settingsList(destination))
    }
    return .open(Self.address(address.input ?? ""))
  }

  func back(from view: ProviderView) -> Address? {
    view.back.map { Address(input: "", fields: $0, link: true) }
  }

  func refreshesAfterDataChange() -> Bool { !writing }

  func rootActions(for result: Result) -> [RowAction] {
    extensions.ids.contains(result.provider)
      ? [.run(Self.extensionAddress(result.provider), title: "Settings…")] : []
  }

  func preview(_ change: Page.Control.Change, in request: ProviderRequest) -> ProviderView {
    guard request.fields["section"] == "appearance", store.problem == nil,
      let value = Field.number(change.value)
    else { return view(for: request) }
    return appearance(
      back: Self.back(to: request.fields["parent"]),
      preview: .init(
        transparency: change.name == "transparency" ? value : config.transparency,
        blurRadius: change.name == "blurRadius" ? value : config.blurRadius))
  }

  private static func back(to parent: String?) -> [String: String]? {
    parent.map { location($0, back: $0 == "extensions" ? "" : nil) }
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
    let parent = request.fields["parent"]
    if let problem = store.problem { return brokenConfig(problem) }
    if request.submitted, let action = request.action {
      writing = true
      defer { writing = false }
      apply(action, section: section, fields: request.fields)
    }

    let query = request.input
    if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      let candidates = section == "extensions" ? extensionRows() : rootRows() + searchRows()
      let matches = SearchIndex(candidates).matches(query)
      let items =
        matches.isEmpty
        ? [Row(id: "ask", title: "Ask agent", subtitle: query, icon: "sparkles", actions: [.send(query)])]
        : matches
      return ProviderView(
        items: items, back: Self.location(section, back: parent),
        title: section == "extensions" ? "Extensions" : Self.title)
    }

    let back = Self.back(to: parent)
    switch section {
    case "", "root": return ProviderView(items: rootRows(), title: Self.title)
    case "general": return general(back: back)
    case "appearance": return appearance(back: back)
    case "extensions": return ProviderView(items: extensionRows(), back: back, title: "Extensions")
    case "voice": return legacy("Voice", section: 1, back: back)
    case "agent": return legacy("Agent", section: 2, back: back)
    default:
      return extensionPage(Self.source(in: section) ?? "", back: back)
    }
  }

  private func apply(_ action: String, section: String, fields: [String: String]) {
    if action == "enabled", let id = fields["source"] ?? Self.source(in: section),
      sources.contains(where: { $0.id == id }),
      let value = fields["enabled"], let enabled = Bool(value)
    {
      store.change { try $0.setProvider(id, enabled: enabled) }
      return
    }
    if section == "general" {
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
      case "transparency", "blurRadius":
        if let number = Field.number(value), glassField(action).map({ $0.canonical(value) != nil }) == true {
          store.change { try $0.set(action, to: number) }
        }
      default: break
      }
    } else if let id = Self.source(in: section), let command = extensions.commands[id],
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
        "gearshape", .run(Self.address("general", back: ""), title: "Open")
      ),
      (
        "appearance", "Appearance",
        "\(config.appearance.rawValue.capitalized) · \(config.textSize.rawValue.capitalized) text",
        "circle.lefthalf.filled", .run(Self.address("appearance", back: ""), title: "Open")
      ),
      (
        "voice", "Voice", config.voice.listenOnOpen ? "Listens when Wicket opens" : "Listens on demand",
        "waveform", .init(.legacySettings(section: 1))
      ),
      (
        "agent", "Agent", config.agent.agent.title + agentStatus, "sparkles",
        .init(.legacySettings(section: 2))
      ),
      (
        "extensions", "Extensions", "\(enabled) on · \(sources.count - enabled) off", "puzzlepiece.extension",
        .run(Self.address("extensions", back: ""), title: "Open")
      ),
    ]
    let problems =
      [store.hotkeyProblem, store.bindingProblem].compactMap { $0 }.first.map {
        [
          row(
            "hotkey-problem", "Hotkey needs attention", $0, icon: "exclamationmark.triangle",
            action: .run(Self.address("general", back: ""), title: "Open"))
        ]
      } ?? []
    return problems + rows.map { row($0.0, $0.1, $0.2, icon: $0.3, action: $0.4) }
  }

  private func searchRows() -> [Row] {
    func settings(_ section: String, _ titles: [String]) -> [Row] {
      titles.map { title in
        row(
          section + "/" + title, title, section.capitalized, icon: "gearshape",
          action: .run(Self.address(section, back: ""), title: "Open"))
      }
    }
    let general = ["Open Wicket", "Launch at Login", "Only show results when typing", "Open Config Folder"]
    let updates = automaticChecks == nil ? [] : ["Check for updates automatically", "Check for Updates"]
    let lists = extensions.commands.values.sorted { $0.manifest.name < $1.manifest.name }.flatMap { command in
      command.manifest.settings.map { setting in
        let action: RowAction
        let title: String
        switch setting {
        case .field(let field):
          action = .run(Self.extensionAddress(command.id, back: "extensions"), title: "Open")
          title = field.label ?? field.title
        case .entries(let list):
          action = .init(
            .editList(folder: command.folder.lastPathComponent, setting: list.name), title: "Open")
          title = list.description.components(separatedBy: " — ")[0]
        }
        return row(
          "\(command.id)/\(setting.name)", title, command.manifest.name, icon: "gearshape", action: action)
      }
    }
    return settings("general", general + updates)
      + settings("appearance", ["Transparency", "Blur", "Text size"])
      + extensionRows() + lists
  }

  private static let builtins = [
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
    sources.map { source in
      let id = source.id
      let command = extensions.commands[id]
      let problem = extensions.problems[id]
      let status = [
        !source.enabled ? "Off" : nil,
        problem != nil
          ? "Needs repair" : extensions.locations[id]?.shadowsBuiltIn == true ? "Local copy" : nil,
        problem.map(problemSummary) ?? description(id),
      ].compactMap { $0 }.joined(separator: " · ")
      let icon = problem != nil ? "exclamationmark.triangle" : Self.builtins[id]?.1 ?? command?.manifest.icon
      var row = Row(
        id: id, title: title(id), subtitle: status, icon: icon ?? "puzzlepiece.extension",
        actions: [
          .run(Self.extensionAddress(id, back: "extensions"), title: "Open"),
          .run(
            toggleSource(id, enabled: !source.enabled), title: source.enabled ? "Turn Off" : "Turn On"),
        ], keywords: [Address(id: id).extensionName ?? id])
      if problem == nil { row.iconProvider = command?.id }
      return row
    }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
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

  private func general(back: [String: String]?) -> ProviderView {
    var page = SettingsPage(title: "General", back: back)
    let login = loginStatus()
    let loginDetail =
      loginProblem ?? (login == .requiresApproval ? "Waiting for approval in Login Items." : nil)
    let loginField = toggle(
      "launchAtLogin", "Launch at Login", login == .enabled || login == .requiresApproval,
      description: loginDetail)
    let typing = toggle(
      "resultsOnlyWhenTyping", "Only show results when typing", config.resultsOnlyWhenTyping)
    page.card(
      hotkey(nil, title: "Open Wicket", keys: config.hotkey, problem: store.hotkeyProblem, page: &page),
      page.field(loginField),
      login == .requiresApproval ? page.row("Open Login Items", action: .init(.loginItems)) : "",
      page.field(typing))
    if let automaticChecks {
      page.heading("Updates")
      page.card(
        page.field(toggle("automaticChecks", "Check for updates automatically", automaticChecks())),
        page.row(
          version.map { "Version \($0)" } ?? "Check for Updates…",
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
    page.card(page.row("Open Config Folder", icon: "folder", action: .open(configFolder)))
    return page.view
  }

  private func appearance(back: [String: String]?, preview: PaletteSurfaceStyle? = nil) -> ProviderView {
    var page = SettingsPage(title: "Appearance", back: back)
    let modes = Configuration.Appearance.allCases.map {
      Field.Option($0.rawValue, label: $0.rawValue.capitalized)
    }
    let sizes = Configuration.TextSize.allCases.map {
      Field.Option($0.rawValue, label: $0.rawValue.capitalized)
    }
    page.card(
      page.field(
        .init(
          name: "appearance", type: .choice, label: "Appearance", options: modes,
          value: config.appearance.rawValue, action: .named("appearance"))),
      glassField("transparency", preview: preview?.transparency).map { page.field($0) } ?? "",
      glassField("blurRadius", preview: preview?.blurRadius).map { page.field($0) } ?? "",
      page.field(
        .init(
          name: "textSize", type: .choice, label: "Text size", options: sizes,
          value: config.textSize.rawValue, action: .named("textSize"))))
    page.heading("Preview")
    page.blocks.append(
      """
      <card>

      ### A little of what you’ll see

      Adjust the controls above to see how text and highlights look over your desktop.

      <badge label="Sample"/>

      <row title="Selected result" subtitle="A secondary line of text" icon="sparkles" highlighted="true"/>

      </card>
      """)
    var view = page.view
    view.surfaceStyle = preview
    view.keepsTurnOnRefresh = true
    return view
  }

  private func glassField(_ key: String, preview: Double? = nil) -> Field? {
    var field: Field
    switch key {
    case "transparency":
      field = Field(
        name: key, type: .number, label: "Transparency", min: 0, max: 1,
        value: Field.wire(preview ?? config.transparency), action: .named(key))
      field.sliderStep = 0.1
      field.sliderPercent = true
    case "blurRadius":
      field = Field(
        name: key, type: .number, label: "Blur", min: Configuration.blurRadiusRange.lowerBound,
        max: Configuration.blurRadiusRange.upperBound,
        value: Field.wire(preview ?? config.blurRadius), action: .named(key))
      field.sliderStep = 0.5
    default: return nil
    }
    field.keyStepCommitDelay = .milliseconds(180)
    return field
  }

  private func legacy(_ title: String, section: Int, back: [String: String]?) -> ProviderView {
    var page = SettingsPage(title: title, back: back)
    page.card(page.row("Open \(title) Settings", action: .init(.legacySettings(section: section))))
    return page.view
  }

  private func brokenConfig(_ problem: String) -> ProviderView {
    var page = SettingsPage(title: "Settings", back: nil)
    page.card(
      page.row("Config needs attention", subtitle: problem, icon: "exclamationmark.triangle"),
      page.row("Open Config Folder", icon: "folder", action: .open(configFolder)),
      page.row("Ask agent", icon: "sparkles", action: .init(.ask, title: "Ask agent")))
    return page.view
  }

  private func problemSummary(_ problem: ExtensionHost.Problem) -> String {
    let lines = problem.message.split(separator: "\n")
    return lines.first(where: { !$0.hasPrefix("/") }).map(String.init) ?? problem.message
  }

  private func extensionPage(_ id: String, back: [String: String]?) -> ProviderView {
    var page = SettingsPage(title: title(id).isEmpty ? "Extensions" : title(id), back: back)
    guard sources.contains(where: { $0.id == id }) else {
      page.card(page.row("Extension unavailable", subtitle: "This extension is no longer installed."))
      return page.view
    }
    let command = extensions.commands[id]
    let location = extensions.locations[id]
    if let about = description(id) {
      page.blocks.append(AnswerMarkdown.literal(about))
    }
    if let problem = extensions.problems[id] {
      page.card(
        page.row(
          "Needs repair", subtitle: problemSummary(problem), icon: "exclamationmark.triangle",
          action: .init(.detail("## Needs repair\n\n" + AnswerMarkdown.literal(problem.message)))))
    } else if location?.shadowsBuiltIn == true {
      page.card(
        page.row("Local copy", subtitle: "This copy replaces the built-in version.", icon: "square.on.square")
      )
    }
    let enabled = toggle("enabled", "Enabled", config.isEnabled(id, extensions: extensions.ids))
    var controls = [page.field(enabled)]
    for setting in command?.manifest.settings ?? [] {
      switch setting {
      case .field(var field):
        field.label = field.label ?? field.title
        let folder = command?.folder.lastPathComponent ?? ""
        let saved = field.savedSettingText(config.extensions[folder]?[field.name])
        if field.type == .choice {
          field.options = field.availableOptions {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
          }
          if field.options?.isEmpty == true { continue }
          if let fallback = field.default, field.canonical(fallback) == nil { field.default = nil }
          field.optional = field.default == nil
        }
        field.value = saved.flatMap(field.canonical)
        let action = Self.settingID(field.name)
        field.name = action
        field.action = .named(action)
        controls.append(page.field(field))
      case .entries(let list):
        guard let folder = command?.folder.lastPathComponent else { continue }
        let count = config.extensions[folder].map { list.read($0[list.name]).entries.count } ?? 0
        let titles = list.description.components(separatedBy: " — ")
        controls.append(
          page.row(
            titles[0], subtitle: titles.dropFirst().first, value: String(count),
            action: .init(.editList(folder: folder, setting: list.name), title: "Open")))
      }
    }
    page.card(controls)
    var keys: [(String, HotkeyTarget)] = []
    if let command {
      if let target = command.commandHotkeyTarget { keys.append((command.manifest.name, target)) }
      keys += (command.manifest.items ?? []).compactMap { item in
        directory.itemHotkeyTarget(item, in: id).map { (item.title, $0) }
      }
    } else if id == "clipboard" {
      keys.append((ClipboardHistory.title, HotkeyTarget(target: id)))
    }
    let known = Set(keys.map(\.1))
    keys += config.hotkeys.compactMap { binding in
      guard binding.target.target == id, !known.contains(binding.target),
        hotkeyProblem(binding.target) != nil
      else { return nil }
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
    if let folder = location?.localFolder ?? command?.folder {
      page.card(page.row("Show in Finder", icon: "folder", action: .reveal(folder)))
    }
    return page.view
  }

  private func toggle(_ name: String, _ label: String, _ value: Bool, description: String? = nil) -> Field {
    Field(
      name: name, type: .bool, label: label, description: description, value: String(value),
      action: .named(name))
  }

  private func hotkeyProblem(_ target: HotkeyTarget) -> String? {
    let resolution = directory.resolveHotkey(target).resolution
    if let registration = store.bindingFailures[target], let problem = registration.problem {
      return problem
    }
    if resolution != .ok && resolution != .disabled { return "Hotkey unavailable: \(resolution.rawValue)." }
    return nil
  }

  private func hotkey(
    _ target: HotkeyTarget?, title: String, keys: Shortcut?, problem: String?, page: inout SettingsPage
  ) -> String {
    let canRemove = target != nil && keys != nil
    let rejection = store.rejection.flatMap { $0.target == target ? $0.problem : nil }
    var value = keys?.symbols ?? "Record Hotkey"
    if let recording, recording.target == target {
      value =
        recording.rejected
        ? "Use ⌘, ⌃, ⌥ or an F-key" : canRemove ? "Press a shortcut · ⌫ removes" : "Press a shortcut"
    }
    return page.row(
      title, subtitle: rejection ?? problem, value: value,
      action: .init(.hotkey(target, record: true), title: "Record"),
      extra: canRemove ? [.init(.hotkey(target, record: false))] : [])
  }
}

/// Writes the same page primitives an extension speaks, with the host's actions attached in memory.
private struct SettingsPage {
  let title: String
  let back: [String: String]?
  var blocks: [String] = []
  var fields: [Field] = []
  var actions: [String: [RowAction]] = [:]

  var view: ProviderView {
    var view = ProviderView(body: blocks.joined(separator: "\n\n"), back: back, fields: fields, title: title)
    view.hostActions = actions
    return view
  }

  mutating func heading(_ heading: String) { blocks.append("### " + heading) }
  mutating func card(_ rows: String...) { card(rows) }
  mutating func card(_ rows: [String]) {
    blocks.append((["<card>"] + rows.filter { !$0.isEmpty } + ["</card>"]).joined(separator: "\n\n"))
  }

  mutating func field(_ field: Field) -> String {
    fields.append(field)
    return "<field name=\(Page.quoted(field.name))/>"
  }

  mutating func row(
    _ title: String, subtitle: String? = nil, value: String? = nil, icon: String? = nil,
    action: RowAction? = nil, extra: [RowAction] = []
  ) -> String {
    var attributes = [("title", title)]
    if let subtitle { attributes.append(("subtitle", subtitle)) }
    if let value { attributes.append(("value", value)) }
    if let icon { attributes.append(("icon", icon)) }
    if let action {
      let key = "host-\(actions.count)"
      actions[key] = [action] + extra
      attributes.append(("run", key))
    }
    return "<row" + attributes.map { " \($0.0)=\(Page.quoted($0.1))" }.joined() + "/>"
  }
}
