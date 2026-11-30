import AppKit
import Testing

@testable import WicketApp

@Test func tabMovesBetweenSlotsOnlyWhereThereAreSlots() {
  func decide(_ modifiers: Shortcut.Modifiers, slots: Bool, permission: Bool = false, marked: Bool = false)
    -> PaletteKeyAction
  {
    PaletteKeyAction.decide(
      keyCode: 48, characters: "\t", modifiers: modifiers, hasMarkedText: marked,
      permissionPending: permission, hasFields: slots)
  }
  #expect(decide([], slots: true) == .focus(1) && decide(.shift, slots: true) == .focus(-1))
  // Without slots, in the confirmation card and during composition, Tab stays AppKit's.
  #expect(decide([], slots: false) == .passThrough && decide(.shift, slots: false) == .passThrough)
  #expect(decide([], slots: true, permission: true) == .passThrough)
  #expect(decide([], slots: true, marked: true) == .passThrough)
  #expect(decide(.control, slots: true) == .passThrough)
}

/// The panel's real fields, routed without a window on screen: Tab order, voice, typing, arrows,
/// Return with the filled slots, Escape and focus returning to the input when the slots go away.
@MainActor @Test func slotsTakeTheKeysInOrderAndGiveThemBackToTheInput() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  _ = try extensionFolder(
    root, name: "caffeinate",
    fields: [
      "fields": [
        ["name": "hours", "type": "number", "description": "Hours", "placeholder": "hours"],
        ["name": "minutes", "type": "number", "description": "Minutes"],
      ]
    ])
  _ = try extensionFolder(root, name: "caffeine", fields: ["fields": []])  // Another row to move to.
  let fake = FakeTranscriber()
  let (model, controller) = voicedPanel(in: root, transcriber: { fake })
  await model.extensions.reload()
  let panel = controller.panel
  controller.show(orderFront: false, listen: false)
  let input = try #require(panel.field)
  func editing(_ field: NSTextField?) -> Bool {
    guard let editor = field?.currentEditor() else { return false }
    return panel.firstResponder === editor
  }
  func slot(_ label: String) -> NSTextField? { slotField(label, in: panel, besides: input) }
  func settle() async {
    await model.navigator.settled()
    panel.contentView?.layoutSubtreeIfNeeded()
  }
  model.navigator.editInput("caff")
  await settle()
  #expect(model.navigator.fieldSlots.map(\.name) == ["hours", "minutes"] && editing(input))
  let hours = try #require(slot("hours"))
  #expect(hours.accessibilityLabel() == "hours" && slot("minutes") != nil)
  let placeholder = try #require(hours.placeholderAttributedString)
  #expect(placeholder.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == hours.font)

  // Tab: input, hours, minutes, input; Shift+Tab goes back.
  #expect(panel.route(voiceKey(48, "\t")))
  await settle()
  #expect(model.navigator.focusedField == "hours" && editing(hours))
  #expect(panel.route(voiceKey(48, "\t")))
  await settle()
  #expect(model.navigator.focusedField == "minutes" && editing(slot("minutes")))
  #expect(panel.route(voiceKey(48, "\t")))
  await settle()
  #expect(model.navigator.focusedField == nil && editing(input))
  #expect(panel.route(voiceKey(48, "\t", .shift)))
  await settle()
  #expect(model.navigator.focusedField == "minutes")

  // A key in a slot stops voice capture first.
  controller.input.toggle()
  fake.feeds[0].yield(.audio(.now))
  #expect(await eventually { controller.input.voice?.state == .listening })
  #expect(panel.route(voiceKey(48, "\t", .shift)))
  #expect(controller.input.voice?.state == .idle && fake.stops == 1)
  await settle()
  #expect(model.navigator.focusedField == "hours" && editing(hours))

  // Typing into the slot fills the draft; an arrow from the slot moves the selection, and the slots
  // going away hand the keys back to the input.
  let editor = try #require(hours.currentEditor() as? NSTextView)
  editor.insertText("4", replacementRange: editor.selectedRange())
  #expect(model.navigator.fieldValues == ["hours": "4"] && model.navigator.input == "caff")
  let row = try #require(model.navigator.selection)
  #expect(panel.route(voiceKey(125, "")))
  await settle()
  #expect(
    model.navigator.selection != row && model.navigator.fieldSlots.isEmpty
      && model.navigator.focusedField == nil)
  #expect(editing(input) && model.navigator.fieldValues.isEmpty)
  #expect(!panel.route(voiceKey(48, "\t")))  // No slots: Tab is AppKit's again.

  // Return from a slot enters the command with the filled values; the slots stay, with them.
  #expect(panel.route(voiceKey(126, "")))
  await settle()
  #expect(model.navigator.selection == row && model.navigator.moveFocus(1))
  await settle()
  let again = try #require(slot("hours")?.currentEditor() as? NSTextView)
  again.insertText("2", replacementRange: again.selectedRange())
  #expect(panel.route(voiceKey(36, "\r")))
  await settle()
  #expect(
    model.navigator.command?.id == "extension:caffeinate" && model.navigator.fieldValues == ["hours": "2"])
  #expect(slot("hours")?.stringValue == "2" && model.navigator.focusedField == "hours")

  // Escape leaves the command and the input has the keys.
  #expect(panel.route(voiceKey(53, "\u{1b}")))
  await settle()
  #expect(model.navigator.command == nil && model.navigator.focusedField == nil && editing(input))
  controller.hide()
  await controller.finish()
}

@MainActor @Test func aClickOnTheSelectedCommandRowWithADraftEntersIt() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  _ = try extensionFolder(
    root, name: "caffeinate",
    fields: ["fields": [["name": "hours", "type": "number", "description": "Hours"]]])
  _ = try extensionFolder(root, name: "caffeine", fields: ["fields": []])
  let model = LauncherModel.testing(in: root)
  await model.extensions.reload()
  model.navigator.input = "caff"
  await model.navigator.settled()
  let row = try #require(model.navigator.selection)
  let other = try #require(model.navigator.results.first { $0.id != row }).id
  // Without a draft a click selects; with one, a click on that row is Return, on another it selects.
  #expect(!model.navigator.click(row) && model.navigator.selection == row)
  model.navigator.setField("hours", to: "4")
  model.navigator.moveFocus(1)
  #expect(
    !model.navigator.click(other) && model.navigator.selection == other
      && model.navigator.focusedField == nil)
  #expect(!model.navigator.click(row))
  model.navigator.setField("hours", to: "4")
  #expect(model.navigator.click(row) && model.navigator.selection == row)
  #expect(model.activateReturn())
  await model.navigator.settled()
  #expect(model.navigator.fieldValues == ["hours": "4"])
  // Dismissing drops the focus with the slots.
  model.navigator.moveFocus(1)
  #expect(model.navigator.focusedField == "hours")
  model.navigator.dismiss()
  #expect(model.navigator.focusedField == nil)
  await model.finish()
}

/// The slots follow the typed text in the real fields: each keystroke moves them with it, the text is
/// never left scrolled inside a field that grew, and long text stops at the slots and scrolls.
@MainActor @Test func slotsFollowTheTypedTextUpToTheEnd() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  _ = try extensionFolder(
    root, name: "caffeinate",
    fields: [
      "fields": [
        ["name": "hours", "type": "number", "description": "Hours", "placeholder": "hours"],
        ["name": "minutes", "type": "number", "description": "Minutes"],
      ]
    ])
  let model = LauncherModel.testing(in: root)
  await model.extensions.reload()
  let controller = PaletteController(model: model, panel: RoutingPanel())
  let panel = controller.panel
  controller.show(orderFront: false, listen: false)
  let input = try #require(panel.field)
  func slot(_ label: String) -> NSTextField? { slotField(label, in: panel, besides: input) }
  func frame(_ view: NSView?) -> NSRect { view.map { $0.convert($0.bounds, to: nil) } ?? .zero }
  let editor = try #require(input.currentEditor() as? NSTextView)
  let clip = try #require(editor.superview as? NSClipView)
  var lastSlot: CGFloat = 0
  var start: CGFloat?
  for character in "caff" {
    editor.insertText(String(character), replacementRange: editor.selectedRange())
    await model.navigator.settled()
    panel.contentView?.layoutSubtreeIfNeeded()
    // The text starts at the field's start, and the first slot sits just after it.
    start = start ?? clip.bounds.origin.x
    #expect(clip.bounds.origin.x == start)
    let hours = frame(slot("hours"))
    #expect(hours.minX >= frame(input).maxX && hours.minX - frame(input).maxX < 20)
    #expect(hours.minX > lastSlot)
    lastSlot = hours.minX
    // Every field keeps its own height and is centred on the slots' line: a text field draws its text
    // at its top, so a taller frame lifts the text (0.2.2 drew the input 2 points high).
    let field = frame(input)
    #expect(field.height == input.intrinsicContentSize.height && abs(field.midY - hours.midY) < 1)
  }
  #expect(frame(input).width < 120 && frame(slot("minutes")).minX > frame(slot("hours")).maxX)
  // Long text in the open command: the slots stop at the end of the pill, fully visible, and the
  // input scrolls inside the width they leave.
  model.navigator.go(Address(id: "extension:caffeinate"), submitted: true)
  await model.navigator.settled()
  model.navigator.editInput(String(repeating: "keep the build server awake ", count: 4))
  await model.navigator.settled()
  panel.contentView?.layoutSubtreeIfNeeded()
  let pillEnd = PaletteLayout.margin + PaletteLayout.width - 2 * PaletteLayout.margin - 18
  // Before the microphone, if it shows.
  #expect(frame(slot("minutes")).maxX + 9 <= pillEnd && frame(slot("minutes")).maxX + 9 > pillEnd - 40)
  // Scrolled text stops a little before the first slot, not at its edge.
  #expect(frame(input).maxX + 8 <= frame(slot("hours")).minX && frame(input).width > 300)
  // The input clips only at its end: the field editor sits a little before and above the field while
  // editing, and clipping there cut the first letter. Slots clip all round.
  let mask = try #require(input.layer?.mask?.frame)
  #expect(!input.clipsToBounds && mask.maxX == input.bounds.width && clip.frame.minX < 0)
  #expect(mask.minX <= clip.frame.minX && mask.minY <= clip.frame.minY && mask.maxY >= clip.frame.maxY)
  #expect(slot("hours")?.clipsToBounds == true && slot("hours")?.layer?.mask == nil)
  // Replacing the long text with a short one shows it from the start again, in a narrow field.
  let field = try #require(input.currentEditor() as? NSTextView)
  #expect((field.superview as? NSClipView)?.bounds.origin.x != start)
  field.selectAll(nil)
  field.insertText("now", replacementRange: field.selectedRange())
  await model.navigator.settled()
  panel.contentView?.layoutSubtreeIfNeeded()
  #expect((field.superview as? NSClipView)?.bounds.origin.x == start && frame(input).width < 120)
  controller.hide()
  await model.finish()
}

/// The field slot whose placeholder is `label`: any text field in the panel but the input.
@MainActor private func slotField(_ label: String, in panel: NSPanel, besides input: NSTextField)
  -> NSTextField?
{
  func find(_ view: NSView) -> NSTextField? {
    if let field = view as? NSTextField, field !== input, field.placeholderAttributedString?.string == label {
      return field
    }
    return view.subviews.lazy.compactMap(find).first
  }
  return find(panel.contentView!)
}
