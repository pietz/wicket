import AppKit
import ServiceManagement
import SwiftUI

/// Where the panel's keys go once decided (`PaletteKeyAction.decide`), and what deciding them needs.
@MainActor protocol PaletteKeyTarget: AnyObject {
  var permissionPending: Bool { get }
  var hasFields: Bool { get }
  /// Does what a key means; false leaves it to the panel: AppKit's editing shortcuts and the keys it types.
  func handle(_ action: PaletteKeyAction) -> Bool
}

/// Focus and event routing extracted from the first Wicket, without its command/frame layer.
class PalettePanel: NSPanel {
  weak var target: (any PaletteKeyTarget)?
  /// The input's native field, which the first key finds even before SwiftUI finished an update.
  weak var field: NSTextField?
  init() {
    super.init(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
      backing: .buffered, defer: false)
    isFloatingPanel = true
    level = .floating
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    isReleasedWhenClosed = false
    hidesOnDeactivate = false
    animationBehavior = .none
  }
  /// A borderless panel refuses key status by default; without it the launcher gets no typing,
  /// and clicking away never resigns key to close it.
  override var canBecomeKey: Bool { true }
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, route(event) { return }
    super.sendEvent(event)
  }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    route(event) || super.performKeyEquivalent(with: event)
  }
  /// ⇧← or ⇧→. Arrow keys also carry the numeric-pad and function flags, so only the modifiers a
  /// shortcut can hold count.
  static func extendsSelection(_ event: NSEvent) -> Bool {
    Shortcut.Modifiers(event.modifierFlags) == .shift && [123, 124].contains(Int(event.keyCode))
  }
  func route(_ event: NSEvent) -> Bool {
    guard isKeyWindow else { return false }
    // The first key after summon must find the field even before SwiftUI finishes its update.
    let flagsOnly = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    let permissionPending = target?.permissionPending == true
    // A page's read-only text keeps a selection, not typing, and ⇧← and ⇧→ extend that selection.
    let editing = (firstResponder as? NSTextView)?.isEditable == true || firstResponder is NSTextField
    let extending = firstResponder is NSTextView && Self.extendsSelection(event)
    if !permissionPending, !editing, !extending,
      flagsOnly.isDisjoint(with: [.command, .control]),
      ![48, 53, 36, 76, 125, 126].contains(Int(event.keyCode)),
      let field
    {
      makeFirstResponder(field)
    }
    let action = PaletteKeyAction.decide(
      keyCode: Int(event.keyCode), characters: event.charactersIgnoringModifiers,
      modifiers: Shortcut.Modifiers(event.modifierFlags),
      hasMarkedText: (firstResponder as? NSTextView)?.hasMarkedText() == true,
      permissionPending: permissionPending, isARepeat: event.isARepeat,
      hasFields: target?.hasFields == true,
      editing: (firstResponder as? NSTextView)?.isEditable == true
        || (firstResponder as? NSTextField)?.isEditable == true)
    if target?.handle(action) == true { return true }
    switch action {
    case .passThrough, .focus, .step: return false
    case .edit(let edit):
      let selector: Selector =
        switch edit {
        case .cut: #selector(NSText.cut(_:))
        case .copy: #selector(NSText.copy(_:))
        case .paste: #selector(NSText.paste(_:))
        case .selectAll: #selector(NSText.selectAll(_:))
        case .undo: Selector(("undo:"))
        case .redo: Selector(("redo:"))
        }
      NSApp.sendAction(selector, to: nil, from: self)
    default: break
    }
    return true
  }

}

@MainActor @Observable
final class PaletteController: NSObject, NSWindowDelegate, PaletteKeyTarget, PaletteSurface {
  let panel: PalettePanel
  /// The committed screens and footer. The view draws it and the frame is sized from it.
  private(set) var presentation: PalettePresentation
  let model: LauncherModel
  let navigator: Navigator
  let renderer: NativePageRenderer
  /// What the panel types and says into the screens, and its voice.
  let input: PanelInput
  /// Records a row's hotkey: Set Hotkey… makes the next shortcut pressed its hotkey, under the
  /// launcher's rules, with every global hotkey paused (`pauseHotkeys`) so it hears the keys.
  let recorder = ShortcutRecorder()
  @ObservationIgnored private var recordingTurn: String?
  @ObservationIgnored private let pauseHotkeys: (Bool) -> Void
  @ObservationIgnored private lazy var searchFieldEditor: NSTextView = {
    // Match AppKit's field editor. TextKit 2 doesn't expand the editor horizontally as text is added.
    let editor = SearchField.Editor(usingTextLayoutManager: false)
    editor.isFieldEditor = true
    return editor
  }()
  @ObservationIgnored private let openURL: (URL) -> Bool
  /// Opens an application and calls back once Launch Services answered; tests hold the answer.
  @ObservationIgnored private let openApplication: (URL, @escaping @MainActor (Error?) -> Void) -> Void
  @ObservationIgnored private var anchor = NSPoint.zero
  @ObservationIgnored private var needsInitialLayout = true
  @ObservationIgnored private var previousApp: NSRunningApplication?
  @ObservationIgnored private var visibleStarted: TimeInterval?
  @ObservationIgnored private var footerUpdates: Task<Void, Never>?
  /// Between `show` and `hide`. A hidden panel renders nothing, so the renderer can release its page.
  private var isOpen = false
  /// Drives the timer and orb from a fixed capture time or a stepped recording.
  var frozenTurnElapsed: TimeInterval?
  private enum Handoff {
    case command
    case permission(Permission)
  }
  @ObservationIgnored private var handoff: Handoff?

  /// `drawsGlass` false leaves the surfaces' backing alone, for offscreen renders, which cannot show glass.
  init(
    model: LauncherModel, drawsGlass: Bool = true, panel: PalettePanel = PalettePanel(),
    frozenTurnElapsed: TimeInterval? = nil,
    transcriber: @escaping () -> any Transcriber = { AppleTranscriber() },
    pauseHotkeys: @escaping (Bool) -> Void = { _ in },
    openURL: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) },
    openApplication: @escaping (URL, @escaping @MainActor (Error?) -> Void) -> Void = { url, done in
      NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
        Task { @MainActor in done(error) }
      }
    }
  ) {
    self.panel = panel
    self.frozenTurnElapsed = frozenTurnElapsed
    self.openApplication = openApplication
    self.model = model
    self.openURL = openURL
    self.pauseHotkeys = pauseHotkeys
    let navigator = model.navigator
    self.navigator = navigator
    presentation = navigator.presentation
    // A `wicket://` link in a page is an address; any other goes to the system.
    renderer = NativePageRenderer { [weak navigator] url in
      if let scheme = url.scheme?.lowercased(), Address.schemes.contains(scheme) {
        if let address = Address(url: url) { navigator?.go(address) }
      } else {
        NSWorkspace.shared.open(url)
      }
    }
    input = PanelInput(
      navigator: navigator, agent: model.agent, store: model.store,
      transcriber: transcriber, runtime: model.runtime,
      permissionFinished: { [weak panel] in
        guard let panel, panel.isVisible else { return }
        panel.makeKey()
      })
    super.init()
    panel.delegate = self
    panel.target = self
    navigator.surface = self
    panel.setAccessibilityLabel("Wicket Launcher")
    let root = NSHostingView(
      rootView: LauncherView(panel: self, drawsGlass: drawsGlass))
    root.sizingOptions = []
    panel.contentView = root
    model.extensions.onIconChange = { [weak self] in
      guard let self, isOpen else { return }
      renderer.refreshExtensionIcons()
    }
    renderer.onTarget = { [weak navigator] id, revision in
      navigator?.clickTarget(id, revision: revision)
    }
    renderer.onText = { [weak self] name, event, turn in
      // Ordering out can end the native editor while its draft stays on the navigator's page.
      guard let self, isOpen else { return }
      switch event {
      case .focus: navigator.focusPageText(name, turn: turn)
      case .edit(let value): navigator.editPageText(name, to: value, turn: turn)
      case .suggestion(let value): navigator.suggestPageText(name, value: value, turn: turn)
      case .blur: navigator.blurPageText(name, turn: turn)
      }
    }
    renderer.onFieldChange = { [weak self] change, turn in
      guard let self, isOpen else { return }
      navigator.changeField(change, turn: turn)
    }
    renderer.onFieldFocus = { [weak self] turn in
      guard let self, isOpen, turn == navigator.pageTurn, navigator.focusedPageField == nil,
        let field = panel.field
      else { return }
      navigator.focusedField = nil
      panel.makeFirstResponder(field)
    }
    recorder.onStateChange = { [weak model, weak recorder] in
      guard let model, let recorder else { return }
      model.settingsCommand.recording =
        recorder.isRecording
        ? .init(target: recorder.target, rejected: recorder.rejected) : nil
      model.navigator.commandDataChanged()
    }
    let input = self.input
    footerUpdates = Task { [weak self] in
      for await (problem, voice) in Observations({ (model.problem, input.status) }) {
        self?.updateFooter(problem, voice: voice)
      }
    }
  }
  isolated deinit {
    footerUpdates?.cancel()
    panel.contentView = nil
  }
  var permissionPending: Bool { presentation.permissionPending }
  var hasFields: Bool { navigator.hasFieldNavigation }
  func handle(_ action: PaletteKeyAction) -> Bool {
    if input.keyPressed(action) { return true }
    switch action {
    case .dismiss: if !navigator.escape() { hide() }
    case .run: run()
    case .send: navigator.askAgent()
    case .cancelTurn: navigator.cancelTurn()
    case .settings: showSettings()
    case .actions: navigator.toggleActions()
    case .permission(let allow): navigator.decide(allow)
    case .permissionEdit: navigator.refusePermissionEdit()
    case .move(let delta): navigator.move(delta)
    case .step(let delta): return navigator.stepField(delta)
    case .focus(let delta): return navigator.moveFocus(delta)
    case .edit, .consume, .passThrough: return false
    }
    return true
  }
  /// What the screens show changed: drawn in the same turn, so the native frame and the content change
  /// together. A hidden panel renders nothing.
  func present(_ change: PaletteChange, _ presentation: PalettePresentation) {
    let cardChanged = self.presentation.showsCard != presentation.showsCard
    if panel.isVisible, presentation.hidesSearch,
      self.presentation.focusedPageField != nil, presentation.focusedPageField == nil
    {
      panel.makeFirstResponder(nil)
    }
    if self.presentation != presentation { self.presentation = presentation }
    renderer.focusedField = presentation.focusedPageField
    switch change {
    case .content:
      input.screensChanged()
      // Recording belongs to the screen it began on: a click that leaves it (e.g. Ask Agent to Merge)
      // must hand the keys and the paused hotkeys back.
      if recorder.isRecording, presentation.pageTurn != recordingTurn { recorder.stop() }
      if isOpen { renderContent() }
      resize()
    case .selection:
      renderer.selected = presentation.selectedTarget
      // Beside a list, the selected item's detail, with its neighbors' pictures prepared.
      if isOpen, presentation.preview != nil {
        renderContent()
      }
      if cardChanged { resize() }
    }
  }
  /// A footer update can arrive without a screen change.
  private func updateFooter(_ problem: String?, voice: String?) {
    guard isOpen, problem != presentation.footerProblem || voice != presentation.voiceStatus else { return }
    var updated = presentation
    updated.footerProblem = problem
    updated.voiceStatus = voice
    let resizeCard = updated.showsFooter != presentation.showsFooter
    presentation = updated
    if resizeCard { resize() }
  }
  var isShown: Bool { isOpen }
  func tileGrid(containing target: String, turn: String) -> PageTileGrid? {
    guard isOpen, renderer.renderedTurn == turn else { return nil }
    return renderer.tileGrids[target]
  }
  @discardableResult func perform(_ effect: PaletteEffect) -> Bool {
    switch effect {
    case .hide: hide()
    case .restoreFocus: if panel.isVisible { panel.makeKey() }
    case .checkForUpdates: model.checkForUpdates()
    case .run(let action, let result): return perform(action, from: result)
    }
    return true
  }
  func settingsMenuItem() -> NSMenuItem {
    let item = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
    item.target = self
    return item
  }
  @objc func showSettings() {
    if navigator.visibleCommand?.id == model.settingsCommand.id {
      if !isOpen { show(listen: false) }
    } else {
      show(listen: false) { [navigator] in navigator.go(SettingsCommand.address("")) }
    }
  }
  func applicationBecameActive() {
    if handoff != nil {
      show(listen: false)
    } else if isOpen, navigator.visibleCommand?.descriptor?.resumesAfterExternalAction == true {
      navigator.commandDataChanged()
    }
  }
  func toggle(eventTime: TimeInterval) {
    if panel.isVisible { hide() } else { show(eventTime: eventTime) }
  }
  /// What a launch shows: the addresses of the `wicket://` URLs that launched Wicket, nothing yet when
  /// the launch is a URL still to arrive (`kAEGetURL`) or a login item, otherwise the root.
  func showOnLaunch(_ event: NSAppleEventDescriptor?, opening urls: [URL] = [], orderFront: Bool = true) {
    guard urls.isEmpty else { return urls.forEach(open) }
    if event?.eventID == AEEventID(kAEGetURL) { return }
    if event?.eventID == kAEOpenApplication,
      event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    {
      // Let the main run loop process any pending launch work and events first.
      let observer = CFRunLoopObserverCreateWithHandler(
        nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 0
      ) {
        [weak self] _, _ in
        MainActor.assumeIsolated { self?.prepareInitialLayout() }
      }
      CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .defaultMode)
      return
    }
    show(orderFront: orderFront, listen: false)
  }
  func show(arriving: @escaping () -> Void) { show(listen: false, arriving: arriving) }
  /// `arriving`: what the panel shows, committed before it is drawn (`PaletteSurface.show`); without it,
  /// the screens are brought up to date once it is up.
  func show(
    eventTime: TimeInterval = ProcessInfo.processInfo.systemUptime, orderFront: Bool = true,
    listen: Bool = true, arriving: (() -> Void)? = nil
  ) {
    guard !panel.isVisible else {
      arriving?()
      panel.makeKey()
      return
    }
    needsInitialLayout = false
    let returning = handoff
    handoff = nil
    previousApp = NSWorkspace.shared.frontmostApplication
    let mouse = NSEvent.mouseLocation
    let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
    let visible = screen?.visibleFrame ?? .zero
    anchor = NSPoint(
      x: (visible.midX - PaletteLayout.width / 2).rounded(),
      y: (visible.maxY - visible.height * 0.2 + PaletteLayout.margin).rounded())
    model.reopen()
    renderer.cap = PaletteLayout.answerCap(available: anchor.y - visible.minY)
    isOpen = true
    arriving?()
    // An arriving action can hide the panel again.
    guard isOpen else { return }
    if arriving == nil, let returning {
      switch returning {
      case .command: navigator.refresh()
      case .permission(let permission):
        if model.extensions.permissions.status(permission) == .granted {
          navigator.refresh(grantedPermission: true)
        }
      }
    }
    if !navigator.hasBackgroundTurn { model.agent.seen() }
    presentation = navigator.presentation
    if arriving == nil, returning == nil, presentation.focusedPageField != nil {
      renderer.textReplacement += 1
    }
    renderContent()
    resize()
    visibleStarted = eventTime
    if orderFront {
      if panel.canBecomeKey { panel.makeKeyAndOrderFront(nil) }
      panel.orderFrontRegardless()
    }
    if listen, returning == nil {
      input.arm()
      updateFooter(model.problem, voice: input.status)
    }
    panel.contentView?.layoutSubtreeIfNeeded()
    if panel.canBecomeKey, !presentation.hidesSearch, !presentation.permissionPending,
      navigator.focusedPageField == nil,
      let input = panel.field
    {
      panel.makeFirstResponder(input)
      SearchField.moveCaretToEnd(of: input)
    }
    if arriving == nil, returning == nil { navigator.refreshOnReopen() }
    model.catalogMaintenance?.request()
  }
  /// A direct hotkey's effect can ask to hide the panel while it is already hidden.
  func hide() { hide(for: nil) }
  private func hide(for handoff: Handoff?) {
    guard isOpen else { return }
    isOpen = false
    self.handoff = handoff
    input.stop(.hidden)
    panel.orderOut(nil)
    recorder.stop()
    model.store.rejection = nil
    navigator.dismiss(keepingCommand: handoff != nil)
  }
  private var panelHeight: CGFloat {
    PaletteLayout.panelHeight(
      card: PaletteLayout.cardHeight(presentation, answer: renderer.height, cap: renderer.cap),
      hidesSearch: presentation.hidesSearch)
  }
  private func prepareInitialLayout() {
    guard needsInitialLayout else { return }
    needsInitialLayout = false
    panel.setContentSize(NSSize(width: PaletteLayout.width, height: panelHeight))
    panel.contentView?.layoutSubtreeIfNeeded()
  }
  private func resize() {
    guard panel.isVisible || anchor != .zero else { return }
    let frame = PaletteLayout.frame(anchor: anchor, height: panelHeight)
    if panel.frame != frame { panel.setFrame(frame, display: false) }
    panel.contentView?.layoutSubtreeIfNeeded()
    panel.invalidateShadow()
  }
  /// The page that is open: a detail, the conversation's answer or an extension's body, or beside a list
  /// the selected item's detail. Another list has none, and the renderer is not touched.
  private func renderContent() {
    let appearance = panel.effectiveAppearance
    let textSize = model.configuration.textSize
    if let preview = presentation.preview {
      renderer.selected = nil
      renderer.update(
        preview.page, turn: preview.turn, width: PaletteLayout.splitDetail,
        textSize: textSize, appearance: appearance)
      for url in preview.nearbyPictures { _ = PagePictures.thumbnail(url) }
    } else if let page = presentation.page {
      renderer.selected = presentation.selectedTarget
      renderer.update(
        page, turn: presentation.pageTurn,
        streaming: !presentation.inDetail && presentation.agent.map { $0.busy && $0.streaming } == true,
        textSize: textSize, appearance: appearance)
    }
  }

  func appearanceChanged() {
    guard isOpen else { return }
    renderContent()
    resize()
  }

  /// A `wicket://` URL from outside (`Navigator.open`).
  func open(_ url: URL) {
    if let address = Address(url: url) { navigator.open(address) }
  }
  /// Return, a button or a menu item (`Navigator.run`).
  func run(_ chosen: RowAction? = nil) { navigator.run(chosen) }
  /// What Return, a button or a menu item chose that leaves the screens: the effects on the panel and the
  /// system.
  private func perform(_ action: RowAction, from result: Result?) -> Bool {
    // A hotkey's paste goes to the app in front, not the one the panel last showed over.
    if !isOpen { previousApp = NSWorkspace.shared.frontmostApplication }
    func record() { if let result { navigator.record(result) } }
    let command = navigator.visibleCommand
    let commandHandoff: Handoff? =
      command?.id == result?.provider && command?.descriptor?.resumesAfterExternalAction == true
      ? .command : nil
    switch action.kind {
    case .copy, .clip(_, paste: false):
      guard writePasteboard(action.kind) else { return false }
      record()
      hide()
    case .loginItems:
      hide(for: commandHandoff)
      SMAppService.openSystemSettingsLoginItems()
    case .hotkey(let target, record: true):
      navigator.revealRootResults()
      recordingTurn = navigator.pageTurn
      recorder.record(
        target, in: panel, store: model.store, pausing: pauseHotkeys,
        finished: { [weak navigator] in navigator?.commandDataChanged() })
    case .showTurn, .cancelTurn, .dismissTurn, .run, .send, .ask, .detail, .field, .hotkey, .checkForUpdates,
      .dismissNotice,
      .save, .confirm, .decideConfirmation, .showConfirmationDetails, .clearAgentHistory,
      .removeExtension, .restoreExtension:
      return false
    case .reveal(let url):
      if let commandHandoff { hide(for: commandHandoff) }
      NSWorkspace.shared.activateFileViewerSelecting([url])
      record()
      if commandHandoff == nil { hide() }
    case .paste, .clip(_, paste: true):
      guard model.extensions.permissions.status(.accessibility) == .granted, let previousApp,
        previousApp.processIdentifier != getpid(),
        !previousApp.isTerminated
      else {
        navigator.actionProblem =
          "Paste requires Accessibility access for Wicket and a previous app. Enable it in System Settings, then reopen Wicket."
        return false
      }
      guard writePasteboard(action.kind) else { return false }
      record()
      hide()
      previousApp.activate()
      Task {
        try? await Task.sleep(for: .milliseconds(120))
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == previousApp.processIdentifier
        else { return }
        for down in [true, false] {
          let event = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: down)
          event?.flags = .maskCommand
          event?.postToPid(previousApp.processIdentifier)
        }
      }
    case .open(let url) where url.isFileURL && url.pathExtension.lowercased() == "app":
      record()
      hide()
      openApplication(url) { [weak self] error in
        guard let self, let error else { return }
        navigator.actionProblem = error.localizedDescription
        if !isOpen { show(listen: false) }
      }
    case .open(let url):
      var handoff = commandHandoff
      if handoff == nil, let result, let permission = result.row.permission, permission.pane == url,
        navigator.results.contains(result)
      {
        handoff = .permission(permission)
      }
      if let handoff { hide(for: handoff) }
      if url == Permission.accessibility.pane, model.extensions.permissions.status(.accessibility) != .granted
      {
        model.extensions.permissions.prepareAccessibility()
      }
      guard openURL(url) else {
        if handoff != nil { show(listen: false) }
        navigator.actionProblem = "Could not open \(url.absoluteString)"
        return false
      }
      record()
      if handoff == nil { hide() }
    }
    return true
  }
  /// Writes a copy or paste action's content: its text, or a kept image resolved from its ID now. False, with
  /// the reason shown, when the image is gone.
  func writePasteboard(_ kind: RowAction.Kind, to pasteboard: NSPasteboard = .general) -> Bool {
    switch kind {
    case .copy(let text, let concealed), .paste(let text, let concealed):
      Pasteboard.write(text, concealed: concealed, to: pasteboard)
    case .clip(let id, _):
      guard model.clipboard?.write(id) == true else {
        navigator.actionProblem = "This image is no longer in the clipboard history"
        return false
      }
    default: return false
    }
    return true
  }
  /// Quitting: the microphone closes, then the services stop.
  func finish() async {
    await input.finish()
    await model.finish()
  }
  func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
    client is FocusReportingField ? searchFieldEditor : nil
  }

  func windowDidResignKey(_ notification: Notification) {
    // A consent dialog may borrow focus and leave the panel in place.
    if input.voice?.requestingPermission != true, !navigator.requestingPermission { hide() }
  }
  func windowDidChangeOcclusionState(_ notification: Notification) {
    guard panel.occlusionState.contains(.visible), let started = visibleStarted else { return }
    visibleStarted = nil
    NSLog(
      "Wicket hotkey to visible: %.2f ms", (ProcessInfo.processInfo.systemUptime - started) * 1000)
  }
}

/// Every pasteboard write of Wicket's text: its copy and paste actions, and a report's Copy.
@MainActor enum Pasteboard {
  nonisolated static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

  static func write(_ text: String, concealed: Bool = false, to pasteboard: NSPasteboard = .general) {
    if concealed {
      let item = NSPasteboardItem()
      item.setString(text, forType: .string)
      item.setData(Data(), forType: concealedType)
      pasteboard.prepareForNewContents(with: .currentHostOnly)
      pasteboard.writeObjects([item])
    } else {
      pasteboard.clearContents()
      pasteboard.setString(text, forType: .string)
    }
  }
}
