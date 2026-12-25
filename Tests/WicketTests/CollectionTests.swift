import AppKit
import Foundation
import Synchronization
import Testing

@testable import WicketApp

/// A view with a `layout`: items as a list or a grid, with at most one choice field above them.

/// An open extension that logs each request and answers with `view.json`, `typed.json` once something is
/// typed, or `second.json` while the group field is "second".
@MainActor private final class Collection {
  let root: URL
  let folder: URL
  let model: LauncherModel
  let surface = RecordingSurface()
  var navigator: Navigator { model.navigator }
  var ids: [String] { navigator.results.map(\.row.id) }
  var selected: String? { navigator.selected?.row.id }

  init(_ view: String, typed: String? = nil, second: String? = nil, manifest: [String: Any] = [:])
    async throws
  {
    root = try scratch()
    folder = try extensionFolder(
      root, name: "shapes",
      script: #"""
        IFS= read -r request
        printf '%s\n' "$request" >>log.jsonl
        case "$request" in
          *'"group":"second"'*) cat second.json ;;
          *'"query":""'*) cat view.json ;;
          *'"query":"'*) cat typed.json ;;
          *) cat view.json ;;
        esac
        """#, fields: manifest)
    for (name, json) in [("view", view), ("typed", typed ?? view), ("second", second ?? view)] {
      try Data(json.utf8).write(to: folder.appending(path: name + ".json"))
    }
    model = LauncherModel.testing(in: root)
    await model.extensions.reload()
    model.navigator.surface = surface
  }
  func open() async {
    navigator.go(Address(id: "shapes"))
    await navigator.settled()
  }
  func type(_ text: String) async {
    navigator.editInput(text)
    await navigator.settled()
  }
  func finish() async {
    await model.finish()
    try? FileManager.default.removeItem(at: root)
  }
}

private func item(_ id: String, title: String? = nil, section: String? = nil, extra: String = "") -> String {
  let heading = section.map { #","section":"\#($0)""# } ?? ""
  return #"{"id":"\#(id)","title":"\#(title ?? id)","icon":"🙂"\#(heading)\#(extra),"actions":["#
    + #"{"type":"copy","text":"\#(id)"},{"type":"paste","text":"\#(id)"}]}"#
}
private func view(_ items: [String], layout: String? = "grid", extra: String = "") -> String {
  #"{"items":[\#(items.joined(separator: ","))]\#(layout.map { #","layout":"\#($0)""# } ?? "")\#(extra)}"#
}
private let group = grouped("first")
private func grouped(_ value: String) -> String {
  #","fields":[{"name":"group","type":"choice","label":"Group","options":["first","second"],"#
    + #""value":"\#(value)"}]"#
}
private func cells(_ range: Range<Int>) -> [String] { range.map { item("c\($0)") } }

private func decoded(_ json: String) throws -> (ProviderView, [String]) {
  let warnings = ExtensionWarnings()
  let decoder = JSONDecoder()
  decoder.userInfo[ExtensionWarnings.key] = warnings
  return (try decoder.decode(ProviderView.self, from: Data(json.utf8)), warnings.messages)
}

@Test func aLayoutIsDecodedAndOneTheViewCannotHaveIsIgnoredWithAWarning() throws {
  for layout in ["list", "grid"] {
    for extra in ["", group] {
      let (view, warnings) = try decoded(view([item("a", section: "One")], layout: layout, extra: extra))
      #expect(view.layout?.rawValue == layout && warnings.isEmpty)
      #expect(view.items.first?.section == "One")
      let again = try JSONDecoder().decode(ProviderView.self, from: JSONEncoder().encode(view))
      #expect(again == view)
    }
  }
  #expect(try decoded(view([], layout: nil)).0.layout == nil)
  #expect(try decoded(view([], layout: nil, extra: #","layout":null"#)).1.isEmpty)
  let text = #"{"name":"a","type":"text"}"#
  let choice = #"{"name":"b","type":"choice","options":["x"]}"#
  for extra in [
    #","body":"A""#, #","fields":[\#(text)]"#, #","fields":[\#(choice),\#(choice)]"#,
    #","fields":[\#(text)],"form":{"action":"save"}"#,
  ] {
    let (view, warnings) = try decoded(view([item("a")], extra: extra))
    #expect(view.layout == nil && view.items.count == 1 && warnings.count == 1, "\(extra)")
  }
  for layout in [#""table""#, "3"] {
    let (view, warnings) = try decoded(#"{"items":[],"layout":\#(layout)}"#)
    #expect(view.layout == nil && warnings.count == 1)
  }
}

@Test func anIconCanBeOneEmoji() {
  for emoji in ["🙂", "❤️", "👩‍👩‍👧", "🇩🇪", "1️⃣", "👋🏽"] {
    #expect(ExtensionIcons.isEmoji(emoji) && ExtensionIcons.choices(emoji, manifest: "globe").symbol == emoji)
  }
  for other in ["", "1", "#", "a", "🙂🙂", "globe"] { #expect(!ExtensionIcons.isEmoji(other), "\(other)") }
  #expect(ExtensionIcons.choices("🙂🙂", manifest: "globe").symbol == "globe")
}

@Test func linesBreakAtTheColumnsAndAtEachSection() {
  func rows(_ sections: [String?]) -> [Result] {
    sections.enumerated().map { index, section in
      var row = Row(id: "\(index)", title: "\(index)", actions: [])
      row.section = section
      return Result(provider: "p", row: row)
    }
  }
  let grid = CollectionLayout(.grid, rows: rows(["A", nil, nil, nil, "B", "B", " ", nil]), columns: 3)
  let first = PaletteLayout.listInset + PaletteLayout.sectionHeading + PaletteLayout.gridCell
  #expect(grid.gridHeight(upTo: first + 20) == first + PaletteLayout.gridSpacing)
  #expect(grid.lines.map(\.rows) == [0..<3, 3..<4, 4..<7, 7..<8])
  #expect(grid.lines.map(\.heading) == ["A", nil, "B", nil])
  #expect(CollectionLayout(.grid, rows: rows([nil, "B"]), columns: 3).lines.map(\.heading) == [nil, "B"])
  #expect(CollectionLayout(.grid, rows: []).lines.isEmpty)
  #expect(CollectionLayout(.list, rows: rows(["A", nil, "B"])).lines.map(\.rows) == [0..<1, 1..<2, 2..<3])
}

@MainActor @Test func aGridKeepsTheExtensionsOrderAndTypingSelectsTheFirstMatch() async throws {
  // Ranked, "Pin" would come before "Spin" for "pin".
  let grid = try await Collection(
    view([item("b"), item("a"), item("c")]),
    typed: view([item("spin", title: "Spin"), item("pin", title: "Pin")]))
  await grid.open()
  #expect(grid.navigator.page == nil && grid.ids == ["b", "a", "c"] && grid.selected == "b")
  #expect(grid.surface.presentation.gridTitle == "b" && grid.navigator.returnAction == .copy("b"))
  #expect(grid.navigator.stepField(1) && grid.selected == "a")
  await grid.type("pin")
  #expect(grid.ids == ["spin", "pin"] && grid.selected == "spin")
  #expect(grid.surface.presentation.gridTitle == "Spin")
  await grid.finish()
}

@MainActor @Test func arrowsWalkAGridWithAQueryTyped() async throws {
  // Lines of 12, 3, then 12 and 2 under a second heading.
  let items = cells(0..<15) + [item("s", section: "More")] + cells(15..<28)
  let grid = try await Collection(view(items))
  await grid.open()
  await grid.type("c")
  let navigator = grid.navigator
  for _ in 0..<5 { #expect(navigator.stepField(1)) }
  #expect(grid.selected == "c5")
  // A short line takes the nearest cell, and the column comes back after it.
  navigator.move(1)
  #expect(grid.selected == "c14")
  navigator.move(1)
  #expect(grid.selected == "c19")
  navigator.move(1)
  #expect(grid.selected == "c27")
  navigator.move(1)
  #expect(grid.selected == "c27")
  navigator.move(-1)
  #expect(grid.selected == "c19")
  // ←/→ read on across lines and stop at the ends, never reaching the input.
  while grid.selected != "s" { #expect(navigator.stepField(-1)) }
  #expect(navigator.stepField(-1) && grid.selected == "c14")
  navigator.move(-1)
  #expect(grid.selected == "c2")
  navigator.move(-1)
  #expect(grid.selected == "c2")
  for _ in 0..<4 { #expect(navigator.stepField(-1)) }
  #expect(grid.selected == "c0" && navigator.input == "c")
  // ⌘K covers the grid and gives the arrows back; Escape returns to the same cell.
  navigator.toggleActions()
  #expect(navigator.actionsTitle == "c0" && navigator.collection == nil && !navigator.stepField(1))
  #expect(navigator.escape() && grid.selected == "c0" && navigator.offersActions)
  // Clicking selects, and running a cell runs its first action.
  let third = try #require(navigator.results.first { $0.row.id == "c2" })
  #expect(!navigator.click(third.id) && grid.selected == "c2")
  navigator.runRow(third, action: .paste("c2"))
  #expect(grid.surface.effects.last == .run(.paste("c2"), from: third))
  await grid.finish()
}

@MainActor @Test func listsAndQuestionsKeepTheEditorsArrows() async throws {
  for layout in [nil, "list"] {
    let list = try await Collection(view(cells(0..<3), layout: layout))
    await list.open()
    await list.type("c")
    #expect(!list.navigator.stepField(1) && list.selected == "c0")
    list.navigator.move(1)
    #expect(list.selected == "c1")
    await list.finish()
  }
  // Without a text field typing drafts a question: ← and → edit it until ↓ enters the cells.
  let grid = try await Collection(view(cells(0..<3)), manifest: ["fields": []])
  await grid.open()
  grid.navigator.editInput("Which one")
  #expect(grid.navigator.selection == nil && !grid.navigator.stepField(1))
  grid.navigator.move(1)
  #expect(grid.navigator.stepField(1) && grid.selected == "c1")
  grid.navigator.move(-1)
  #expect(grid.navigator.selection == nil && !grid.navigator.stepField(1))
  await grid.finish()
}

@MainActor @Test func aFocusedSlotKeepsItsArrowsOverAGrid() async throws {
  let grid = try await Collection(
    view(cells(0..<3)),
    manifest: [
      "fields": [
        ["name": "query", "type": "text", "label": "Query"],
        ["name": "size", "type": "number", "label": "Size"],
      ]
    ])
  await grid.open()
  grid.navigator.focusedField = "size"
  #expect(!grid.navigator.stepField(1) && grid.selected == "c0")
  await grid.finish()
}

@MainActor @Test(arguments: ["list", "grid"])
func aHeaderChoiceKeepsTheCollection(layout: String) async throws {
  let shapes = try await Collection(
    view(cells(0..<4), layout: layout, extra: group), typed: view([item("t")], layout: layout, extra: group),
    second: view([item("x"), item("y")], layout: layout, extra: grouped("second")))
  await shapes.open()
  let navigator = shapes.navigator
  #expect(navigator.page == nil && shapes.selected == "c0" && navigator.collectionChoice?.value == "first")
  #expect(
    PaletteLayout.cardHeight(navigator.presentation, answer: 0, cap: 500)
      == PaletteLayout.listHeight(navigator.presentation) + PaletteLayout.header + PaletteLayout.footer)
  // A click on it filters the items and starts over at the first.
  navigator.move(1)
  let turn = navigator.pageTurn
  navigator.changeField(.init(name: "group", value: "second", phase: .commit), turn: turn)
  #expect(navigator.collectionChoice?.value == "second")
  await navigator.settled()
  #expect(shapes.ids == ["x", "y"] && shapes.selected == "x" && navigator.pageTurn != turn)
  // Typing keeps the choice.
  await shapes.type("t")
  #expect(try requests(in: shapes.folder).last?.fields == ["group": "second", "query": "t"])
  // ↑ from the first items reaches it, ←/→ change it and it keeps the keys.
  #expect(shapes.selected == "x")
  navigator.move(-1)
  #expect(navigator.selectedTarget == "#field:group" && navigator.returnAction?.label == "Next Option")
  #expect(navigator.stepField(-1))
  await navigator.settled()
  #expect(navigator.collectionChoice?.value == "first" && navigator.selectedTarget == "#field:group")
  #expect(navigator.activate(try #require(navigator.returnAction)))
  await navigator.settled()
  #expect(navigator.collectionChoice?.value == "second" && navigator.selectedTarget == "#field:group")
  navigator.move(1)
  #expect(shapes.selected == "x" && navigator.selectedTarget == nil)
  // Tab goes there and back, and typing returns to the first match.
  #expect(
    navigator.hasFieldNavigation && navigator.moveFocus(1) && navigator.selectedTarget == "#field:group")
  #expect(navigator.moveFocus(1) && shapes.selected == "x")
  #expect(navigator.moveFocus(-1) && navigator.selectedTarget == "#field:group")
  await shapes.type("tt")
  #expect(shapes.selected == "x" && navigator.selectedTarget == nil)
  await shapes.finish()
}

@MainActor @Test func aChoiceThatFindsNothingStaysInReach() async throws {
  let grid = try await Collection(
    view(cells(0..<2), extra: group), second: view([], extra: grouped("second")))
  await grid.open()
  grid.navigator.changeField(
    .init(name: "group", value: "second", phase: .commit), turn: grid.navigator.pageTurn)
  await grid.navigator.settled()
  #expect(grid.ids.isEmpty && !grid.navigator.stepField(1))
  grid.navigator.move(-1)
  #expect(grid.navigator.stepField(-1))
  await grid.navigator.settled()
  #expect(grid.ids == ["c0", "c1"])
  grid.navigator.move(1)
  #expect(grid.selected == "c0")
  await grid.finish()
}

@MainActor @Test func aListIsRankedUnlessItHasSections() async throws {
  let spin = item("spin", title: "Spin")
  let pin = item("pin", title: "Pin")
  let ranked = try await Collection(view([spin, pin], layout: "list"))
  await ranked.open()
  await ranked.type("pin")
  #expect(ranked.ids == ["pin", "spin"])
  await ranked.finish()
  let grouped = try await Collection(
    view([item("spin", title: "Spin", section: "A"), pin], layout: "list"))
  await grouped.open()
  let plain = PaletteLayout.rowsHeight(2)
  #expect(PaletteLayout.listHeight(grouped.navigator.presentation) == plain + PaletteLayout.sectionHeading)
  await grouped.type("pin")
  #expect(grouped.ids == ["spin", "pin"])
  await grouped.finish()
}

@MainActor @Test func withoutALayoutAFieldStillMakesAPageAndSectionsShowNothing() async throws {
  let page = try await Collection(view([item("a", section: "A")], layout: nil, extra: group))
  await page.open()
  #expect(page.navigator.page?.fields["group"] != nil && page.navigator.collection == nil)
  await page.finish()
  let list = try await Collection(view([item("a", section: "A")], layout: nil))
  await list.open()
  #expect(list.navigator.page == nil && list.navigator.collection == nil)
  await list.finish()
}

@MainActor @Test func aGridShowsNoDetailPaneAndAListDoesUnderItsChoice() async throws {
  let detail = item("a", extra: #","detail":"More""#)
  let grid = try await Collection(view([detail]))
  await grid.open()
  #expect(grid.navigator.preview == nil)
  await grid.finish()
  let list = try await Collection(view([detail], layout: "list", extra: group))
  await list.open()
  #expect(list.navigator.preview?.page.blocks == [.paragraph("More")])
  await list.finish()
}

/// A refresh leaves the keys on the choice, and never moves them from a cell that went away to another.
@MainActor @Test(arguments: [true, false]) func aRefreshKeepsTheChoiceSelectedButNotALostCell(choice: Bool)
  async throws
{
  let due = Atomic(false)
  let grid = try await Collection(view(cells(0..<3), extra: group + #","refreshAfterMs":100"#))
  grid.navigator.readSleep = { _ in
    while !due.load(ordering: .relaxed) { try await Task.sleep(for: .milliseconds(5)) }
  }
  await grid.open()
  grid.navigator.move(-1)
  if !choice { grid.navigator.move(1) }
  try Data(view([item("x"), item("y")], extra: group).utf8).write(
    to: grid.folder.appending(path: "view.json"), options: .atomic)
  due.store(true, ordering: .relaxed)
  #expect(await eventually(within: .seconds(5)) { grid.ids == ["x", "y"] })
  if choice {
    #expect(grid.navigator.selectedTarget == "#field:group")
    #expect(grid.navigator.returnAction?.label == "Next Option")
  } else {
    #expect(grid.navigator.selection == nil && grid.navigator.stepField(1) && grid.selected == "x")
  }
  await grid.finish()
}

/// The hidden panel lays the grid out: cells far below are found without building those between, and the
/// first line comes back with its heading.
@MainActor @Test func aLargeGridScrollsToTheSelectedCell() async throws {
  let items = (0..<2000).map { item("c\($0)", section: $0 % 100 == 0 ? "Section \($0 / 100)" : nil) }
  let grid = try await Collection(view(items))
  let controller = PaletteController(model: grid.model, panel: RoutingPanel())
  controller.show(orderFront: false, listen: false)
  await grid.open()
  let root = try #require(controller.panel.contentView)
  func offset() -> CGFloat { controller.renderer.positions["list:" + grid.navigator.pageTurn] ?? 0 }
  root.layoutSubtreeIfNeeded()
  let line = PaletteLayout.gridCell + PaletteLayout.gridSpacing
  for _ in 0..<30 { grid.navigator.move(1) }
  #expect(
    await eventually(within: .seconds(5)) {
      root.layoutSubtreeIfNeeded()
      return offset() > 20 * line
    }, "offset \(offset())")
  for _ in 0..<30 { grid.navigator.move(-1) }
  #expect(
    await eventually(within: .seconds(5)) {
      root.layoutSubtreeIfNeeded()
      return offset() <= 0
    }, "offset \(offset())")
  controller.hide()
  await grid.finish()
}
