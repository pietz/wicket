/// A window-free keyboard policy. AppKit supplies physical key codes, modifiers and IME state.
enum PaletteKeyAction: Equatable, Sendable {
  enum Edit: Equatable, Sendable { case cut, copy, paste, selectAll, undo, redo }
  case dismiss, run, send, cancelTurn
  case settings
  /// ⌘K: the selected row's actions (`Navigator.toggleActions`).
  case actions
  case permission(Bool)
  case permissionEdit
  case move(Int)
  case step(Int)
  /// Tab into a root text field or Tab and Shift+Tab between the input and argument slots.
  case focus(Int)
  case edit(Edit)
  case consume, passThrough

  static func decide(
    keyCode: Int, characters: String?, modifiers: Shortcut.Modifiers, hasMarkedText: Bool,
    permissionPending: Bool = false, isARepeat: Bool = false, hasFields: Bool = false, editing: Bool = false
  ) -> Self {
    if permissionPending && isARepeat { return .consume }
    guard !hasMarkedText else { return permissionPending ? .permissionEdit : .passThrough }
    if permissionPending {
      if modifiers.isEmpty, keyCode == 53 { return .permission(false) }
      if modifiers == .command, keyCode == 36 || keyCode == 76 { return .permission(true) }
      if !modifiers.isEmpty, keyCode == 36 || keyCode == 76 { return .consume }
    }
    // Tab is AppKit's wherever there are no argument fields to walk.
    if keyCode == 48, modifiers.isEmpty || modifiers == .shift {
      return hasFields && !permissionPending ? .focus(modifiers.isEmpty ? 1 : -1) : .passThrough
    }
    if modifiers.isEmpty {
      switch keyCode {
      case 53: return .dismiss
      case 36, 76: return isARepeat ? .consume : .run
      case 123: return permissionPending ? .passThrough : .step(-1)
      case 124: return permissionPending ? .passThrough : .step(1)
      case 125: return .move(1)
      case 126: return .move(-1)
      default: break
      }
    }
    if modifiers == .control {
      if characters == "n" { return .move(1) }
      if characters == "p" { return .move(-1) }
    }
    if editing, !permissionPending, keyCode == 123 || keyCode == 124,
      modifiers == .command || modifiers == [.command, .shift]
    {
      return .passThrough
    }
    if modifiers == .command, keyCode == 36 || keyCode == 76 { return isARepeat ? .consume : .send }
    if modifiers == .command {
      switch characters?.lowercased() {
      case "x": return permissionPending ? .permissionEdit : .edit(.cut)
      case "c": return .edit(.copy)
      case "v": return permissionPending ? .permissionEdit : .edit(.paste)
      case "a": return .edit(.selectAll)
      case "z": return permissionPending ? .permissionEdit : .edit(.undo)
      // A pending permission keeps the keys: its card stays in view.
      case ".": return permissionPending || isARepeat ? .consume : .cancelTurn
      case ",": return permissionPending ? .consume : .settings
      case "k": return permissionPending ? .consume : .actions
      default: return .consume
      }
    }
    if modifiers == [.command, .shift], characters?.lowercased() == "z" {
      return permissionPending ? .permissionEdit : .edit(.redo)
    }
    if modifiers.contains(.command) { return .consume }
    if permissionPending, modifiers != .shift || ![123, 124].contains(keyCode) { return .permissionEdit }
    return .passThrough
  }
}
