import AppKit
import Foundation
import Testing

@testable import WicketApp

@Test func panelSizingUsesWholeRowsAndStreamingNeverShrinks() {
  #expect(PaletteLayout.panelHeight(card: 0) == 136)
  #expect(PaletteLayout.panelHeight(card: PaletteLayout.rowsHeight(1) + PaletteLayout.footer) == 239)
  #expect(
    PaletteLayout.panelHeight(card: PaletteLayout.rowsHeight(8) + PaletteLayout.footer)
      == PaletteLayout.panelHeight(card: PaletteLayout.rowsHeight(80) + PaletteLayout.footer))
  #expect(PaletteLayout.answerHeight(100, previous: 200, streaming: true, cap: 500) == 200)
  #expect(PaletteLayout.answerHeight(900, previous: 200, streaming: true, cap: 500) == 500)
  #expect(PaletteLayout.answerHeight(100, previous: 200, streaming: false, cap: 500) == 100)
}

@Test func everyHeightKeepsTheSameInputTop() {
  let anchor = CGPoint(x: 300, y: 800)
  for height in [
    PaletteLayout.panelHeight(card: 0),
    PaletteLayout.panelHeight(card: PaletteLayout.rowsHeight(1) + PaletteLayout.footer),
    PaletteLayout.panelHeight(card: PaletteLayout.rowsHeight(8) + PaletteLayout.footer),
    PaletteLayout.panelHeight(
      card: PaletteLayout.header + 500 + PaletteLayout.permission + PaletteLayout.footer),
  ] {
    let frame = PaletteLayout.frame(anchor: anchor, height: height)
    #expect(frame.maxY - PaletteLayout.margin == 760)
    #expect(frame.minX == 300 && frame.width == 720)
  }
}

@MainActor @Test func scrollingBackToTheFirstRowKeepsTheListsTopMargin() async throws {
  _ = NSApplication.shared
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let extensionFolder = folder.appending(path: "extensions/long")
  try FileManager.default.createDirectory(at: extensionFolder, withIntermediateDirectories: true)
  let manifest: [String: Any] = [
    "name": "Long", "keyword": "long",
    "items": (1...15).map {
      ["id": "i\($0)", "title": "Item \($0)", "actions": [["type": "copy", "text": "\($0)"]]]
    },
  ]
  try JSONSerialization.data(withJSONObject: manifest).write(
    to: extensionFolder.appending(path: "wicket.json"))
  let model = LauncherModel.testing(in: folder)
  model.store.start(watching: false)
  await model.extensions.reload()
  let panel = CapturePanel()
  let controller = PaletteController(model: model, drawsGlass: false, panel: panel)
  let view = try #require(panel.contentView)
  let navigator = model.navigator
  controller.show(orderFront: false, listen: false)
  navigator.go(try #require(Address(url: URL(string: "wicket://long")!)))
  await navigator.settled()
  #expect(navigator.results.count == 15)
  let turn = "list:" + navigator.pageTurn
  func offset() -> CGFloat? {
    view.layoutSubtreeIfNeeded()
    return controller.renderer.positions[turn]
  }
  navigator.select(navigator.results.last?.id)
  #expect(await eventually { (offset() ?? 0) > 100 })
  // The first row scrolls back below the list's top margin instead of flush against the card's edge.
  navigator.select(navigator.results.first?.id)
  #expect(await eventually { (offset() ?? 1) <= 0 }, "offset \(offset() ?? .nan)")
  await model.finish()
}

@Test func inlineHintFollowsTheSelectedRootAction() {
  let answer = Result(
    provider: "extension:example", row: Row(id: "answer", title: "42", actions: [.copy("42")]))
  var panel = PalettePresentation(rows: [answer], selection: answer.id, selected: answer, returnLabel: "Copy")
  #expect(panel.inlineReturnLabel == "Copy")
  panel.selection = nil
  #expect(panel.inlineReturnLabel == nil)
  panel.selection = answer.id
  panel.command = answer.provider
  #expect(panel.inlineReturnLabel == nil)
  panel.command = nil
  panel.actionsTitle = "Actions"
  #expect(panel.inlineReturnLabel == nil)
  panel.actionsTitle = nil
  panel.returnLabel = "Copy the complete answer"
  #expect(panel.inlineReturnLabel == nil)
  panel.returnLabel = nil
  #expect(panel.inlineReturnLabel == nil)
}

@Test func answerMetricsAreOptionalAndBounded() throws {
  func decode(_ metrics: String, prominent: Bool = true) throws -> Row {
    let source = #"""
      {"id":"a","title":"Answer","subtitle":"Offline","prominent":\#(prominent),
       "metrics":\#(metrics),"actions":[{"type":"copy","text":"42"}]}
      """#
    return try JSONDecoder().decode(Row.self, from: Data(source.utf8))
  }
  let metric = #"{"label":"Wind","value":"5 km/h","icon":"wind"}"#
  let five = "[" + Array(repeating: metric, count: 5).joined(separator: ",") + "]"
  let row = try decode(five)
  #expect(row.metrics?.count == 4)
  #expect(try JSONDecoder().decode(Row.self, from: JSONEncoder().encode(row)) == row)
  #expect(try decode(five, prominent: false).metrics == nil)
  #expect(try decode(#"[{"label":"Wind","value":"one\ntwo"}]"#).metrics?.isEmpty == true)
  let malformed = try decode(#"[{"label":17}]"#)
  #expect(malformed.metrics == nil && malformed.subtitle == "Offline")
  #expect(malformed.actions == [.copy("42")])
}
