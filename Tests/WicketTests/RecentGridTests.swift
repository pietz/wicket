import Foundation
import Testing

@testable import WicketApp

@MainActor @Test func recentGridMovesStableIDsWithoutLeakingInputOrLosingSectionHeadings() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appending(path: "usage.json")
  let history = UsageHistory(url: file)
  let model = LauncherModel(history: history, folder: folder)
  let surface = RecordingSurface()
  let nav = model.navigator
  nav.surface = surface
  let script = #"""
    cat >/dev/null
    cat <<'JSON'
    {"layout":"grid","items":[
      {"id":"a","section":"Colors","title":"Red","icon":"🔴","actions":[{"type":"copy","text":"one"}]},
      {"id":"b","title":"Blue","icon":"🔵","actions":[{"type":"copy","text":"two"}]},
      {"id":"c","section":"More","title":"Green","icon":"🟢","actions":[{"type":"copy","text":"three"}]},
      {"id":"d","title":"Orange","icon":"🟠","actions":[{"type":"copy","text":"four"}]}
    ]}
    JSON
    """#
  for id in ["colors", "other"] {
    _ = try extensionFolder(folder, name: id, script: script, fields: ["recentItems": true])
  }
  await model.extensions.reload()
  nav.go(Address(id: "extension:colors"))
  await nav.settled()
  let original = nav.results
  try #require(original.count == 4)
  nav.input = "personal-query"
  await nav.settled()
  nav.record(original[0])
  nav.record(original[2])
  nav.refresh()
  await nav.settled()
  #expect(nav.results.map(\.id) == original.map(\.id))
  nav.input = ""
  await nav.settled()
  #expect(nav.results.map(\.row.id) == ["c", "a", "b", "d"])
  #expect(nav.results.map(\.row.section) == ["Recent", nil, "Colors", "More"])
  #expect(nav.selected?.id == original[2].id)
  #expect(nav.returnAction == original[2].row.actions.first)
  #expect(nav.command?.context?.view.items.map(\.id) == ["a", "b", "c", "d"])
  nav.go(Address(id: "extension:other"))
  await nav.settled()
  #expect(nav.results.map(\.row.id) == ["a", "b", "c", "d"])
  await model.finish()
  let stored = try String(contentsOf: file, encoding: .utf8)
  #expect(!stored.contains("personal-query") && !stored.contains("colors"))
  #expect(
    CollectionLayout.promotingRecentItems(original, using: UsageStore.load(from: file)).first?.id
      == original[2].id)
}

@Test func recentPicksStaySeparateFromItemsWithoutHeadings() {
  let rows = ["a", "b", "c", "d"].map {
    Result(provider: "extension:colors", row: Row(id: $0, title: $0, actions: []))
  }
  var usage = UsageStore()
  usage.record("grid:" + rows[2].id, now: Date())
  let promoted = CollectionLayout.promotingRecentItems(rows, using: usage)
  let grid = CollectionLayout(.grid, rows: promoted)
  #expect(grid.lines.map(\.heading) == ["Recent", "Other"])
  #expect(grid.lines.map(\.rows) == [0..<1, 1..<4])
}
