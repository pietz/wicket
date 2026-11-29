import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
  private var window: NSWindow?
  private let store: ConfigurationStore
  private let extensions: ExtensionHost
  private let updater: Updater?
  private let pauseHotkey: (Bool) -> Void
  private let openPanelSettings: (String) -> Void
  init(
    store: ConfigurationStore, extensions: ExtensionHost,
    updater: Updater?, pauseHotkey: @escaping (Bool) -> Void,
    openPanelSettings: @escaping (String) -> Void
  ) {
    self.store = store
    self.extensions = extensions
    self.updater = updater
    self.pauseHotkey = pauseHotkey
    self.openPanelSettings = openPanelSettings
  }
  func show() {
    NSApp.setActivationPolicy(.regular)
    if window == nil {
      let tabs = NSTabViewController()
      tabs.tabStyle = .toolbar
      for (title, icon, isExtensions) in [
        ("General", "gearshape", false), ("Extensions", "puzzlepiece.extension", true),
      ] {
        let pane = SettingsPane(
          showExtensions: isExtensions, store: store, extensions: extensions,
          updater: updater, pauseHotkey: pauseHotkey,
          openPanelSettings: { [weak self] section in
            guard let self else { return }
            window?.close()
            openPanelSettings(section)
          })
        let controller = NSHostingController(rootView: pane)
        controller.title = title
        let tab = NSTabViewItem(viewController: controller)
        tab.label = title
        tab.image = NSImage(systemSymbolName: icon, accessibilityDescription: title)
        tabs.addTabViewItem(tab)
      }
      let window = NSWindow(contentViewController: tabs)
      window.styleMask = [.titled, .closable, .miniaturizable]
      window.toolbarStyle = .preference
      window.setContentSize(SettingsPane.size)
      window.isReleasedWhenClosed = false
      window.delegate = self
      window.center()
      self.window = window
    }
    // Accessory apps cannot reliably activate cooperatively; carried from the first Wicket.
    (NSApp as any SettingsActivation).activate(ignoringOtherApps: true)
    window!.makeKeyAndOrderFront(nil)
  }
  func windowWillClose(_ notification: Notification) {
    window = nil
    NSApp.setActivationPolicy(.accessory)
  }
}

struct SettingsPane: View {
  static let size = CGSize(width: 660, height: 480)
  let showExtensions: Bool
  let store: ConfigurationStore
  let extensions: ExtensionHost
  let updater: Updater?
  let pauseHotkey: (Bool) -> Void
  var openPanelSettings: (String) -> Void = { _ in }
  @State private var automaticChecks: Bool?
  @State private var recorder = ShortcutRecorder()
  @State private var transparency = SliderEdit("transparency")
  @State private var blur = SliderEdit("blurRadius")
  @State private var loginStatus = SMAppService.mainApp.status
  @State private var loginProblem: String?
  /// The Extensions tab's selected source.
  @State var selected: String? = "apps"
  private var config: Configuration { store.configuration }

  var body: some View {
    Group {
      if showExtensions {
        HStack(spacing: 0) {
          extensionList
          Divider()
          form { extensionDetail }.id(selected)
        }
        .onChange(of: selected) { recorder.stop() }
      } else {
        form { general }
      }
    }
    .frame(width: Self.size.width, height: Self.size.height)
    .onDisappear { recorder.stop() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      loginStatus = SMAppService.mainApp.status
    }
  }

  private func form(@ViewBuilder _ content: () -> some View) -> some View {
    Form {
      if let problem = store.problem {
        Section {
          warning(problem)
          Text("Keeping the last good configuration. Fix config.json to continue editing.")
          Button("Open Config Folder") { reveal(store.url.deletingLastPathComponent()) }
        }
      }
      if let problem = store.writeProblem { warning(problem) }
      Group { content() }.disabled(store.problem != nil)
    }
    .formStyle(.grouped)
  }
  private var directory: CommandDirectory {
    CommandDirectory(extensions: extensions, hosts: [], store: store)
  }

  private var recorderHint: some View {
    Text(
      recorder.rejected ? "Add ⌘, ⌃ or ⌥ (F-keys work alone). Esc cancels." : "Press a shortcut. Esc cancels."
    )
    .foregroundStyle(.secondary)
  }

  @ViewBuilder private var general: some View {
    Section {
      LabeledContent("Open Wicket") {
        shortcutButton(config.hotkey.symbols, recording: recorder.isRecording, minWidth: 120) {
          recorder.record(nil, store: store, pausing: pauseHotkey)
        }
      }
      if recorder.isRecording { recorderHint }
      if let rejection = store.rejection, rejection.target == nil {
        warning(rejection.problem)
      } else if let problem = store.hotkeyProblem {
        warning(problem)
      }
      Picker("Appearance", selection: binding(config.appearance.rawValue, key: "appearance")) {
        ForEach(Configuration.Appearance.allCases, id: \.self) { appearance in
          Text(appearance.rawValue.capitalized).tag(appearance.rawValue)
        }
      }
      Slider(
        value: Binding(
          get: { transparency.value ?? config.transparency }, set: { transparency.value = $0 }),
        in: 0...1,
        step: 0.1
      ) {
        Text("Transparency")
      } minimumValueLabel: {
        Text("Solid")
      } maximumValueLabel: {
        Text("Clear")
      } onEditingChanged: { editing in
        transparency.editingChanged(editing, store: store)
      }
      Slider(
        value: Binding(get: { blur.value ?? config.blurRadius }, set: { blur.value = $0 }),
        in: Configuration.blurRadiusRange,
        step: 0.5
      ) {
        Text("Blur")
      } minimumValueLabel: {
        Text("Sharp")
      } maximumValueLabel: {
        Text("Soft")
      } onEditingChanged: { editing in
        blur.editingChanged(editing, store: store)
      }
      Picker("Text size", selection: binding(config.textSize.rawValue, key: "textSize")) {
        ForEach(Configuration.TextSize.allCases, id: \.self) { size in
          Text(size.rawValue.capitalized).tag(size.rawValue)
        }
      }
      Toggle("Only show results when typing", isOn: resultsOnlyWhenTyping)
    }
    let resolutions = extensions.scanned ? directory.hotkeyResolutions() : [:]
    let owners = Set(extensions.ids + ["clipboard"])
    let unavailable = config.hotkeys.filter { binding in
      binding.target.target.map(owners.contains) != true
        && shortcutProblem(for: binding.target, resolution: resolutions[binding.target]) != nil
    }
    if !unavailable.isEmpty {
      Section("Hotkeys") {
        ForEach(unavailable, id: \.target) { binding in
          unavailableHotkeyRow(binding, resolution: resolutions[binding.target])
        }
      }
    }
    Section {
      Toggle(
        "Launch at login",
        isOn: Binding(
          get: {
            loginStatus == .enabled || loginStatus == .requiresApproval
          },
          set: { enabled in
            do {
              if enabled {
                try SMAppService.mainApp.register()
              } else {
                try SMAppService.mainApp.unregister()
              }
              loginProblem = nil
            } catch {
              loginProblem =
                "macOS couldn't change launch at login. An ad hoc signed build may be refused. \(error.localizedDescription)"
            }
            loginStatus = SMAppService.mainApp.status
          }))
      if loginStatus == .requiresApproval {
        Text("Waiting for approval in Login Items.").foregroundStyle(.secondary)
        Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
      } else if loginStatus == .notFound {
        Text("macOS couldn't find a registered login item for this build.").foregroundStyle(.secondary)
      }
      if let loginProblem { Text(loginProblem).foregroundStyle(.red) }
    } footer: {
      Text("Launch at login is managed by macOS.")
    }
    if let updater {
      Section {
        Toggle(
          "Check for updates automatically",
          isOn: Binding(
            get: { automaticChecks ?? updater.automaticallyChecks },
            set: {
              updater.automaticallyChecks = $0
              automaticChecks = $0
            }))
        LabeledContent("Version \(Self.version)") {
          Button("Check for Updates…") { updater.checkForUpdates() }
        }
      }
    }
    Section {
      Button("Open Config Folder") { reveal(store.url.deletingLastPathComponent()) }
    } footer: {
      Text("Settings live in config.json. You and your agent can still edit it directly.")
    }
    Section {
      Button("Open Voice Settings…") { openPanelSettings("voice") }
      Button("Open Agent Settings…") { openPanelSettings("agent") }
    }
  }

  private static var version: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
  }
  private func warning(_ problem: String) -> some View {
    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
  }

  // MARK: Extensions

  private static let builtins = [
    "apps": ("Apps", "square.grid.2x2", "Finds the apps on this Mac by name."),
    "files": ("Files", "doc", "Finds files by name with Spotlight, from two characters on."),
    "clipboard": (
      ClipboardHistory.title, "doc.on.clipboard", "Keeps the texts and images you copy to paste them again."
    ),
  ]
  private func title(_ id: String) -> String {
    Self.builtins[id]?.0 ?? extensions.commands[id]?.manifest.name ?? String(id.dropFirst("extension:".count))
  }
  private var extensionList: some View {
    let sources = config.sources(extensions: extensions.ids)
    return List(selection: $selected) {
      Section("Built in") {
        ForEach(sources.filter { Self.builtins[$0.id] != nil }, id: \.id, content: sourceRow)
      }
      Section("Extensions") {
        ForEach(extensionSources(sources), id: \.id, content: sourceRow)
      }
    }
    .listStyle(.sidebar)
    .safeAreaInset(edge: .bottom) {
      Button("Extensions Folder") { reveal(extensions.folder.appending(path: "extensions")) }.padding(10)
    }
    .frame(width: 200)
  }
  private func extensionSources(_ sources: [Configuration.ProviderEntry]) -> [Configuration.ProviderEntry] {
    sources.filter { Self.builtins[$0.id] == nil }.sorted { title($0.id) < title($1.id) }
  }
  private func sourceRow(_ source: Configuration.ProviderEntry) -> some View {
    let id = source.id
    let icon =
      extensions.problems[id] != nil
      ? "exclamationmark.triangle" : Self.builtins[id]?.1 ?? extensions.commands[id]?.manifest.icon
    return HStack {
      if let icon, ExtensionIcons.fileType(icon) != nil, let command = extensions.commands[id] {
        Label {
          Text(title(id))
        } icon: {
          ExtensionIcon(value: icon, command: command, host: extensions, symbolSize: 13)
            .frame(width: 16, height: 16)
        }
      } else {
        Label(title(id), systemImage: icon ?? "puzzlepiece.extension")
      }
      Spacer()
      if extensions.locations[id]?.shadowsBuiltIn == true {
        Image(systemName: "square.on.square")
          .font(.caption2).foregroundStyle(.secondary)
          .help("A local copy replaces the built-in version")
          .accessibilityLabel("Local copy replaces the built-in version")
      }
      Toggle(
        title(id),
        isOn: Binding(
          get: { source.enabled },
          set: { enabled in store.change { try $0.setProvider(id, enabled: enabled) } })
      )
      .labelsHidden().toggleStyle(.switch).controlSize(.mini).disabled(store.problem != nil)
    }
    .tag(id)
  }
  @ViewBuilder private var extensionDetail: some View {
    let id = selected ?? "apps"
    let directory = self.directory
    let resolutions = extensions.scanned ? directory.hotkeyResolutions() : [:]
    let command = extensions.commands[id]
    let location = extensions.locations[id]
    if id == "clipboard" || location?.localCopy != nil
      || command?.manifest.settings.contains(where: { $0.list != nil }) == true
    {
      Section {
        Button("Open Extension Settings") { openPanelSettings(SettingsCommand.extensionSection(id)) }
      }
    }
    if let about = Self.builtins[id]?.2 ?? command?.manifest.description {
      Section {
      } header: {
        Text(about).font(.callout).foregroundStyle(.secondary).lineLimit(1).help(about)
          .padding(.bottom, 6)
      }
    }
    if let problem = extensions.problems[id] {
      warning(problem.message).textSelection(.enabled)
    }
    if let command {
      let folder = command.folder.lastPathComponent
      let fields = command.manifest.settings.compactMap { setting in
        if case .field(let field) = setting { return field }
        return nil
      }
      if !fields.isEmpty {
        Section("Settings") {
          ForEach(fields, id: \.name) { field in
            let saved = field.savedSettingText(config.extensions[folder]?[field.name])
            SettingField(setting: field, saved: saved) { value in
              store.change { try $0.set(field.name, to: value, forExtension: folder) }
            }
          }
        }
      }
    }
    let targets: [(String, HotkeyTarget)] =
      id == "clipboard"
      ? [(ClipboardHistory.title, HotkeyTarget(target: id))]
      : command.map { command in
        (command.commandHotkeyTarget.map { [(command.manifest.name, $0)] } ?? [])
          + (command.manifest.items ?? []).compactMap { item in
            directory.itemHotkeyTarget(item, in: id).map { (item.title, $0) }
          }
      } ?? []
    let listed = Set(targets.map(\.1))
    let unavailable = config.hotkeys.filter { binding in
      let target = binding.target
      guard target.target == id, !listed.contains(target),
        shortcutProblem(for: target, resolution: resolutions[target]) != nil
      else { return false }
      guard target.entryList != nil, let item = command?.item(for: target) else { return true }
      return directory.itemHotkeyTarget(item, in: id) != target
    }
    if !targets.isEmpty || !unavailable.isEmpty {
      Section("Hotkeys") {
        ForEach(targets, id: \.1) { title, target in
          hotkeyRow(title, target, resolution: resolutions[target])
        }
        ForEach(unavailable, id: \.target) { binding in
          unavailableHotkeyRow(binding, resolution: resolutions[binding.target])
        }
      }
    }
  }

  private func hotkeyRow(
    _ title: String, _ target: HotkeyTarget, resolution: HotkeyRegistrations.Resolution?
  ) -> some View {
    VStack(alignment: .leading) {
      LabeledContent(title) { shortcutControls(target) }
      shortcutFeedback(for: target, resolution: resolution)
    }
  }

  func shortcutProblem(for target: HotkeyTarget, resolution: HotkeyRegistrations.Resolution?) -> String? {
    if let rejection = store.rejection, rejection.target == target { return rejection.problem }
    if let registration = store.bindingFailures[target], let problem = registration.problem {
      if let inEffect = registration.inEffect, let old = try? Shortcut(inEffect) {
        return "\(problem) \(old.symbols) still works."
      }
      return problem
    }
    guard let resolution, resolution != .ok else { return nil }
    return "Hotkey unavailable: \(resolution.rawValue)."
  }

  @ViewBuilder private func shortcutFeedback(
    for target: HotkeyTarget, resolution: HotkeyRegistrations.Resolution?
  ) -> some View {
    if recorder.target == target { recorderHint }
    if let problem = shortcutProblem(for: target, resolution: resolution) { warning(problem) }
  }

  private func shortcutControls(_ target: HotkeyTarget) -> some View {
    let keys = config.hotkeys.first { $0.target == target }?.keys
    return HStack(spacing: 4) {
      if keys != nil {
        Button("Remove Hotkey", systemImage: "xmark.circle.fill") { store.bind(nil, to: target) }
          .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
      }
      shortcutButton(keys?.symbols ?? "Record Hotkey", recording: recorder.target == target, minWidth: 110) {
        recorder.record(target, store: store, pausing: pauseHotkey)
      }
    }
  }
  private func unavailableHotkeyRow(
    _ binding: Configuration.Hotkey, resolution: HotkeyRegistrations.Resolution?
  ) -> some View {
    VStack(alignment: .leading) {
      LabeledContent(binding.target.description) {
        Text(binding.keys.symbols)
        Button("Remove") { store.bind(nil, to: binding.target) }
      }
      shortcutFeedback(for: binding.target, resolution: resolution)
    }
  }
  /// A shortcut's button: it shows the keys, and a press starts recording or, while recording, stops it.
  private func shortcutButton(
    _ keys: String, recording: Bool, minWidth: CGFloat, start: @escaping () -> Void
  ) -> some View {
    Button {
      if recording { recorder.stop() } else { start() }
    } label: {
      Text(recording ? "Press a shortcut…" : keys).frame(minWidth: minWidth)
    }
  }
  var resultsOnlyWhenTyping: Binding<Bool> {
    binding(config.resultsOnlyWhenTyping, key: "resultsOnlyWhenTyping")
  }

  private func binding<T>(_ value: T, key: String, group: String? = nil) -> Binding<T> {
    Binding(get: { value }, set: { new in store.change { try $0.set(key, to: new, in: group) } })
  }
  private func reveal(_ folder: URL) { NSWorkspace.shared.open(folder) }
}

/// One of an extension's settings: saved on Return or when the field loses focus, and removed when emptied,
/// so the manifest's default, shown as the prompt, applies again.
private struct SettingField: View {
  let setting: Field
  let saved: String?
  let save: (String?) -> Void
  @State private var draft: String?
  @FocusState private var focused: Bool
  var body: some View {
    let value = Binding<String?>(
      get: { draft ?? saved },
      set: { value in
        if setting.inSearchBar { draft = value ?? "" } else { saveOverride(value) }
      })
    SettingControl(field: setting, value: value)
      .focused($focused)
      .onSubmit(commit)
      .onChange(of: focused) { if !focused { commit() } }
      .onDisappear(perform: commit)
    if let draft, !draft.isEmpty, setting.canonical(draft) == nil {
      Text(
        setting.min == nil && setting.max == nil && setting.step == nil
          ? "Enter a number using a decimal point." : "Enter a number within the allowed range and step."
      ).foregroundStyle(.red)
    }
  }
  private func commit() {
    guard let value = draft, value.isEmpty || setting.canonical(value) != nil else { return }
    draft = nil
    if value != saved ?? "" { saveOverride(value.isEmpty ? nil : value) }
  }
  private func saveOverride(_ value: String?) {
    let standard = setting.default.flatMap(setting.canonical)
    save(value.flatMap(setting.canonical) == standard ? nil : value)
  }
}

private struct SettingControl: View {
  let field: Field
  @Binding var value: String?
  private var label: String { field.label ?? field.title }
  private var text: Binding<String> { Binding(get: { value ?? "" }, set: { value = $0 }) }
  private var choice: Binding<String?> {
    Binding(get: { value.flatMap { field.canonical($0) != nil ? $0 : nil } }, set: { value = $0 })
  }

  var body: some View {
    Group {
      switch field.type {
      case .bool:
        Toggle(
          label,
          isOn: Binding(
            get: { (choice.wrappedValue ?? field.default) == "true" },
            set: { value = $0 ? "true" : "false" }
          )
        ).toggleStyle(.switch)
      case .choice:
        let filtersApps = field.options?.contains { $0.requiresApp != nil } == true
        let options =
          filtersApps
          ? field.availableOptions { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
          : field.options ?? []
        let defaultOption = options.first { $0.value == field.default }
        let selection =
          filtersApps
          ? Binding(
            get: { options.first { $0.value == value }?.value ?? defaultOption?.value },
            set: { value = $0 == defaultOption?.value ? nil : $0 }
          )
          : choice
        Picker(label, selection: selection) {
          if !filtersApps || defaultOption == nil {
            Text(defaultOption.map { "Default (\($0.label))" } ?? "Unset").tag(nil as String?)
          }
          ForEach(options, id: \.value) { Text($0.label).tag(Optional($0.value)) }
        }
      case .text, .number:
        TextField(label, text: text, prompt: field.default.map { Text($0) })
      }
    }
    .help(field.description ?? "")
  }
}

@MainActor protocol SettingsActivation {
  func activate(ignoringOtherApps flag: Bool)
}
extension NSApplication: SettingsActivation {}
