import AppKit

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
  private var palette: PaletteController!
  private var configuration: ConfigurationStore!
  private lazy var hotkey = HotKeyRegistration { [weak self] shortcut in
    HotKey(
      keyCode: shortcut.keyCode, modifiers: shortcut.modifiers.rawValue,
      handler: { [weak self] time in self?.palette.toggle(eventTime: time) })
  }
  /// `hotkeys` in config.json, registered beside the launcher's and pressed through the palette.
  private lazy var bindings = CommandHotKeys { shortcut, press in
    HotKey(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers.rawValue, handler: { _ in press() })
  }
  private var status: NSStatusItem!
  private var shortcutItem: NSMenuItem!
  private var updater: Updater?
  /// URLs AppKit delivered before setup, which can happen on a cold launch; nil once set up.
  private var launchURLs: [URL]? = []

  public func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.accessory)
    let directory = Edition.current.configDirectory()
    let history = UsageHistory(url: directory.appending(path: "usage.json"))
    let apps = AppsProvider()
    let clipboard = ClipboardHistory(
      url: Edition.current.privateDirectory().appending(path: "clipboard-history.json"))
    let runs = AgentHistory(url: Edition.current.privateDirectory().appending(path: "agent-history.json"))
    let updater = Updater()
    self.updater = updater
    let runtime = RuntimeRecorder(url: RuntimeRecord.url(beside: AgentLog.standard()))
    let model = LauncherModel(
      apps: { _ in apps.index }, files: FilesProvider(), clipboard: clipboard, agentHistory: runs,
      history: history, folder: directory, extensionDataDirectory: Edition.current.extensionDataDirectory(),
      availableUpdate: { updater?.availableUpdate }, checkForUpdates: { updater?.checkForUpdates() },
      runtime: runtime)
    do {
      try ExtensionHost.installFiles(in: directory)
    } catch {
      model.installProblem = error.localizedDescription
    }
    configuration = model.store
    configuration.applyHotkey = { [weak self] in self?.hotkey.apply($0) }
    configuration.applyBinding = { [weak self] keys, target in
      guard let self else { return nil }
      return bindings.set(keys, for: target, launcher: configuration.configuration.hotkey)
    }
    bindings.onPress = { [weak self] in self?.palette.model.press($0) }
    let name = Edition.current.name
    var applied = Configuration()
    let register: (Configuration, Bool) -> Void = { [weak self] config, force in
      guard let self else { return }
      if force || config != applied || hotkey.inEffect == nil {
        applied = config
        (configuration.hotkeyProblem, configuration.bindingProblem) = bindings.apply(config, launcher: hotkey)
        configuration.bindingFailures = bindings.failures
        shortcutItem.title = "Open \(name) (\(hotkey.inEffect?.symbols ?? "menu"))"
      }
      runtime.register(
        HotkeyRegistrations(
          launcher: hotkey.snapshot(config.hotkey, problem: configuration.hotkeyProblem),
          bindings: bindings.latest),
        configFingerprint: configuration.fingerprint)
    }
    // Recording a shortcut pauses every hotkey so the recorder hears the keys.
    let pause: (Bool) -> Void = { [weak self] paused in
      guard let self else { return }
      hotkey.pause(paused)
      bindings.pause(paused)
      if !paused { register(configuration.configuration, true) }
    }
    if let updater {
      model.settingsCommand.automaticChecks = { updater.automaticallyChecks }
      model.settingsCommand.setAutomaticChecks = { updater.automaticallyChecks = $0 }
    }
    palette = PaletteController(model: model, pauseHotkeys: pause)
    apps.onChange = { [weak model] in model?.navigator.sourcesChanged([AppsProvider.id]) }
    status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let menu = NSMenu()
    shortcutItem = menu.addItem(
      withTitle: "Open \(name)", action: #selector(show), keyEquivalent: "")
    shortcutItem.target = self
    menu.addItem(palette.settingsMenuItem())
    let folder = menu.addItem(
      withTitle: "Open Config Folder", action: #selector(openConfigFolder), keyEquivalent: "")
    folder.target = self
    if updater != nil {
      menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        .target = self
    }
    menu.addItem(.separator())
    let quit = menu.addItem(withTitle: "Quit \(name)", action: #selector(quit), keyEquivalent: "q")
    quit.target = self
    status.menu = menu
    let appMenu = NSMenu()
    let root = NSMenuItem()
    root.submenu = menu.copy() as? NSMenu
    appMenu.addItem(root)
    let windows = NSMenu(title: "Window")
    windows.addItem(
      withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    let windowItem = NSMenuItem()
    windowItem.submenu = windows
    appMenu.addItem(windowItem)
    NSApp.mainMenu = appMenu
    let updateAction = #selector(checkForUpdates)
    let updateItems = [menu, root.submenu].compactMap { $0?.items.first { $0.action == updateAction } }
    Task { [weak self] in
      for await (waiting, version) in Observations({ (model.agent.waiting, updater?.availableUpdate) }) {
        self?.status.button?.image = Self.statusImage(name: name, dot: waiting || version != nil)
        let title = version.map { "Update to \($0)…" } ?? "Check for Updates…"
        for item in updateItems { item.title = title }
      }
    }
    // The app's one reaction to a configuration load, in order: the services (and through the screens'
    // redraw, voice), then the hotkey registrations, then the status item.
    configuration.onChange = { [weak self] config in
      guard let self else { return }
      Self.applyConfiguration(config, to: model)
      register(config, false)
      // Only what lasts: it is set when a configuration loads, so a recording's rejection would stay.
      status.button?.toolTip =
        configuration.problem ?? configuration.hotkeyProblem ?? configuration.bindingProblem
        ?? model.installProblem ?? "\(name): \(hotkey.inEffect?.symbols ?? "use menu to open")"
    }
    runtime.refreshPermissions(model.extensions.permissions)
    configuration.start()
    model.extensions.start()
    if let catalog = try? Catalog(folder: directory) {
      model.settingsCommand.catalog = catalog
      let maintenance = Catalog.Maintenance(
        catalog: catalog, existing: configuration.configuration.onboarded == nil
      ) { [weak model] catalog in
        model?.settingsCommand.catalog = catalog
        model?.navigator.commandDataChanged()
      }
      model.catalogMaintenance = maintenance
      maintenance.request()
    }
    Task { await apps.start() }
    palette.showOnLaunch(NSAppleEventManager.shared().currentAppleEvent, opening: launchURLs ?? [])
    launchURLs = nil
  }

  static func applyConfiguration(_ config: Configuration, to model: LauncherModel) {
    NSApp.appearance = config.appearance.nsAppearance
    model.apply(config)
  }

  public func applicationDidBecomeActive(_ notification: Notification) {
    palette?.applicationBecameActive()
  }

  public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool)
    -> Bool
  {
    palette.show()
    return true
  }

  public func application(_ application: NSApplication, open urls: [URL]) {
    guard launchURLs == nil else {
      launchURLs?.append(contentsOf: urls)
      return
    }
    for url in urls { palette.open(url) }
  }

  /// The menu bar icon: the app icon's tile with the bow cut out, and a dot at its top right while
  /// something waits for the user. A template, so the menu bar tints the dot with the icon.
  private static func statusImage(name: String, dot: Bool) -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { bounds in
      NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 4, yRadius: 4).fill()
      // The logo's flat lintel: at 8 pt wide a larger shoulder radius turns the bow into a round hoop.
      let mark = bow(in: NSRect(x: 6, y: 5, width: 6, height: 7), radius: 1.5)
      mark.lineWidth = 2
      NSGraphicsContext.current?.compositingOperation = .clear
      mark.stroke()
      if dot {
        let dot = NSRect(x: bounds.maxX - 5, y: bounds.maxY - 5, width: 5, height: 5)
        // A clear ring keeps the dot apart from the tile under it, and stops short of the bow.
        NSBezierPath(ovalIn: dot.insetBy(dx: -1, dy: -1)).fill()
        NSGraphicsContext.current?.compositingOperation = .sourceOver
        NSBezierPath(ovalIn: dot).fill()
      }
      return true
    }
    image.isTemplate = true
    image.accessibilityDescription = dot ? "\(name), something is waiting" : name
    return image
  }

  /// The bow as the centre line of its stroke: an upside-down U with its feet on `rect`'s bottom edge.
  nonisolated private static func bow(in rect: NSRect, radius: CGFloat) -> NSBezierPath {
    let path = NSBezierPath()
    path.move(to: NSPoint(x: rect.minX, y: rect.minY))
    path.appendArc(
      from: NSPoint(x: rect.minX, y: rect.maxY), to: NSPoint(x: rect.midX, y: rect.maxY), radius: radius)
    path.appendArc(
      from: NSPoint(x: rect.maxX, y: rect.maxY), to: NSPoint(x: rect.maxX, y: rect.minY), radius: radius)
    path.line(to: NSPoint(x: rect.maxX, y: rect.minY))
    return path
  }

  @objc private func show() { palette.show() }
  @objc private func openConfigFolder() {
    NSWorkspace.shared.open(configuration.url.deletingLastPathComponent())
  }
  @objc private func checkForUpdates() { updater?.checkForUpdates() }
  @objc private func quit() { NSApp.terminate(nil) }
  public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    Task {
      await palette.finish()
      sender.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }
}

extension Configuration.Appearance {
  /// What `NSApp.appearance` takes: nil follows the system.
  var nsAppearance: NSAppearance? {
    switch self {
    case .system: nil
    case .light: NSAppearance(named: .aqua)
    case .dark: NSAppearance(named: .darkAqua)
    }
  }
}
