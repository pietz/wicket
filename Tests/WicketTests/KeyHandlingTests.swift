import Testing

@testable import WicketApp

@Test(arguments: [
  (53, PaletteKeyAction.dismiss), (36, .run), (76, .run), (125, .move(1)), (126, .move(-1)),
  (0, .passThrough), (51, .passThrough), (123, .step(-1)), (124, .step(1)),
])
func plainKeys(code: Int, action: PaletteKeyAction) {
  #expect(
    PaletteKeyAction.decide(keyCode: code, characters: nil, modifiers: [], hasMarkedText: false)
      == action)
}

@Test(arguments: [36, 76])
func returnActsOnlyOnFreshPresses(code: Int) {
  let cases: [(Shortcut.Modifiers, PaletteKeyAction)] = [([], .run), (.command, .send)]
  for (modifiers, action) in cases {
    let actions = [false, true, true, false].map { repeatKey in
      PaletteKeyAction.decide(
        keyCode: code, characters: nil, modifiers: modifiers, hasMarkedText: false, isARepeat: repeatKey)
    }
    #expect(actions == [action, .consume, .consume, action])
  }
  #expect(
    PaletteKeyAction.decide(
      keyCode: code, characters: nil, modifiers: [], hasMarkedText: true, isARepeat: true) == .passThrough)
  #expect(
    PaletteKeyAction.decide(
      keyCode: code, characters: nil, modifiers: .shift, hasMarkedText: false, isARepeat: true)
      == .passThrough)
}

@Test func inputMethodsKeepEveryCompositionKey() {
  for code in [53, 36, 76, 123, 124, 125, 126, 48, 0] {
    for modifiers: Shortcut.Modifiers in [[], .command, .control, .option] {
      #expect(
        PaletteKeyAction.decide(
          keyCode: code, characters: "n", modifiers: modifiers, hasMarkedText: true) == .passThrough
      )
    }
  }
}

@Test func editShortcutsAndCommandIsolation() {
  for (key, edit) in [
    ("x", PaletteKeyAction.Edit.cut), ("c", .copy), ("v", .paste), ("a", .selectAll), ("z", .undo),
  ] {
    #expect(
      PaletteKeyAction.decide(
        keyCode: 0, characters: key, modifiers: .command, hasMarkedText: false) == .edit(edit))
  }
  #expect(
    PaletteKeyAction.decide(
      keyCode: 6, characters: "Z", modifiers: [.command, .shift], hasMarkedText: false)
      == .edit(.redo))
  for key in ["q", "w", "h", "m", "\r"] {
    #expect(
      PaletteKeyAction.decide(
        keyCode: 0, characters: key, modifiers: .command, hasMarkedText: false) == .consume)
  }
  #expect(
    PaletteKeyAction.decide(
      keyCode: 8, characters: "c", modifiers: [.command, .shift], hasMarkedText: false) == .consume)
}

@Test(arguments: [(40, "k", PaletteKeyAction.actions), (43, ",", .settings), (47, ".", .cancelTurn)])
func launcherShortcutsYieldToPermissionPromptsAndInputMethods(
  code: Int, key: String, action: PaletteKeyAction
) {
  #expect(
    PaletteKeyAction.decide(keyCode: code, characters: key, modifiers: .command, hasMarkedText: false)
      == action)
  #expect(
    PaletteKeyAction.decide(
      keyCode: code, characters: key, modifiers: .command, hasMarkedText: false, permissionPending: true)
      == .consume)
  #expect(
    PaletteKeyAction.decide(keyCode: code, characters: key, modifiers: .command, hasMarkedText: true)
      == .passThrough)
}

@Test func navigationDoesNotTakeOverTextEditing() {
  #expect(
    PaletteKeyAction.decide(keyCode: 45, characters: "n", modifiers: .control, hasMarkedText: false)
      == .move(1))
  #expect(
    PaletteKeyAction.decide(keyCode: 35, characters: "p", modifiers: .control, hasMarkedText: false)
      == .move(-1))
  #expect(
    PaletteKeyAction.decide(keyCode: 0, characters: "a", modifiers: .control, hasMarkedText: false)
      == .passThrough)
  #expect(
    PaletteKeyAction.decide(keyCode: 0, characters: "å", modifiers: .option, hasMarkedText: false)
      == .passThrough)
  #expect(
    PaletteKeyAction.decide(keyCode: 36, characters: "\r", modifiers: .shift, hasMarkedText: false)
      == .passThrough)
}

@MainActor @Test func conflictingHotkeyEditKeepsTheWorkingRegistration() throws {
  let original = Shortcut.default
  let replacement = try Shortcut("ctrl+option+shift+w")
  weak var oldHandle: Handle?
  var acceptsReplacement = false
  var attempts = 0
  let binding = HotKeyRegistration { shortcut in
    attempts += 1
    if shortcut == replacement && !acceptsReplacement { return nil }
    let handle = Handle()
    if shortcut == original { oldHandle = handle }
    return handle
  }
  #expect(binding.apply(original) == nil)
  #expect(oldHandle != nil)
  #expect(binding.apply(original) == nil)
  #expect(attempts == 1)
  #expect(binding.apply(replacement) != nil)
  #expect(binding.inEffect == original)
  #expect(oldHandle != nil)
  acceptsReplacement = true
  #expect(binding.apply(replacement) == nil)
  #expect(binding.inEffect == replacement)
  #expect(oldHandle == nil)
}

@MainActor @Test func initialHotkeyConflictLeavesTheMenuAvailable() {
  let binding = HotKeyRegistration { _ in nil }
  #expect(binding.apply(.default)?.contains("Menu bar") == true)
  #expect(binding.inEffect == nil)
}

@MainActor @Test func launcherPanelCanTakeKeyboardFocus() {
  #expect(PalettePanel().canBecomeKey)
}

@Test(arguments: [123, 124], [.command, [.command, .shift]] as [Shortcut.Modifiers])
func commandArrowLineMovementGoesOnlyToAnEditableField(code: Int, modifiers: Shortcut.Modifiers) {
  #expect(
    PaletteKeyAction.decide(
      keyCode: code, characters: nil, modifiers: modifiers, hasMarkedText: false, editing: true)
      == .passThrough)
  #expect(
    PaletteKeyAction.decide(
      keyCode: code, characters: nil, modifiers: modifiers, hasMarkedText: false) == .consume)
  #expect(
    PaletteKeyAction.decide(
      keyCode: code, characters: nil, modifiers: modifiers, hasMarkedText: false, permissionPending: true,
      editing: true) == .consume)
}

@Test(arguments: [123, 124], [.option, [.option, .shift]] as [Shortcut.Modifiers])
func optionArrowWordMovementStillReachesTheField(code: Int, modifiers: Shortcut.Modifiers) {
  #expect(
    PaletteKeyAction.decide(
      keyCode: code, characters: nil, modifiers: modifiers, hasMarkedText: false, editing: true)
      == .passThrough)
}

@Test func otherCommandEditingKeysStayConsumed() {
  for (code, modifiers) in [(51, Shortcut.Modifiers.command), (123, [.command, .option])] {
    #expect(
      PaletteKeyAction.decide(
        keyCode: code, characters: nil, modifiers: modifiers, hasMarkedText: false, editing: true)
        == .consume)
  }
}
