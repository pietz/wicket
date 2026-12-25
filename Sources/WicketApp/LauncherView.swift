import AppKit
import SwiftUI

/// An AppKit text field, so input methods, paste and editing shortcuts work: the input and each
/// field slot. `focused` says whether the model wants it to have the keys; it takes them when that
/// turns true, and reports a click into it through `onFocus`.
struct SearchField: NSViewRepresentable {
  let text: String
  /// An edit of the field by typing, paste or an input method's commit.
  let edit: (InputEdit) -> Void
  let placeholder: String
  var size: CGFloat = 21
  /// Room the field may draw into before, above and below its frame, never after it: AppKit puts the
  /// field editor a few points left of and above the field while editing, so clipping at the frame cut
  /// the first letter. Zero clips at the frame.
  var bleed: CGFloat = 0
  var focused = false
  var canTakeFocus: () -> Bool = { true }
  var editable = true
  var onFocus: () -> Void = {}
  var onBlur: (() -> Void)?
  var accessibilityName: String? = nil
  var preservesEditing = false
  var replacement = 0
  var register: (NSTextField) -> Void = { _ in }
  func makeCoordinator() -> Coordinator { Coordinator(text: text, edit: edit) }
  func makeNSView(context: Context) -> FocusReportingField {
    let field = FocusReportingField(string: "")
    field.isBordered = false
    field.drawsBackground = false
    field.font = .systemFont(ofSize: size)
    field.textColor = .textColor
    field.focusRingType = .none
    field.usesSingleLineMode = true
    field.lineBreakMode = .byClipping
    field.cell?.isScrollable = true
    // Since macOS 14 views draw outside their bounds by default; text longer than the field must not.
    field.bleed = bleed
    field.delegate = context.coordinator
    context.coordinator.field = field
    register(field)
    return field
  }
  /// Exactly the width it is given: the layout sizes fields from their text, never the reverse, and
  /// AppKit's intrinsic width would let long text push the field past the slots. Always its own height:
  /// a text field draws its text at the top, so a taller frame would lift the text above the centre.
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: FocusReportingField, context: Context) -> CGSize? {
    guard let width = proposal.width else { return nil }
    return CGSize(width: width, height: nsView.intrinsicContentSize.height)
  }
  func updateNSView(_ field: FocusReportingField, context: Context) {
    context.coordinator.text = text
    context.coordinator.edit = edit
    context.coordinator.onBlur = onBlur
    field.onFocus = onFocus
    if field.isEditable != editable {
      if !editable { field.abortEditing() }
      field.isEditable = editable
    }
    // Inside the glass the field inherits a vibrant appearance, whose secondary colours (placeholder,
    // selection) are opaque greys meant for vibrant blending, which the field opts out of.
    let scheme: NSAppearance.Name = context.environment.colorScheme == .dark ? .darkAqua : .aqua
    if field.appearance?.name != scheme { field.appearance = NSAppearance(named: scheme) }
    if field.font?.pointSize != size { field.font = .systemFont(ofSize: size) }
    field.placeholderString = placeholder
    field.setAccessibilityLabel(accessibilityName ?? placeholder)
    let replaced = context.coordinator.replacement != replacement
    if !preservesEditing || !focused || field.currentEditor() == nil || replaced {
      context.coordinator.write(text, to: field)
    }
    context.coordinator.replacement = replacement
    field.canTakeFocus = canTakeFocus
    field.wantsFocus = focused
    if replaced, focused { field.takeFocus() }
  }
  static func updateText(_ text: String, in field: NSTextField) {
    guard field.stringValue != text else { return }
    field.stringValue = text
    // AppKit selects the whole replacement. Typing after dictation should append at the caret.
    moveCaretToEnd(of: field)
  }
  static func moveCaretToEnd(of field: NSTextField) {
    guard let editor = field.currentEditor() as? NSTextView else { return }
    let end = NSRange(location: field.stringValue.utf16.count, length: 0)
    editor.setSelectedRange(end)
    editor.scrollRangeToVisible(end)
  }
  final class Editor: NSTextView {
    override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
      if let text = pasteboard.string(forType: .string) {
        let line = text.singleLineInput
        // Single-line mode would turn each separator into its own space before the edit is reported.
        if line != text {
          // Its own undo step, as a plain paste is: else Undo also takes the typing before it.
          breakUndoCoalescing()
          insertText(line, replacementRange: NSRange(location: NSNotFound, length: 0))
          breakUndoCoalescing()
          return true
        }
      }
      return super.readSelection(from: pasteboard, type: type)
    }
  }
  @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
    /// What the model shows, which an edit is made on.
    var text: String
    var edit: (InputEdit) -> Void
    var onBlur: (() -> Void)?
    var replacement = 0
    /// A write that waits for an input method's composition: the field's text without the marked part
    /// and where that part is in it, and what the field was to show.
    private var held: (from: String, marked: Int, to: String)?
    weak var field: NSTextField?
    /// The lowest UTF-16 offset that the field's edits changed since the last one reported. A composition
    /// edits the field without reporting it, from where it replaced the selection, and its commit then
    /// reports only its own end (the caret); the old text alone cannot tell where the replacement began
    /// when it starts with what it replaced (`か` → `かな`).
    private var changedFrom: Int?
    init(text: String, edit: @escaping (InputEdit) -> Void) {
      self.text = text
      self.edit = edit
      super.init()
      NotificationCenter.default.addObserver(
        self, selector: #selector(edited), name: NSTextStorage.didProcessEditingNotification, object: nil)
    }
    /// One field editor serves every field of the panel; only edits of this field's text count.
    @objc private func edited(_ notification: Notification) {
      guard let storage = notification.object as? NSTextStorage,
        storage.editedMask.contains(.editedCharacters),
        let editor = field?.currentEditor() as? NSTextView, editor.textStorage === storage
      else { return }
      changedFrom = min(changedFrom ?? .max, storage.editedRange.location)
    }
    /// Writing the field while an input method composes would commit the composition after the old text,
    /// so the write waits for the commit (`controlTextDidChange`), and the composition goes after the
    /// new text instead, as typing during a screen switch does.
    func write(_ text: String, to field: NSTextField) {
      if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() {
        let marked = editor.markedRange()
        let from = (editor.string as NSString).replacingCharacters(in: marked, with: "")
        held = from == text ? nil : (from, marked.location, text)
        return
      }
      held = nil
      SearchField.updateText(text, in: field)
      changedFrom = nil
    }
    func controlTextDidEndEditing(_ notification: Notification) {
      // Let AppKit finish transferring the shared editor before a save can redraw the page.
      guard let onBlur else { return }
      DispatchQueue.main.async { [weak self] in
        guard self?.field?.currentEditor() == nil else { return }
        onBlur()
      }
    }
    func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else { return }
      // Only the committed value belongs to the model.
      guard (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
      let value = field.stringValue
      let from = changedFrom
      defer {
        held = nil
        changedFrom = nil
      }
      if let held {
        // Only what the composition committed, found where it was composed: before the held text's
        // remainder, which is the field's old text, not the model's.
        let end = value.utf16.count - (held.from.utf16.count - held.marked)
        let committed = InputEdit(value, from: held.from, endingAt: end).inserted
        return edit(InputEdit(text: held.to + committed, base: held.to, inserted: committed))
      }
      let caret = (field.currentEditor() as? NSTextView)?.selectedRange().location
      edit(InputEdit(value, from: text, startingBy: from, endingAt: caret))
    }
  }
}

/// Says when it takes the keys, whether by a click or by the model.
final class FocusReportingField: NSTextField {
  var onFocus: () -> Void = {}
  var canTakeFocus: () -> Bool = { true }
  var wantsFocus = false {
    didSet {
      // Only a change takes the keys, so a button that Tab reached keeps them on later updates.
      if wantsFocus && !oldValue { takeFocus() }
    }
  }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    // A form can set focus before SwiftUI mounts its fields without updating them again afterward.
    if wantsFocus { takeFocus() }
  }
  fileprivate func takeFocus() {
    guard canTakeFocus(), let window, currentEditor() == nil, window.makeFirstResponder(self) else { return }
    SearchField.moveCaretToEnd(of: self)
  }
  /// Inside the glass AppKit composites the field with plus-lighter, which bleeds its text into the
  /// backdrop and makes it look bold and smeared; SwiftUI text beside it stays crisp. `SearchField`
  /// gives it the matching non-vibrant appearance.
  override var allowsVibrancy: Bool { false }
  /// Clips at the trailing edge only, with this much room on the other sides (`SearchField.bleed`).
  /// `clipsToBounds` has no insets, so a mask layer does it.
  var bleed: CGFloat = 0 {
    didSet {
      clipsToBounds = bleed == 0
      wantsLayer = true
      layer?.mask = bleed == 0 ? nil : CALayer()
      layer?.mask?.backgroundColor = NSColor.black.cgColor
      updateMask()
    }
  }
  override func setFrameSize(_ size: NSSize) {
    let widthChanged = size.width != frame.width
    super.setFrameSize(size)
    updateMask()
    // AppKit resets the horizontal scroll offset when the slots change the width of the input.
    if widthChanged, let editor = currentEditor() as? NSTextView {
      let selection = editor.selectedRange()
      if selection.length == 0 { editor.scrollRangeToVisible(selection) }
    }
  }
  private func updateMask() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer?.mask?.frame = CGRect(
      x: -bleed, y: -bleed, width: bounds.width + bleed, height: bounds.height + 2 * bleed)
    CATransaction.commit()
  }
  override func becomeFirstResponder() -> Bool {
    guard super.becomeFirstResponder() else { return false }
    if let editor = currentEditor() as? NSTextView, let container = editor.textContainer {
      // AppKit caps the line at 40,000 points. Use TextKit's default large container size so
      // the last words of a long transcript are still laid out.
      editor.maxSize.width = 10_000_000
      container.size.width = 10_000_000
    }
    onFocus()
    return true
  }
}

/// The input followed directly by its field slots, like `Caffeinate [hours] [minutes]`: the input is
/// as wide as its text up to the room the slots leave, so the slots sit where the eyes are and stay
/// fully visible; past that the input scrolls. Without slots the input takes the whole width. The
/// input's start never moves.
struct InputBar: Layout {
  var spacing: CGFloat = 6
  /// Scrolled text stops this far before the slots, the room text that fits keeps for its caret.
  var scrollGap: CGFloat = 8
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
    return CGSize(
      width: proposal.width ?? sizes.reduce(0) { $0 + $1.width + spacing },
      height: proposal.height ?? sizes.map(\.height).max() ?? 0)
  }
  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard let input = subviews.first else { return }
    let slots = subviews.dropFirst().map { $0.sizeThatFits(.unspecified) }
    let room = bounds.width - slots.reduce(0) { $0 + spacing + $1.width }
    let natural = input.sizeThatFits(.unspecified).width
    let width = slots.isEmpty ? bounds.width : max(0, min(natural, room))
    // Text longer than the room is clipped a little before the first slot, not at its edge; the slots
    // stay where they are.
    input.place(
      at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
      proposal: ProposedViewSize(
        width: !slots.isEmpty && natural > room ? max(0, room - scrollGap) : width, height: bounds.height))
    var x = bounds.minX + width
    for (slot, size) in zip(subviews.dropFirst(), slots) {
      x += spacing
      slot.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(size))
      x += size.width
    }
  }
}

/// The panel's content: the input and its slots, then the card with the screen shown. It draws the
/// presentation the panel committed (`PaletteController.presentation`), reads what is typed and filled in
/// as it is, and sends what the user does to the panel (`PaletteController`) or the navigator.
struct LauncherView: View {
  // SwiftUI can finish a deferred update after AppKit has released the panel's controller.
  private weak var panel: PaletteController?
  private let drawsGlass: Bool
  private let model: LauncherModel
  private let input: PanelInput
  private let recorder: ShortcutRecorder
  private let renderer: NativePageRenderer
  private var navigator: Navigator { model.navigator }
  /// What the screens show, as committed.
  private var shown: PalettePresentation { panel?.presentation ?? PalettePresentation() }
  /// The agent's screen, nil while another one shows.
  private var agent: AgentPresentation? { shown.agent }
  private var textSize: Configuration.TextSize { model.configuration.textSize }
  private var frozenTurnElapsed: TimeInterval? { panel?.frozenTurnElapsed }
  init(panel: PaletteController, drawsGlass: Bool) {
    self.panel = panel
    self.drawsGlass = drawsGlass
    model = panel.model
    input = panel.input
    recorder = panel.recorder
    renderer = panel.renderer
  }
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast
  var body: some View {
    if panel != nil {
      content
        .onChange(of: scheme) { panel?.appearanceChanged() }
        .onChange(of: contrast) { panel?.appearanceChanged() }
    }
  }
  private var content: some View {
    let opacity = shown.surfaceStyle?.opacity ?? model.configuration.opacity
    return VStack(spacing: PaletteLayout.gap) {
      if !shown.hidesSearch {
        GlassSurface(radius: PaletteLayout.searchRadius, opacity: opacity, drawsGlass: drawsGlass) {
          pill
        }.frame(height: PaletteLayout.search)
      }
      if shown.showsCard {
        GlassSurface(radius: PaletteLayout.cardRadius, opacity: opacity, drawsGlass: drawsGlass) {
          card
        }.frame(height: cardHeight)
      }
    }
    .padding(PaletteLayout.margin)

    // The host can briefly be taller than its new content. Never centre the input in it.
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }
  private var pill: some View {
    HStack(spacing: 12) {
      if shown.actionsTitle == nil {
        Image(systemName: agent != nil ? "sparkles" : "magnifyingglass").font(
          .system(size: 19, weight: .medium)
        ).foregroundStyle(.secondary).frame(width: 24)
      }
      InputBar {
        inputField
        ForEach(navigator.fieldSlots, id: \.name) { fieldSlot($0) }
      }
      .frame(height: 30)
      // The free space after the slots belongs to the input.
      .contentShape(Rectangle())
      .onTapGesture { navigator.focusedField = nil }
      // Keep the same native editor for paste, input methods and typing out of the menu.
      .opacity(shown.actionsTitle == nil ? 1 : 0)
      .overlay {
        if let title = shown.actionsTitle { actionsHeader(title) }
      }
      if shown.actionsTitle == nil, let status = input.bluetoothHint ?? shown.pillStatus {
        Text(status).font(.system(size: 12)).foregroundStyle(.secondary)
          .lineLimit(1).frame(maxWidth: PaletteLayout.width / 2, alignment: .trailing).fixedSize()
          .help(status)
      }
      if input.offersVoice && (shown.actionsTitle == nil || input.speaking) {
        Button {
          input.toggle()
        } label: {
          Image(systemName: input.voice?.state == .listening ? "mic.fill" : "mic")
            .font(.system(size: 18)).foregroundStyle(
              input.speaking ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
        }.buttonStyle(.plain)
          .help(input.speaking ? "Stop listening" : "Start listening")
          .accessibilityLabel(input.speaking ? "Stop listening" : "Start listening")
      }
    }
    .padding(.horizontal, 18).frame(height: PaletteLayout.search)
  }
  private func actionsHeader(_ title: String) -> some View {
    HStack(spacing: 10) {
      Group {
        if let source = shown.actionsSource {
          icon(source, tiled: true)
        } else {
          Image(systemName: "lock.shield").foregroundStyle(.secondary)
        }
      }.frame(width: 26, height: 26).accessibilityHidden(true)
      Text(title).lineLimit(1).help(title)
      Image(systemName: "chevron.right").font(.system(size: 14, weight: .medium))
        .foregroundStyle(.secondary).accessibilityHidden(true)
      Text("Actions").foregroundStyle(.secondary).fixedSize()
      Spacer(minLength: 0)
      Button {
        _ = navigator.escape()
      } label: {
        HStack(spacing: 5) {
          Text("esc").padding(.horizontal, 5).padding(.vertical, 2)
            .background(.primary.opacity(0.09), in: .rect(cornerRadius: 5))
          Text("Back")
        }
        .font(.system(size: 12)).foregroundStyle(.secondary)
      }
      .buttonStyle(.plain).fixedSize().accessibilityLabel("Back").help("Back (Escape)")
    }
    .font(.system(size: 20))
  }

  private var card: some View {
    VStack(spacing: 0) {
      // The action panel lists over a conversation or page, which stay as they were, hidden, for Escape.
      let actions = shown.actionsTitle != nil
      let hasPageContent = agent != nil || shown.problem != nil || shown.page != nil || shown.preview != nil
      ZStack(alignment: .top) {
        if hasPageContent {
          pageContent.opacity(actions ? 0 : 1).allowsHitTesting(!actions).accessibilityHidden(actions)
        }
        if actions || !hasPageContent {
          VStack(spacing: 0) {
            if shown.collectionChoice != nil { extensionHeader }
            list
          }
        }
      }
      .frame(height: actions ? PaletteLayout.listHeight(shown) : nil, alignment: .top).clipped()
      if shown.waitingForAnswer, let agent {
        waitingFooter(agent)
      } else if shown.showsFooter {
        Divider()
        HStack(spacing: 12) {
          footerItems
        }
        .font(.system(size: 12)).foregroundStyle(.secondary)
        .padding(.horizontal, 20).frame(height: PaletteLayout.footer - 1)
      }
    }
    .frame(height: cardHeight)
    // The running status stays readable with the actions panel or a detail over the turn.
    .overlay(alignment: .top) {
      if panel?.isShown == true, let agent, agent.busy, agent.permission == nil {
        Color.clear.frame(height: 1).padding(.top, 8)
          .accessibilityRepresentation {
            Text(agent.status).accessibilityAddTraits(.updatesFrequently)
          }
          .allowsHitTesting(false)
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: PaletteLayout.cardRadius, style: .continuous))
  }

  private var cancelButton: some View {
    Button {
      navigator.cancelTurn()
    } label: {
      HStack(spacing: 8) {
        Text("Cancel")
        Text("⌘.").foregroundStyle(.secondary)
      }
      .padding(.horizontal, 9).frame(height: PaletteLayout.cancelHeight)
      .background(.primary.opacity(0.08), in: .rect(cornerRadius: 7))
    }
    .buttonStyle(.plain)
  }

  private var turnOrb: some View {
    TurnOrb(visible: panel?.isShown == true, elapsed: frozenTurnElapsed)
  }

  private func waitingFooter(_ agent: AgentPresentation) -> some View {
    HStack(spacing: 9) {
      if shown.showsTurnOrb { turnOrb }
      if let status = shown.voiceStatus ?? (agent.footer.isEmpty ? nil : agent.footer) {
        Text(status).lineLimit(1)
      } else if let start = agent.turnStartedAt {
        elapsedTimer(from: start)
      }
      Spacer()
      cancelButton
      Text("esc Back")
    }
    .font(.system(size: 12, weight: .medium))
    .padding(.horizontal, 20).padding(.top, PaletteLayout.waitingGap).padding(
      .bottom, PaletteLayout.waitingBottom)
  }

  @ViewBuilder private var footerItems: some View {
    let status =
      shown.voiceStatus
      ?? (agent.map { $0.footer }
        ?? (shown.footerMessage ?? (shown.collection?.isGrid == true ? recordingPrompt : nil)
          ?? (shown.page == nil ? shown.gridTitle ?? shown.viewTitle ?? shown.commandName ?? "Wicket" : "")))
    // A running turn's elapsed time takes the status's place, which says how the turn ended once it has.
    if panel?.isShown == true, let start = agent?.turnStartedAt {
      HStack(spacing: 9) {
        if shown.showsTurnOrb { turnOrb }
        if status.isEmpty {
          elapsedTimer(from: start)
        } else {
          Text(status).lineLimit(1).help(status)
        }
      }
    } else {
      Text(status).lineLimit(1).help(
        shown.voiceStatus ?? agent.map { $0.footer } ?? shown.footerMessage ?? "")
    }
    Spacer()
    if recorder.isRecording {
      Text("Esc Cancel")
    } else if let confirmation = shown.page?.confirmation {
      let allowSelected = shown.selectedTarget == ConfirmationContent.target(true) && shown.returnLabel != nil
      if shown.selectedTarget == ConfirmationContent.target(false), shown.returnLabel != nil {
        Text("↩ / Esc " + confirmation.decline)
      } else {
        if let label = shown.returnLabel {
          Text((shown.permissionPending && allowSelected ? "↩ / ⌘↩ " : "↩ ") + label)
        }
        Text("Esc " + confirmation.decline)
      }
      if shown.permissionPending, !allowSelected { Text("⌘↩ " + confirmation.allow) }
    } else if shown.actionsTitle != nil {
      if agent?.busy == true, !shown.inDetail { cancelButton }
    } else if let agent {
      if let action = shown.selected?.row.actions.first {
        if shown.inlinePageReturn == nil { Text("↩ " + action.label) }
      } else if !agent.busy {
        Text(agent.question.isEmpty ? "↩ Ask" : "↩ Follow up")
      }
      if shown.offersActions { Text("⌘K Actions") }
      if agent.busy, !shown.inDetail { cancelButton }
      if agent.busy || shown.inDetail || shown.returnsOnEscape {
        Text("esc Back")
      } else {
        Text(agent.question.isEmpty ? "Esc Discard" : "Esc End conversation")
      }
    } else {
      let ask = shown.askingAbout.map { "Ask about \($0)" } ?? "Ask agent"
      if shown.returnAsksAgent {
        Text("↩ " + ask).lineLimit(1)
      } else if let label = shown.returnLabel, shown.inlineReturnLabel == nil, shown.inlinePageReturn == nil {
        Text("↩ " + label).lineLimit(1)
      }
      if shown.offersActions, !shown.showsActionsShortcutInHeader { Text("⌘K Actions").lineLimit(1) }
      // The one hint that may grow with a name: it gives way first.
      if shown.agentConnected, !shown.returnAsksAgent,
        !(shown.command == nil && shown.rows.count <= shown.sizedRows
          && shown.rows.contains { $0.provider == "agent" })
      {
        Text("⌘↩ " + ask).lineLimit(1).layoutPriority(-1)
      }
      Text(shown.command == nil ? "esc Close" : "esc Back")
    }
  }

  @ViewBuilder private func elapsedTimer(from start: Date) -> some View {
    if let frozenTurnElapsed {
      elapsedLabel(frozenTurnElapsed)
    } else {
      TimelineView(.periodic(from: start, by: 1)) {
        elapsedLabel($0.date.timeIntervalSince(start))
      }
    }
  }

  private func elapsedLabel(_ elapsed: TimeInterval) -> some View {
    Text(AgentTurnTiming.formatElapsed(elapsed))
      .monospacedDigit().foregroundStyle(.secondary)
  }
  /// The main input, sized by a hidden copy of its text (or placeholder) so the slots can follow it; the
  /// field itself never sizes itself. The first 200 characters are enough to fill any width.
  private var inputField: some View {
    // The action panel's field is empty and says what the panel is for; typing returns to the input.
    let text = shown.actionsTitle == nil && !shown.permissionPending ? navigator.input : ""
    let placeholder =
      shown.actionsTitle.map { "Actions for \($0)" }
      ?? (agent.map {
        if shown.permissionPending { return "Waiting for permission…" }
        return $0.question.isEmpty
          ? shown.askingAbout.map { "Ask about \($0)…" } ?? "Ask \(shown.askingName)…"
          : "Ask a follow-up…"
      } ?? (shown.commandPlaceholder ?? shown.searchPlaceholder))
    return Text(text.isEmpty ? placeholder : String(text.prefix(200)))
      .font(.system(size: 21)).lineLimit(1).hidden()
      .padding(.trailing, 8)  // Room for the caret and the field's own inset.
      .frame(minWidth: 0, maxWidth: .infinity, minHeight: 30, maxHeight: 30, alignment: .leading)
      .overlay {
        SearchField(
          text: text, edit: { input.edit($0) }, placeholder: placeholder, bleed: 6,
          focused: !shown.permissionPending && navigator.focusedField == nil && shown.focusedPageField == nil,
          // Check at the native focus request so opening can reuse the prepared layout.
          canTakeFocus: { [weak panel] in panel?.isShown == true },
          editable: !shown.permissionPending,
          onFocus: { if navigator.focusedField != nil { navigator.focusedField = nil } },
          // The native panel, weakly: the controller owns this view, so capturing it would keep both alive.
          register: { [weak native = panel?.panel] in native?.field = $0 })
      }
  }
  /// A declared field's slot after the input's text: as wide as its own text within fixed bounds.
  /// Fixed sizes, like the input.
  private func fieldSlot(_ field: Field) -> some View {
    let label = field.placeholder ?? field.name
    let value = navigator.fieldValues[field.name]?.singleLineInput ?? ""
    return Text(value.isEmpty ? label : value).font(.system(size: 15)).lineLimit(1).hidden()
      .padding(.trailing, 4)  // Room for the caret.
      .frame(minWidth: 24, maxWidth: 150).fixedSize()
      .overlay {
        SearchField(
          text: value, edit: { input.edit(field: field.name, to: $0.text) }, placeholder: label,
          size: 15, focused: navigator.focusedField == field.name,
          onFocus: {
            if navigator.focusedField != field.name { navigator.focusedField = field.name }
          })
      }
      .padding(.horizontal, 9).frame(height: 28)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Ink.surface))
  }
  /// The native list: search results, a command's items, or the action panel's actions.
  private var list: some View {
    let turn = shown.actionsTitle == nil ? "list:" + shown.pageTurn : ""
    return ScrollViewReader { proxy in
      ResultList(
        turn: turn, ids: shown.rows.map(\.id), selection: shown.selection, collection: shown.collection,
        refreshed: shown.refreshed, renderer: renderer, proxy: proxy
      ) {
        LazyVStack(spacing: shown.collection?.isGrid == true ? PaletteLayout.gridSpacing : 2) {
          if shown.rows.isEmpty {
            Text(shown.showsBusy ? "Running…" : shown.waitingForRows ? " " : "No results")
              .foregroundStyle(.secondary).frame(height: PaletteLayout.header)
          }
          if let collection = shown.collection {
            // Lines are built later, as they scroll in: from these rows, never newer ones they do not fit.
            let rows = shown.rows
            ForEach(collection.lines) {
              collectionLine($0, rows: rows[$0.rows], grid: collection.isGrid)
            }
          } else {
            ForEach(shown.rows) { result in resultRow(result) }
          }
        }
      }
      .frame(height: PaletteLayout.listHeight(shown))
    }
  }
  private func collectionLine(
    _ line: CollectionLayout.Line, rows: ArraySlice<Result>, grid: Bool
  ) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      if let heading = line.heading {
        Text(heading).font(.system(size: 12 * textSize.scale, weight: .semibold)).foregroundStyle(.secondary)
          .lineLimit(1).padding(.horizontal, 10)
          .frame(height: PaletteLayout.sectionHeading).accessibilityAddTraits(.isHeader)
      }
      HStack(spacing: PaletteLayout.gridSpacing) {
        ForEach(rows) { result in
          if grid { gridCell(result) } else { resultRow(result) }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
  /// An item as its icon alone: the footer, a tooltip and VoiceOver say its title.
  private func gridCell(_ result: Result) -> some View {
    let selected = result.id == shown.selection
    let shape = RoundedRectangle(cornerRadius: PaletteLayout.rowRadius, style: .continuous)
    return icon(result, tiled: false, size: 26 * textSize.scale)
      .frame(width: 30 * textSize.scale, height: 30 * textSize.scale)
      .frame(width: PaletteLayout.gridCell, height: PaletteLayout.gridCell)
      .background { if selected { shape.fill(Ink.selection) } }
      // Icons bring their own colors, which a fill alone can disappear behind.
      .overlay { if selected { shape.strokeBorder(Color.accentColor, lineWidth: 2) } }
      .contentShape(Rectangle())
      .onTapGesture(count: 2) { navigator.runRow(result) }
      .onTapGesture { if navigator.click(result.id) { navigator.runRow(result) } }
      .contextMenu { ActionMenu(navigator: navigator, result: result) }
      .help(result.row.title)
      .accessibilityElement(children: .ignore).accessibilityLabel(result.row.title)
      .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
      .accessibilityAction { navigator.runRow(result) }
  }
  private var pageContent: some View {
    let conversation = agent.flatMap { $0.question.isEmpty ? nil : $0 }
    let showsExtension = agent == nil && (shown.problem != nil || shown.page != nil)
    let showsFullPage =
      conversation.map { shown.permissionPending || $0.problem == nil && !$0.working }
      ?? (showsExtension && shown.problem == nil)
    let splitHeight = shown.preview.map { _ in PaletteLayout.listHeight(shown) }
    let pageHeight = splitHeight ?? (showsFullPage ? renderer.height : 0)
    return VStack(spacing: 0) {
      if splitHeight != nil, shown.collectionChoice != nil { extensionHeader }
      pageColumns(conversation, showsExtension: showsExtension, split: splitHeight, pageHeight: pageHeight)
    }
  }
  private func pageColumns(
    _ conversation: AgentPresentation?, showsExtension: Bool, split splitHeight: CGFloat?, pageHeight: CGFloat
  ) -> some View {
    HStack(spacing: 0) {
      if splitHeight != nil {
        list.frame(width: PaletteLayout.splitList)
        Divider()
      }
      VStack(spacing: 0) {
        if showsExtension, shown.page?.confirmation == nil { extensionContent }
        if agent?.question.isEmpty == true { agentDraft }
        ScrollView {
          VStack(spacing: 0) {
            if let conversation { conversationContent(conversation) }
            if pageHeight > 0 {
              NativePageView(renderer: renderer).frame(height: pageHeight)
                .environment(\.pageReturnTarget, recorder.isRecording ? nil : shown.inlinePageReturn)
            }
          }
        }
        .frame(height: conversation == nil ? pageHeight : nil)
      }
    }
    .frame(height: splitHeight)
  }
  /// One row of the native list. A page draws its own rows in the same metrics.
  private func resultRow(_ result: Result) -> some View {
    let prominent = result.row.prominent == true && result.id == shown.rows.first?.id
    let selected = result.id == shown.selection
    let menu = shown.actionsTitle != nil
    let action =
      selected && !recorder.isRecording ? (menu ? shown.returnLabel : shown.inlineReturnLabel) : nil
    return HStack(spacing: 0) {
      resultContent(result, prominent: prominent, selected: selected, action: action)
        .padding(.horizontal, 10)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { navigator.runRow(result) }
        .onTapGesture { if navigator.click(result.id) { navigator.runRow(result) } }
      if let label = action {
        Button {
          navigator.runRow(result)
        } label: {
          HStack(spacing: 6) {
            if !menu { Text(label).lineLimit(1) }
            Image(systemName: "return").imageScale(menu ? .medium : .small)
          }
          .font(.system(size: 12 * textSize.scale, weight: .medium))
          .foregroundStyle(menu ? Color.secondary : Color.primary)
          .padding(.horizontal, 9).padding(.vertical, 4)
          .background(.primary.opacity(0.09), in: .rect(cornerRadius: 7))
          .padding(.trailing, 10).frame(maxHeight: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(.plain).fixedSize(horizontal: true, vertical: false).accessibilityLabel(label).help(
          label)
      }
    }
    .frame(
      height: prominent ? textSize.rowHeight + 20 : textSize.rowHeight
    )
    .background {
      if selected {
        RoundedRectangle(cornerRadius: PaletteLayout.rowRadius, style: .continuous).fill(Ink.selection)
      }
    }
    .contentShape(Rectangle()).id(result.id)
    .contextMenu {
      ActionMenu(navigator: navigator, result: result)
    }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(
      selected ? [.isSelected, .isButton] : .isButton)
  }

  private func resultContent(_ result: Result, prominent: Bool, selected: Bool, action: String?) -> some View
  {
    let root = shown.command == nil && shown.actionsTitle == nil && shown.agent == nil
    return HStack(spacing: 10) {
      icon(result, tiled: root).frame(width: 26, height: 26)
      if prominent {
        VStack(alignment: .leading, spacing: 1) {
          Text(result.row.title).font(
            .system(size: 25 * textSize.scale, weight: .semibold).monospacedDigit()
          )
          .minimumScaleFactor(0.7)
          AnswerCaption(row: result.row, scale: textSize.scale)
        }.lineLimit(1)
      } else if result.row.permission == .accessibility, let subtitle = result.row.subtitle {
        VStack(alignment: .leading, spacing: 0) {
          Text(result.row.title)
          Text(subtitle).foregroundStyle(.secondary)
        }
        .font(.system(size: 14 * textSize.scale)).lineLimit(1)
      } else {
        let title = Text(result.row.title).font(
          .system(size: textSize.points, weight: selected ? .medium : .regular)
        )
        .lineLimit(1)
        .foregroundStyle(
          (result.row.tone ?? result.row.actions.first?.tone) == .destructive
            ? Ink.destructive : Ink.primary
        )
        .layoutPriority(1)
        if let subtitle = result.row.subtitle, subtitle != action, result.provider != "apps" {
          if shown.preview != nil {
            VStack(alignment: .leading, spacing: 0) {
              title
              Text(subtitle).font(.system(size: 12 * textSize.scale)).foregroundStyle(.secondary)
                .lineLimit(1)
            }
          } else {
            title
            Text(subtitle).font(.system(size: 13 * textSize.scale)).foregroundStyle(.secondary)
              .lineLimit(1)
          }
        } else {
          title
        }
      }
      Spacer(minLength: 8)
      if result.provider == "apps", let subtitle = result.row.subtitle,
        action == nil
      {
        Text(subtitle).font(.system(size: 13 * textSize.scale)).foregroundStyle(.secondary)
          .lineLimit(1)
      }
      if recorder.target != nil, recorder.target == navigator.hotkeyTarget(of: result) {
        Text(recordingPrompt ?? "")
          .font(.system(size: 13 * textSize.scale)).foregroundStyle(.secondary).lineLimit(1)
      } else if let hotkey = navigator.hotkey(of: result) {
        Text(hotkey.symbols).font(.system(size: 13 * textSize.scale)).foregroundStyle(.tertiary)
          .lineLimit(1)
      }
      if case .showTurn(let activity) = result.row.actions.first?.kind {
        activityStatus(activity)
      }
      if let status = result.row.status {
        Text(status).font(.system(size: 13 * textSize.scale))
          .foregroundStyle(.secondary).fixedSize()
      }
      if result.provider == "settings", Page.discloses(result.row), action == nil {
        Image(systemName: "chevron.right").font(.system(size: 10 * textSize.scale, weight: .semibold))
          .foregroundStyle(.secondary).accessibilityHidden(true)
      }
    }
  }

  private var recordingPrompt: String? {
    guard recorder.target != nil else { return nil }
    return recorder.rejected
      ? "Add ⌘, ⌃ or ⌥ · Esc cancels" : "Press a shortcut · ⌫ removes · Esc cancels"
  }

  private func activityStatus(_ activity: AgentActivity) -> some View {
    HStack(spacing: 7) {
      switch activity {
      case .running(let start):
        turnOrb
        if let start {
          HStack(spacing: 0) {
            Text("Running · ")
            elapsedTimer(from: start)
          }
        } else {
          Text("Cancelling…")
        }
      case .permission:
        Image(systemName: "lock.fill").foregroundStyle(.orange).imageScale(.small)
        Text("Needs permission")
      case .ready:
        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        Text("Answer ready")
      case .failed:
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        Text("Failed")
      }
    }
    .font(.system(size: 13 * textSize.scale)).foregroundStyle(.secondary).fixedSize()
  }

  private var cardHeight: CGFloat {
    PaletteLayout.cardHeight(shown, answer: renderer.height, cap: renderer.cap)
  }
  /// A page's header, or a collection's with its choice field: its items keep their actions in ⌘K.
  private var extensionHeader: some View {
    HStack(spacing: 8) {
      if let id = shown.command, let command = navigator.extensions.commands[id] {
        ExtensionIcon(value: nil, command: command, host: navigator.extensions, tiled: true)
          .frame(width: 26, height: 26)
      }
      Text(shown.viewTitle ?? shown.commandName ?? "Extension")
        .font(.system(size: textSize.points, weight: .semibold))
        .lineLimit(1)
      Spacer()
      if let choice = shown.collectionChoice ?? shown.page?.headerChoice, shown.problem == nil {
        if choice.label.caseInsensitiveCompare(choice.name) != .orderedSame {
          Text(choice.label).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
        }
        PageControl(control: choice).environment(\.page, headerContext)
          .padding(3).background {
            if shown.selectedTarget == choice.id { RoundedRectangle(cornerRadius: 8).fill(Ink.selection) }
          }
      }
      if shown.showsBusy { ProgressView().controlSize(.small) }
      if let error = shown.problem {
        Button("Copy") { Pasteboard.write(error) }
        if shown.agentConnected { Button("Ask agent") { navigator.send(error) } }
      } else if shown.page != nil, shown.viewActions.count == 1, !shown.hasInlineViewLink,
        let action = shown.viewActions.first
      {
        Button(action.label) { navigator.run(action, fromView: true) }
          .buttonStyle(.bordered).controlSize(.small)
          .foregroundStyle(action.tone == .destructive ? Ink.destructive : Ink.primary)
      } else if shown.page != nil, shown.viewActions.count > 1 {
        Button {
          navigator.toggleActions(shown.viewRow)
        } label: {
          HStack(spacing: 8) {
            Text("Actions")
            if shown.showsActionsShortcutInHeader { Text("⌘K").foregroundStyle(.secondary) }
          }
          .font(.system(size: 12, weight: .medium))
          .padding(.horizontal, 9).padding(.vertical, 4)
          .background(.primary.opacity(0.08), in: .rect(cornerRadius: 7))
        }
      }
    }.buttonStyle(.plain).padding(.horizontal, 20).padding(.top, 12).frame(height: PaletteLayout.header)
  }
  /// The renderer knows only pages. A collection's choice reports the same events for the turn shown.
  private var headerContext: PageContext {
    guard shown.collectionChoice != nil else { return renderer.context }
    let turn = shown.pageTurn
    return PageContext(
      scale: textSize.scale, rowHeight: textSize.rowHeight, turn: turn,
      change: { [weak renderer] in renderer?.onFieldChange?($0, turn) },
      release: { [weak renderer] in renderer?.onFieldFocus?(turn) })
  }
  private var extensionContent: some View {
    VStack(spacing: 0) {
      extensionHeader
      if let error = shown.problem {
        ScrollView {
          Text(error).font(.system(size: 13)).textSelection(.enabled).frame(
            maxWidth: .infinity, alignment: .leading
          ).padding(.horizontal, 20).padding(.vertical, 18)
        }.frame(height: PaletteLayout.error)
      }
    }
  }
  private var agentDraft: some View {
    // A draft from the `agent` action or Cmd+Return: nothing is asked yet.
    Text(
      shown.returnsOnEscape
        ? shown.askingAbout.map { "\(shown.askingName) will see what \($0) shows." }
          ?? "Type a question for \(shown.askingName)."
        : "Press Return to ask \(shown.askingName), or edit the question first."
    )
    .font(.system(size: textSize.points)).foregroundStyle(.secondary)
    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 18)
    .frame(height: PaletteLayout.answerMin)
  }
  @ViewBuilder private func conversationContent(_ agent: AgentPresentation) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      if let source = agent.source {
        Text("from \(source)").font(.system(size: 11)).foregroundStyle(.tertiary)
      }
      Text(agent.question).font(.system(size: 13, weight: .medium))
        .lineLimit(agent.expanded ? nil : 2).textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
      if Self.isLong(agent.question) {
        Button(agent.expanded ? "Show less" : "Show more") { navigator.toggleQuestion() }
          .font(.system(size: 12)).buttonStyle(.plain).foregroundStyle(.secondary)
      }
      if let notice = agent.notice {
        Text(notice).font(.system(size: 11)).foregroundStyle(.tertiary)
      }
    }.padding(.horizontal, 20).padding(.top, shown.waitingForAnswer ? PaletteLayout.questionInset : 14)
      .padding(.bottom, shown.waitingForAnswer ? 0 : 2)
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: {
        navigator.conversationHeaderHeight = $0
      }
    if agent.permission == nil, let problem = agent.problem {
      Text(problem).font(.system(size: textSize.points)).textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 18)
        .frame(minHeight: renderer.height)
    }
  }
  private static func isLong(_ question: String) -> Bool {
    (question as NSString).boundingRect(
      with: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin], attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)]
    ).height > 34
  }
  @ViewBuilder private func icon(_ result: Result, tiled: Bool, size: CGFloat = 20) -> some View {
    if let url = ExtensionIcons.nativeFile(for: result.row) {
      Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
    } else if let command = navigator.extensions.commands[result.row.iconProvider ?? result.provider] {
      ExtensionIcon(
        value: result.row.icon, command: command, host: navigator.extensions, tiled: tiled, size: size)
    } else if tiled, result.provider == "agent" {
      ResultSymbol(symbol: "sparkles", color: .purple)
    } else {
      IconSymbol(name: result.row.icon ?? "app", size: size)
    }
  }
}

private struct TurnOrb: View {
  let visible: Bool
  let elapsed: TimeInterval?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let pulse = visible && !reduceMotion
    let duration = 1.1
    let phase = ((elapsed ?? 0) / duration).truncatingRemainder(dividingBy: 2)
    let dim = UnitCurve.easeInOut.value(at: min(phase, 2 - phase))
    Circle().fill(
      LinearGradient(colors: [.cyan, .blue, .purple], startPoint: .topLeading, endPoint: .bottomTrailing)
    )
    .frame(width: 10, height: 10)
    .shadow(color: .blue.opacity(0.65), radius: 4)
    .shadow(color: .purple.opacity(0.35), radius: 7)
    // Step the same bright and dim endpoints without running a live animation during captures.
    .opacity(pulse ? 1 - 0.35 * dim : 1)
    .phaseAnimator(pulse && elapsed == nil ? [false, true] : [false]) { orb, bright in
      orb.opacity(bright ? 0.65 : 1)
    } animation: { _ in
      .easeInOut(duration: duration)
    }
    .accessibilityHidden(true)
  }
}

private struct ResultList<Content: View>: View {
  let turn: String
  let ids: [String]
  let selection: String?
  let collection: CollectionLayout?
  let refreshed: Bool
  let renderer: NativePageRenderer
  let proxy: ScrollViewProxy
  @ViewBuilder let content: Content
  @State private var position = ScrollPosition(edge: .top)
  @State private var displayedTurn: String?

  private struct Location: Equatable {
    let turn: String
    let ids: [String]
    let selection: String?
  }

  var body: some View {
    ScrollView { content }
      // A margin rather than padding: scrolling a row into view then keeps the gap to the card's edge.
      .contentMargins(PaletteLayout.listInset, for: .scrollContent)
      .scrollPosition($position)
      .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y }) { _, offset in
        if !turn.isEmpty, displayedTurn == turn { renderer.rememberScroll(offset, for: turn, rows: ids) }
      }
      .onChange(of: Location(turn: turn, ids: ids, selection: selection), initial: true) { old, location in
        let entered = displayedTurn != location.turn
        if entered {
          displayedTurn = location.turn
          // An offset from a different row order may hide the restored selection.
          if let offset = renderer.positions[location.turn], offset > 0,
            renderer.listRows[location.turn] == location.ids
          {
            position.scrollTo(y: offset)
            return
          }
        }
        // Rows that an automatic refresh moved must not pull back a list the user scrolled.
        guard entered || !refreshed || old.selection != location.selection else { return }
        if let collection {
          // A lazy line is found by its own id before its cells are built, and brings its heading along.
          if let index = location.ids.firstIndex(where: { $0 == location.selection }),
            let line = collection.line(of: index)
          {
            proxy.scrollTo(collection.lines[line].id)
          } else if entered {
            position.scrollTo(edge: .top)
          }
        } else if let id = location.selection {
          proxy.scrollTo(id)
        }
      }
  }
}

/// Keep the entire subtitle, including warnings such as a stale exchange rate, ahead of extras.
/// The caption never wraps or changes the height the panel reserved for the answer.
private struct AnswerCaption: View {
  let row: Row
  let scale: CGFloat

  var body: some View {
    ViewThatFits(in: .horizontal) {
      if let metrics = row.metrics, !metrics.isEmpty {
        HStack(spacing: 14) {
          if let subtitle = row.subtitle { Text(subtitle) }
          ForEach(metrics.indices, id: \.self) { index in
            let metric = metrics[index]
            HStack(spacing: 4) {
              if let icon = metric.icon,
                let image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
              {
                Image(nsImage: image).resizable().scaledToFit().frame(width: 14 * scale, height: 14 * scale)
                  .accessibilityHidden(true)
              }
              Text(metric.label)
              Text(metric.value).fontWeight(.medium).monospacedDigit().foregroundStyle(Ink.primary)
            }
          }
        }.fixedSize()
      }
      Text(row.subtitle ?? "")
    }
    .font(.system(size: 12 * scale)).foregroundStyle(.secondary).lineLimit(1)
  }
}

/// A row's or cell's actions, looked up only when the menu opens.
private struct ActionMenu: View {
  let navigator: Navigator
  let result: Result

  var body: some View {
    ForEach(Array(navigator.actions(of: result).enumerated()), id: \.offset) { _, action in
      Button(action.label, role: action.tone == .destructive ? .destructive : nil) {
        navigator.runRow(result, action: action)
      }
    }
  }
}

/// An SF Symbol in grey, or an emoji as text in its own colors.
struct IconSymbol: View {
  let name: String
  let size: CGFloat

  var body: some View {
    if ExtensionIcons.isEmoji(name) {
      Text(name).font(.system(size: size)).foregroundStyle(Ink.primary).fixedSize().accessibilityHidden(true)
    } else {
      Image(systemName: name).font(.system(size: size)).foregroundStyle(.secondary)
    }
  }
}

private struct ResultSymbol: View {
  let symbol: String
  let color: Color
  var darkSymbol = false

  var body: some View {
    Image(systemName: symbol).resizable().scaledToFit()
      .fontWeight(.medium).foregroundStyle(darkSymbol ? Color.black : Color.white)
      .frame(maxWidth: .infinity, maxHeight: .infinity).padding(5)
      .background(color.gradient, in: .rect(cornerRadius: 7))
      .accessibilityHidden(true)
  }
}

struct ExtensionIcon: View {
  let value: String?
  let command: ExtensionCommand
  let host: ExtensionHost
  let tiled: Bool
  var size: CGFloat = 20

  var body: some View {
    let scope = host.iconScope(for: command)
    let (paths, fallback) = ExtensionIcons.choices(value, manifest: scope.manifest)
    if paths.isEmpty, tiled, !ExtensionIcons.isEmoji(fallback) {
      ResultSymbol(symbol: fallback, color: Color(rgb: command.iconColor), darkSymbol: command.usesDarkSymbol)
    } else if paths.isEmpty {
      IconSymbol(name: fallback, size: size)
    } else {
      let _ = host.iconRevision
      RowImage(
        version: ExtensionIcons.Request(paths: paths, scope: scope).version,
        fallback: fallback, symbolSize: size)
    }
  }
}

struct RowImage: View {
  let version: ExtensionIcons.Version
  let fallback: String
  let symbolSize: CGFloat
  @State private var decoded: (version: ExtensionIcons.Version, image: CGImage)?

  var body: some View {
    Group {
      if let image = decoded?.version == version ? decoded?.image : ExtensionIcons.cached(version)?.image {
        Image(decorative: image, scale: 3)
          .resizable().scaledToFit().clipShape(.rect(cornerRadius: 4))
      } else {
        IconSymbol(name: fallback, size: symbolSize)
      }
    }
    .task(id: version) {
      let icon = await ExtensionIcons.load(version)
      guard !Task.isCancelled else { return }
      decoded = icon.image.map { (version, $0) }
    }
  }
}

extension RowAction {
  /// The file an open or reveal action is about, whose system icon the row shows.
  var fileURL: URL? {
    switch kind {
    case .open(let url), .reveal(let url): url.isFileURL ? url : nil
    default: nil
    }
  }

  var label: String { title ?? presentation.label }
  /// The SF Symbol for the action panel and for a page's target row without an icon.
  var symbol: String { presentation.symbol }

  private var presentation: (label: String, symbol: String) {
    switch kind {
    case .open: ("Open", "link")
    case .copy, .clip(_, false): ("Copy", "doc.on.doc")
    case .paste, .clip(_, true): ("Paste into previous app", "doc.on.clipboard")
    case .reveal: ("Reveal in Finder", "folder")
    case .run(let address) where address.targetID == "agent": ("Ask agent…", "sparkles")
    case .run(let address) where address.targetID == "settings" && address.fields?["section"] == "aliases":
      ("Set Alias…", "textformat.abc")
    case .run(let address): (address.extensionName == nil ? "Run" : "Open", "arrow.right")
    case .send, .ask: ("Ask", "sparkles")
    case .showTurn(.running): ("Resume", "arrow.uturn.backward")
    case .showTurn(.permission): ("Review", "lock")
    case .showTurn: ("Read", "text.page")
    case .cancelTurn: ("Cancel", "xmark.circle")
    case .dismissTurn: ("Dismiss", "xmark.circle")
    case .detail, .showConfirmationDetails(true): ("Show details", "text.page")
    case .showConfirmationDetails(false): ("Hide details", "text.page")
    case .confirm: ("Review", "exclamationmark.circle")
    case .decideConfirmation(true): ("Confirm", "checkmark")
    case .decideConfirmation(false): ("Cancel", "xmark")
    case .clearAgentHistory: ("Clear History", "trash")
    case .field: ("Change value", "slider.horizontal.3")
    case .hotkey(_, true): ("Set Hotkey…", "keyboard")
    case .hotkey(_, false): ("Remove Hotkey", "xmark.circle")
    case .loginItems: ("Open", "arrow.up.right.square")
    case .checkForUpdates: ("Show What's New", "arrow.down.circle")
    case .dismissNotice: ("Dismiss", "xmark.circle")
    case .save: ("Save…", "square.and.arrow.down")
    case .removeExtension(_, let trash): (trash ? "Move to Trash" : "Remove", "trash")
    case .restoreExtension: ("Restore Original", "arrow.counterclockwise")
    }
  }
}

/// Wicket's colors for selection, surfaces and explicit tints.
enum Ink {
  static let primary = Color(nsColor: .textColor)
  static let selection = Color(nsColor: selectionColor)
  static let destructive = Color(nsColor: .systemRed)
  static let surface = Color(nsColor: surfaceColor)
  /// A selected row, on the list and on pages.
  static let selectionColor = adaptive(
    light: .black.withAlphaComponent(0.18), dark: .white.withAlphaComponent(0.25))
  /// Tiles, cards, code and field slots need a little shading to read over regular glass on a white window.
  static let surfaceColor = adaptive(
    light: .black.withAlphaComponent(0.06), dark: .white.withAlphaComponent(0.08),
    contrast: (.black.withAlphaComponent(0.08), .white.withAlphaComponent(0.12)))
  static let chartRule = Color(
    nsColor: adaptive(
      light: NSColor(white: 0.29, alpha: 1), dark: NSColor(white: 0.76, alpha: 1),
      contrast: (NSColor(white: 0.2, alpha: 1), NSColor(white: 0.85, alpha: 1))))
  static let chartNeutral = Color(
    nsColor: adaptive(
      light: NSColor(white: 0.38, alpha: 1), dark: NSColor(white: 0.52, alpha: 1),
      contrast: (NSColor(white: 0.25, alpha: 1), NSColor(white: 0.72, alpha: 1))))
  static func tone(_ name: String?) -> Color? {
    switch name {
    case "positive": .green
    case "warning": .orange
    case "negative": .red
    default: nil
    }
  }

  /// The accent's hue family, numbered like `AppleAccentColor`, so charts skip the matching system colour.
  /// Read from the resolved colour: hardware-matched accents have their own indices. Neutral is empty.
  @MainActor static func accentFamily() -> String {
    var accent: NSColor?
    NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
      accent = NSColor.controlAccentColor.usingColorSpace(.sRGB)
    }
    guard let color = accent else { return "" }
    return accentFamily(hue: color.hueComponent * 360, saturation: color.saturationComponent)
  }
  nonisolated static func accentFamily(hue: CGFloat, saturation: CGFloat) -> String {
    guard saturation > 0.15 else { return "" }
    let families: [(upTo: CGFloat, index: String)] = [
      (15, "0"), (45, "1"), (70, "2"), (170, "3"), (250, "4"), (300, "5"), (345, "6"),
    ]
    return families.first { hue < $0.upTo }?.index ?? "0"
  }
  private static func adaptive(
    light: NSColor, dark: NSColor, contrast: (light: NSColor, dark: NSColor)? = nil
  ) -> NSColor {
    NSColor(name: nil) { appearance in
      switch appearance.bestMatch(from: [
        .aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
      ]) {
      case .darkAqua: dark
      case .accessibilityHighContrastAqua: contrast?.light ?? light
      case .accessibilityHighContrastDarkAqua: contrast?.dark ?? dark
      default: light
      }
    }
  }
}
