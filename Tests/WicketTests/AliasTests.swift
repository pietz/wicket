import Foundation
import Testing

@testable import WicketApp

@MainActor @Test func aliasEditorSetsRenamesAndClearsWithoutRunningTheCommand() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = try extensionFolder(
    root, name: "calendar", script: #"cat >>log.jsonl; echo '{"items":[]}'"#,
    fields: ["name": "Calendar"])
  let model = LauncherModel.testing(in: root)
  let surface = RecordingSurface()
  let nav = model.navigator
  nav.surface = surface
  try Data(#"{"aliases":{"cb":"wicket://clipboard"},"future":{"key":true}}"#.utf8).write(to: model.store.url)
  model.store.load()
  await model.extensions.reload()
  nav.input = "Calendar"
  await nav.settled()
  let command = try #require(nav.selected)
  func edit(_ label: String) throws {
    nav.toggleActions()
    nav.runRow(try #require(nav.results.first { $0.row.title == label }))
    #expect(nav.focusedPageField == "alias")
  }
  func save(_ name: String) {
    nav.editPageText("alias", to: name, turn: nav.pageTurn)
    nav.run()
  }
  try edit("Set Alias…")
  nav.editPageText("alias", to: "cancelled", turn: nav.pageTurn)
  #expect(nav.escape())
  await nav.settled()
  #expect(nav.selected == command && model.configuration.aliases["cancelled"] == nil)
  try edit("Set Alias…")
  save("two words")
  #expect(nav.actionProblem?.contains("one word") == true)
  save("CB")
  #expect(nav.actionProblem?.contains("Clipboard") == true)
  save(" AG ")
  await nav.settled()
  #expect(nav.command == nil && nav.selected == command && nav.input == "Calendar")
  #expect(model.configuration.aliases["ag"] == "wicket://calendar")
  nav.input = "aG"
  await nav.settled()
  #expect(nav.selected == command)
  try edit("Edit Alias…")
  #expect(nav.page?.fields["alias"]?.value == "ag")
  save("calx")
  await nav.settled()
  #expect(model.configuration.aliases == ["cb": "wicket://clipboard", "calx": "wicket://calendar"])
  nav.go(SettingsCommand.address("aliases"))
  nav.runRow(try #require(nav.results.first { $0.row.title == "Calendar" }))
  save("")
  #expect(model.configuration.aliases == ["cb": "wicket://clipboard"])
  let disabled = try #require(nav.results.first { $0.row.title == "Clipboard" })
  #expect(disabled.row.subtitle == "Unavailable")
  nav.runRow(disabled)
  save("")
  #expect(model.configuration.aliases.isEmpty)
  let json = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: model.store.url))
  #expect(json["future"]["key"] == .bool(true) && json["aliases"] == .null)
  #expect(try requests(in: folder).isEmpty)
  await model.finish()
}

@MainActor @Test func aliasTakesPrecedenceOverNamesPatternsAndKeywordsOnlyOnExactMatch() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = try extensionFolder(
    root, name: "calendar", script: #"cat >>log.jsonl; echo '{"items":[]}'"#,
    fields: ["name": "Calendar"])
  _ = try extensionFolder(root, name: "ag", script: answering("Pattern"), fields: ["match": "^ag$"])
  let model = LauncherModel.testing(in: root)
  let surface = RecordingSurface()
  let nav = model.navigator
  nav.surface = surface
  var config = Configuration()
  config.aliases = ["ag": "wicket://calendar", "cb": "wicket://clipboard", "zz": "wicket://removed"]
  try config.save(at: model.store.url)
  model.store.load()
  await model.extensions.reload()
  for input in ["a", "cb", "zz", "a g"] {
    nav.input = input
    await nav.settled()
    #expect(model.root.strongReason?.hasPrefix("alias:") != true)
  }
  nav.input = "ag"
  await nav.settled()
  #expect(nav.selected?.provider == "extension:calendar")
  #expect(nav.results.contains { $0.row.title == "Pattern" })
  nav.input = "AG  Weekly Sync"
  await nav.settled()
  #expect(nav.selected?.provider == "extension:calendar")
  #expect(nav.selected?.keywordArgument?.text == " Weekly Sync")
  #expect(nav.selected?.keywordArgument?.keyword == "AG")
  #expect(try requests(in: folder).isEmpty)
  nav.run()
  await nav.settled()
  let request = try #require(try requests(in: folder).first)
  #expect(request.action == "submit" && request.fields["query"] == " Weekly Sync")
  await model.finish()
}

@MainActor @Test func aliasPinsAnItemOutsideTheFuzzyLimitAndKeepsItsOwnAction() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let items = (0...ExtensionCommand.rootItems).map { n in
    ["id": String(n), "title": "Move \(n)", "actions": [["type": "copy", "text": String(n)]]] as [String: Any]
  }
  _ = try extensionFolder(root, name: "moves", fields: ["items": items])
  let model = LauncherModel.testing(in: root)
  let nav = model.navigator
  let surface = RecordingSurface()
  nav.surface = surface
  let last = String(ExtensionCommand.rootItems)
  var config = Configuration()
  config.aliases = ["move": "wicket://moves?item=" + last]
  try config.save(at: model.store.url)
  model.store.load()
  await model.extensions.reload()
  nav.input = "move"
  await nav.settled()
  #expect(nav.selected?.row.id == "item:" + last)
  #expect(nav.results.filter { $0.row.id == "item:" + last }.count == 1)
  #expect(surface.effects.isEmpty)
  nav.run()
  #expect(surface.effects.contains(.run(.copy(last), from: nav.selected)))
  nav.input = "move text"
  await nav.settled()
  #expect(model.root.strongReason?.hasPrefix("alias:") != true)
  await model.finish()
}

@MainActor @Test func aliasQuicklinkAndClipboardHaveTheSameArgumentsInPanelAndCLI() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  try saveProviders([.init("extension:links-search"), .init("clipboard")], in: root)
  let file = ConfigurationFile(url: root.appending(path: "config.json"))
  let github = [
    "title": "Search GitHub", "id": "github", "keyword": "git", "url": "https://github.com/search?q={query}",
  ]
  try file.set("links-search", to: ["searches": [github]], in: "extensions")
  try file.set(
    "aliases", to: ["gh": "wicket://links-search?entry=searches/github", "cb": "wicket://clipboard"])
  let model = LauncherModel.testing(in: root, official: true)
  model.store.load()
  await model.extensions.reload()
  for (input, provider, id) in [
    ("gh Swift", "extension:links-search", "entry:searches/github"), ("cb Swift", "clipboard", "open"),
  ] {
    model.navigator.input = input
    await model.navigator.settled()
    let selected = try #require(model.navigator.selected)
    #expect(selected.provider == provider && selected.row.id == id)
    #expect(selected.keywordArgument?.text == "Swift")
    let (status, json) = try await cli(root, ["--query", input])
    let first = try #require(json["items"].array.first)
    #expect(status == 0 && first["provider"].string == provider)
    #expect(
      first["row"] == (try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(selected.row))))
  }
  let command = try #require(model.extensions.commands["extension:links-search"])
  let list = try #require(command.manifest.settings.compactMap(\.list).first { $0.name == "searches" })
  try file.changeEntry(in: list, folder: "links-search", id: "github", values: nil)
  #expect(try Configuration.load(at: file.url).aliases == ["cb": "wicket://clipboard"])
  await model.finish()
}

@Test func aliasEditsRespectConcurrentChangesAndRejectAmbiguousBindings() throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let file = ConfigurationFile(url: root.appending(path: "config.json"))
  try Configuration().save(at: file.url)
  let target = HotkeyTarget(target: "clipboard")
  try file.setAlias("cb", for: target, replacing: nil)
  #expect(throws: FormProblem.self) { try file.setAlias("other", for: target, replacing: nil) }
  #expect(throws: FormProblem.self) {
    try file.setAlias("CB", for: HotkeyTarget(target: "settings"), replacing: nil)
  }
  for aliases in [
    ["two words": "wicket://settings"], ["c": "wicket://clipboard", "C": "wicket://settings"],
    ["cb": "wicket://clipboard", "other": "wicket://clipboard"], ["bad": "wicket://clipboard?input=text"],
    ["bad": "https://example.com"],
  ] {
    let error = try #require(throws: DecodingError.self) { try file.set("aliases", to: aliases) }
    #expect(aliases.keys.contains { decodingMessage(error).contains($0.debugDescription) })
  }
  #expect(try Configuration.load(at: file.url).aliases == ["cb": "wicket://clipboard"])
}
