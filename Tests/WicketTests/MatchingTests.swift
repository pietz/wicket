import Foundation
import Testing

@testable import WicketApp

private let names = [
  "Safari", "Visual Studio Code", "Xcode", "Terminal", "System Settings", "App Store",
  "AirPort Utility", "Activity Monitor", "Accessibility Inspector", "1Password", "OrbStack",
  "BBEdit", "Calculator", "Calendar", "Finder", "Mail", "Maps", "Messages", "Music", "Notes",
  "Preview", "Photos", "Simulator", "Screenshot", "Script Editor", "Google Chrome", "Zed",
  "Microsoft Excel", "Microsoft Word", "Font Book", "FaceTime", "Disk Utility",
]
func row(_ title: String) -> Row { Row(id: title, title: title, actions: []) }
private let index = SearchIndex(names.map(row))
/// The app rows in the order the launcher lists them: the index filters, `Ranking.compose` orders.
private func search(
  _ index: SearchIndex, _ input: String, usage: UsageStore = UsageStore(), now: Date = Date()
)
  -> [Row]
{
  let query = SearchQuery(input)
  return Ranking.compose(
    query: query, names: [.init(provider: "apps", kind: .app, matches: index.scored(query))],
    patterns: [:], extensions: [:],
    problems: [:], usage: usage, now: now
  ).results.filter { $0.provider == "apps" }.map(\.row)
}

// Corpus ported from the first Wicket's RankingTests.
@Test(arguments: [
  ("saf", "Safari"), ("vsc", "Visual Studio Code"), ("code", "Visual Studio Code"),
  ("term", "Terminal"), ("sys", "System Settings"), ("set", "System Settings"),
  ("ap", "App Store"), ("stack", "OrbStack"), ("edit", "BBEdit"), ("pass", "1Password"),
  ("chrome", "Google Chrome"), ("calc", "Calculator"), ("cale", "Calendar"), ("xcode", "Xcode"),
  ("ZED", "Zed"), ("vs code", "Visual Studio Code"), ("code visual", "Visual Studio Code"),
  ("am", "Activity Monitor"),
])
func topResult(query: String, expected: String) {
  #expect(search(index, query).first?.title == expected)
}

@Test func emptyQueryTotalsSurviveReload() throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appending(path: "usage.json")
  let now = Date.now
  var store = UsageStore()
  store.record("apps:Notes", query: "no", now: now)
  store.record("apps:Notes", query: "note", now: now.addingTimeInterval(-UsageStore.halfLife))
  store.record("apps:Mail", query: "mail", now: now)
  try store.save(to: file)
  let loaded = UsageStore.load(from: file)
  #expect(loaded.frecency("apps:Notes", now: now) == 1.5)
  #expect(loaded.frecency("apps:Mail", now: now) == 1)
  #expect(
    search(SearchIndex([row("Mail"), row("Notes")]), "", usage: loaded, now: now).first?.title == "Notes")
}

@Test func rejectsScatteredAndMissingLetters() {
  #expect(search(index, "safz").isEmpty)
  #expect(!search(index, "aio").contains { $0.title == "Calculator" })
  #expect(search(index, "qqq").isEmpty)
}

@Test func diacriticsWidthAndAliases() {
  let localized = SearchIndex([
    Row(id: "Systemeinstellungen", title: "Systemeinstellungen", actions: [], keywords: ["System Settings"]),
    row("Café Menu"),
  ])
  #expect(
    search(localized, "system settings").first?.title == "Systemeinstellungen")
  #expect(search(localized, "cafe").first?.title == "Café Menu")
  #expect(Fold.query("ＣＡＦÉ") == Fold.query("cafe"))
}

@Test func usageLearnsOnlyTheInputYouPicked() {
  let index = SearchIndex(["Mail", "Maps", "Messages"].map(row))
  var usage = UsageStore()
  usage.record("apps:Messages", query: "M", now: Date())
  #expect(search(index, "m", usage: usage).first?.title == "Messages")
  #expect(search(index, "ma", usage: usage).first?.title == "Mail")
  // The empty input counts use under every input.
  #expect(search(index, "", usage: usage).first?.title == "Messages")
}

@Test func recentUseBreaksEqualFrequency() {
  let now = Date()
  let index = SearchIndex(["Mail", "Maps"].map(row))
  var usage = UsageStore()
  usage.record("apps:Mail", query: "m", now: now.addingTimeInterval(-UsageStore.halfLife))
  usage.record("apps:Maps", query: "m", now: now)
  #expect(search(index, "m", usage: usage, now: now).first?.title == "Maps")
}

@Test func frecencyDecayAndPruning() {
  var store = UsageStore()
  let start = Date(timeIntervalSince1970: 0)
  store.record("a", now: start)
  store.record("a", now: start)
  #expect(store.frecency("a", now: start) == 2)
  #expect(abs(store.frecency("a", now: start.addingTimeInterval(UsageStore.halfLife)) - 1) < 1e-9)
  #expect(store.frecency("a", now: start.addingTimeInterval(-100)) == 2)
  store.prune(now: start.addingTimeInterval(UsageStore.halfLife * 20))
  #expect(store.entries.isEmpty)
}

@Test func usagePersistsAndSeparatesKeys() throws {
  let url = FileManager.default.temporaryDirectory.appending(
    path: UUID().uuidString + "/usage.json")
  defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
  var store = UsageStore()
  store.record("apps:Mail", query: "m a", now: Date())
  store.record("apps:Ma", query: "il", now: Date())
  try store.save(to: url)
  let loaded = UsageStore.load(from: url)
  #expect(loaded.entries == store.entries)
  #expect(loaded.frecency("apps:Mail", query: "MA", now: Date()) > 0.99)
  #expect(loaded.frecency("other:Mail", query: "ma", now: Date()) == 0)
  try Data("broken".utf8).write(to: url)
  #expect(UsageStore.load(from: url).entries.isEmpty)
}

@Test func theItemLimitKeepsAStrongerTierOverManyReorderedMatches() {
  let rows = (1...20).map { row("Form Tax \($0)") } + [row("Archived Tax Form 2026")]
  let best = SearchIndex(rows).best(SearchQuery("tax form"), limit: 20)
  #expect(best.count == 20 && best.first?.row.title == "Archived Tax Form 2026")
}

@Test func usageMigratesOnlyRecognizedPicksAfterAPrivateWrite() throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let legacy = root.appending(path: "usage.json")
  let directory = root.appending(path: "private")
  let file = directory.appending(path: "usage.json")
  let now = Date()
  let safari = "apps:/Applications/Safari.app"
  let document = "files:/Users/example/private-document"
  let shell = Result(provider: "extension:shell", row: row("sensitive-command")).id
  var old: [String: UsageStore.Entry] = [:]
  for pair in [[safari, "sa"], [document, "privatedoc"], [shell, "secretargument"], ["other:id", "sa"]] {
    old[String(decoding: try JSONEncoder().encode(pair), as: UTF8.self)] = .init(score: 2, at: now)
  }
  let data = try JSONEncoder().encode(old)
  try data.write(to: legacy)
  let manager = FileManager.default
  try manager.createSymbolicLink(at: directory, withDestinationURL: root)
  _ = UsageStore.load(from: file, legacy: legacy)
  #expect(try Data(contentsOf: legacy) == data)
  try manager.removeItem(at: directory)
  try manager.createDirectory(at: directory, withIntermediateDirectories: false)
  _ = UsageStore.load(from: file, legacy: legacy)
  #expect(!manager.fileExists(atPath: legacy.path))
  let loaded = UsageStore.load(from: file)
  #expect(loaded.frecency(safari, query: "SA", now: now) == 2)
  #expect(loaded.frecency(document, now: now) == 2)
  #expect(loaded.frecency(shell, now: now) == 0)
  #expect(loaded.frecency("other:id", now: now) == 0)
  let json = try String(contentsOf: file, encoding: .utf8)
  for text in ["Safari", "private-document", "privatedoc", "secretargument", "sensitive-command"] {
    #expect(!json.contains(text))
  }
  for (url, mode) in [(directory, 0o700), (file, 0o600), (directory.appending(path: "usage.key"), 0o600)] {
    let attributes = try manager.attributesOfItem(atPath: url.path)
    #expect(attributes[.posixPermissions] as? Int == mode)
  }
  var another = UsageStore()
  another.record(safari, query: "sa", now: now)
  #expect(Set(loaded.entries.keys).isDisjoint(with: another.entries.keys))
}

@Test func incompatibleUsageRemainsUntouchedEvenAfterNewPicks() throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let legacy = root.appending(path: "usage.json")
  let file = root.appending(path: "private/usage.json")
  let entry = UsageStore.Entry(score: 1, at: .now)
  let pair = #"["apps:Safari","sa"]"#
  for old in [[:], ["apps:Safari": entry], [pair: entry, "raw": entry]] {
    let data = try JSONEncoder().encode(old)
    try data.write(to: legacy)
    var store = UsageStore.load(from: file, legacy: legacy)
    #expect(store.frecency("apps:Safari", now: .now) == 0)
    store.record("apps:Mail", query: "m", now: .now)
    try store.save(to: file)
    #expect(try Data(contentsOf: legacy) == data)
  }
}
