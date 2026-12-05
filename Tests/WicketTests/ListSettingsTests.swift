import Foundation
import Testing

@testable import WicketApp

private let linksID = "extension:links-search"

@Test func listFieldDefaultsPrefillOnlyNewEntriesAndYieldToSuppliedValues() throws {
  let data = Data(
    #"""
    {"name":"Example","contract":2,"command":["./main"],"settings":[{"name":"saved","type":"list","description":"Saved","fields":[
      {"name":"width","type":"number","description":"Width","min":10,"max":100,"default":50},
      {"name":"enabled","type":"bool","description":"Enabled"},
      {"name":"kind","type":"choice","description":"Kind","options":["a","b"],"default":"b","optional":true},
      {"name":"source","type":"text","description":"Source","hidden":true,"default":"settings"}]}]}
    """#.utf8)
  let list = try #require(JSONDecoder().decode(ExtensionManifest.self, from: data).settings.first?.list)
  let add = list.valuesForNewEntry([:])
  #expect(add == ["width": "50", "enabled": "false", "kind": "b", "source": "settings"])
  #expect(list.addable && list.missingHidden([:]).isEmpty)
  #expect(list.missingHidden(["source": ""]) == ["source"])
  #expect(!list.accepts([:]) && list.accepts(add))
  let capture = list.valuesForNewEntry(["width": "33.33"])
  #expect(capture["width"] == "33.33")
  #expect(capture["kind"] == "b")
  let invalid = String(decoding: data, as: UTF8.self).replacingOccurrences(
    of: "\"default\":50", with: "\"default\":5")
  #expect(throws: (any Error).self) {
    try JSONDecoder().decode(ExtensionManifest.self, from: Data(invalid.utf8))
  }
}

@Test func aListUsesTypedFieldsAndSubstitutesEachStringOnce() throws {
  let data = Data(
    #"""
    {"name":"Example","settings":[{"name":"saved","type":"list","description":"Saved",
      "fields":[{"name":"name","type":"text","description":"Name"},
                {"name":"count","type":"number","description":"Count"},
                {"name":"enabled","type":"bool","description":"Enabled"},
                {"name":"kind","type":"choice","description":"Kind","options":["a","b"]},
                {"name":"keyword","type":"text","description":"Keyword","optional":true}],
      "item":{"id":"ignored","title":"{name}","keywords":["a","{keyword}"],
        "actions":[{"type":"run","extension":"example","fields":{"body":"{name}: {count} / {query}"}}]}
    }]}
    """#.utf8)
  let manifest = try JSONDecoder().decode(ExtensionManifest.self, from: data)
  let list = try #require(manifest.settings.first?.list)
  let name = "Name with {count}, quotes \"and\"\nnewlines"
  let values = ["id": "my-item", "name": name, "count": "5", "enabled": "false", "kind": "a"]
  #expect(list.accepts(values))
  for (field, value) in [("name", ""), ("count", "five"), ("enabled", "TRUE"), ("kind", "c")] {
    #expect(!list.accepts(values.merging([field: value]) { _, replacement in replacement }))
  }
  let row = try #require(list.row(values))
  #expect(row.id == "my-item" && row.entryList == "saved")
  #expect(row.title == name && row.keywords == ["a"])
  #expect(row.actions == [.run(Address(extensionName: "example", fields: ["body": name + ": 5 / {query}"]))])
  for (from, to) in [
    (#""name":"name""#, #""name":"id""#),
    (#""type":"number""#, #""type":"list""#),
    (#""name":"keyword""#, #""name":"count""#),
    (#""type":"run""#, #""type":"typo""#),
  ] {
    let invalid = try #require(String(data: data, encoding: .utf8)).replacingOccurrences(of: from, with: to)
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(ExtensionManifest.self, from: Data(invalid.utf8))
    }
  }
}

@MainActor @Test func savedTextRulesApplyToFormsWritesAndReads() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let message = "Use two capital letters, a hyphen and four digits."
  _ = try extensionFolder(
    root, name: "work-orders",
    fields: [
      "settings": [
        [
          "name": "orders", "type": "list", "description": "Work Orders",
          "fields": [
            [
              "name": "code", "type": "text", "description": "Order code",
              "validation": ["pattern": "[A-Z]{2}-[0-9]{4}", "message": message],
            ]
          ],
          "item": ["title": "{code}", "actions": [["type": "copy", "text": "{code}"]]],
        ]
      ]
    ])
  let model = LauncherModel.testing(in: root)
  let nav = model.navigator
  let surface = RecordingSurface()
  nav.surface = surface
  model.store.start(watching: false)
  await model.extensions.reload()
  let command = try #require(model.extensions.commands["extension:work-orders"])
  let list = try #require(command.manifest.settings.first?.list)
  let writer = ConfigurationFile(url: model.store.url)
  let code = "xAB-1234"
  #expect(throws: FormProblem.self) {
    try writer.changeEntry(
      in: list, folder: "work-orders", id: "first", values: ["code": code], inserting: true)
  }
  try writer.set("work-orders", to: ["orders": [["id": "first", "code": code]]], in: "extensions")
  model.store.load()
  let configured = try #require(model.extensions.commands["extension:work-orders"])
  #expect(configured.items.isEmpty && configured.entryProblem?.contains(message) == true)
  #expect(configured.settings(model.configuration.extensions["work-orders"])["orders"]?.array.isEmpty == true)

  nav.go(SettingsCommand.listAddress("work-orders", "orders"))
  nav.runRow(try #require(nav.results.first { $0.row.title == code }))
  let turn = nav.pageTurn
  nav.focusPageText("setting-code", turn: turn)
  nav.editPageText("setting-code", to: "AB-1234x", turn: turn)
  nav.run()
  #expect(model.problem == message && surface.presentation.focusedPageField == "setting-code")
  #expect(nav.pageTurn == turn && nav.page?.fields["setting-code"]?.value == "AB-1234x")
  nav.editPageText("setting-code", to: "AB-1234", turn: turn)
  nav.run()
  #expect(model.configuration.extensions["work-orders"]?["orders"].array.first?["code"] == .string("AB-1234"))
  #expect(model.extensions.commands["extension:work-orders"]?.items.first?.title == "AB-1234")
  await model.finish()
}

@MainActor @Test func listSettingsIsolateMalformedDataAndPublishValidEntriesWithoutRunningAProgram()
  async throws
{
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let records: [String: Any] = [
    "name": "records", "type": "list", "description": "Records",
    "fields": [["name": "title", "type": "text", "description": "Title"]],
    "item": ["title": "{title}", "actions": [["type": "copy", "text": "{title}"]]],
  ]
  let folder = try extensionFolder(
    root, name: "echo", script: "cat >> log.jsonl; echo '{\"items\":[]}'",
    fields: ["settings": [records]])
  _ = try extensionFolder(root, name: "broken", fields: ["settings": [records]])
  _ = try extensionFolder(root, name: "malformed", fields: ["settings": [records]])
  let model = LauncherModel.testing(in: root)
  try Data(
    #"""
    {"textSize":"small","extensions":{
      "echo":{"records":[{"id":"valid","title":"Entry Title"},17,{"id":"valid","title":"Duplicate"}]},
      "broken":{"records":"bad"},"malformed":false}}
    """#.utf8
  ).write(to: model.store.url)
  model.store.start(watching: false)
  await model.extensions.reload()
  #expect(model.store.problem == nil && model.configuration.textSize == .small)
  #expect(model.extensions.problems["extension:echo"]?.settings?.contains("entry 2") == true)
  #expect(model.extensions.problems["extension:broken"]?.settings?.contains("must be an array") == true)
  #expect(model.extensions.problems["extension:malformed"]?.settings?.contains("must be an object") == true)
  let navigator = model.navigator
  let surface = RecordingSurface()
  navigator.surface = surface
  navigator.input = "Entry Title"
  await navigator.settled()
  let row = try #require(navigator.results.first)
  let target = HotkeyTarget(target: "extension:echo", item: "valid", entryList: "records")
  #expect(row.row.id == "entry:records/valid")
  #expect(navigator.hotkeyTarget(of: row) == target)
  #expect(try requests(in: folder).isEmpty)

  navigator.toggleActions(row)
  let edit = try #require(navigator.results.first { $0.row.title == "Edit in Settings…" })
  navigator.run(edit.row.actions.first)
  #expect(navigator.viewTitle == "Extensions › echo")
  #expect(navigator.selectedTarget == "#row:setting-records/valid")
  #expect(navigator.results.contains { $0.row.title == "Needs repair" })
  #expect(surface.effects.isEmpty)

  navigator.go(Address(extensionName: "echo"))
  await navigator.settled()
  #expect(
    try requests(in: folder).first?.settings["records"]
      == .array([
        .object(["id": .string("valid"), "title": .string("Entry Title")])
      ]))
  await model.finish()
}

@MainActor @Test func deletingAnEntryRemovesItsBindingButTrashingTheExtensionKeepsSettings() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let folder = try extensionFolder(
    root, name: "local",
    fields: [
      "settings": [
        [
          "name": "saved", "type": "list", "description": "Saved",
          "fields": [["name": "title", "type": "text", "description": "Title"]],
          "item": ["title": "{title}", "actions": [["type": "copy", "text": "{title}"]]],
        ]
      ]
    ])
  let model = LauncherModel.testing(in: root)
  model.store.start(watching: false)
  await model.extensions.reload()
  let entry = HotkeyTarget(target: "extension:local", item: "one", entryList: "saved")
  let other = HotkeyTarget(target: "extension:local", item: "two", entryList: "saved")
  #expect(
    model.store.change {
      try $0.set(
        "local", to: ["saved": [["id": "one", "title": "One"], ["id": "two", "title": "Two"]]],
        in: "extensions")
    })
  model.store.bind(try Shortcut("ctrl+option+1"), to: entry)
  model.store.bind(try Shortcut("ctrl+option+2"), to: other)
  let nav = model.navigator
  nav.go(SettingsCommand.listAddress("local", "saved", entry: "one"))
  let one = try #require(nav.selected)
  nav.toggleActions(one)
  let delete = try #require(nav.results.first { $0.row.title == "Delete" }?.row.actions.first)
  nav.run(delete)
  #expect(nav.page?.confirmation?.destructive == true)
  #expect(nav.selectedTarget == "#cancel")
  nav.run()
  #expect(model.configuration.hotkeys.map(\.target) == [entry, other])
  #expect(nav.selectedTarget == "#row:setting-saved/one")
  nav.toggleActions(one)
  nav.run(delete)
  try confirmSettingsAction(in: nav)
  #expect(model.configuration.hotkeys.map(\.target) == [other])
  #expect(model.extensions.commands["extension:local"]?.item(for: entry) == nil)
  #expect(model.store.change { try $0.setProvider("extension:local", enabled: false) })
  let saved = try Data(contentsOf: model.store.url)
  try FileManager.default.createDirectory(
    at: root.appending(path: "trash"), withIntermediateDirectories: true)
  model.extensions.moveToTrash = {
    try FileManager.default.moveItem(at: $0, to: root.appending(path: "trash/local"))
  }
  nav.go(SettingsCommand.extensionAddress("extension:local"))
  let trash = try #require(nav.results.first { $0.row.title == "Move to Trash…" }?.row.actions.first)
  nav.run(trash)
  #expect(nav.page?.confirmation?.body.contains("You can restore the extension from the Trash.") == true)
  try confirmSettingsAction(in: nav)
  await model.extensions.reload()
  #expect(
    model.extensions.commands["extension:local"] == nil
      && !FileManager.default.fileExists(atPath: folder.path))
  #expect(try Data(contentsOf: model.store.url) == saved)
  try FileManager.default.moveItem(at: root.appending(path: "trash/local"), to: folder)
  await model.extensions.reload()
  #expect(model.extensions.commands["extension:local"]?.item(for: other)?.title == "Two")
  #expect(!model.configuration.isEnabled("extension:local", extensions: model.extensions.ids))
  #expect(model.configuration.hotkeys.map(\.target) == [other])
  await model.finish()
}

@MainActor @Test func saveActionsPrefillOnlyAListOwnedByTheSubmittingProgram() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let response = #"{"items":[],"actions":[{"type":"save","setting":"moves","values":{"title":"Captured"}}]}"#
  let list =
    [
      "name": "moves", "type": "list", "description": "Moves", "editable": false,
      "fields": [["name": "title", "type": "text", "description": "Title"]],
    ] as [String: Any]
  _ = try extensionFolder(
    root, name: "owner", script: "echo '\(response)'", fields: ["settings": [list]])
  _ = try extensionFolder(root, name: "other", script: "echo '\(response)'")
  let model = LauncherModel.testing(in: root)
  model.store.start(watching: false)
  await model.extensions.reload()
  let surface = RecordingSurface()
  model.navigator.surface = surface
  model.navigator.runHidden(Address(extensionName: "owner", action: "capture"), from: nil)
  await model.navigator.settled()
  #expect(model.navigator.viewTitle == "Extensions › owner › Add Entry")
  #expect(model.navigator.page?.fields["setting-title"]?.value == "Captured")
  #expect(model.configuration.extensions["owner"] == nil)

  let turn = model.navigator.pageTurn
  model.navigator.runHidden(Address(extensionName: "other", action: "capture"), from: nil)
  await model.navigator.settled()
  #expect(model.navigator.pageTurn == turn)
  #expect(model.navigator.actionProblem?.contains("its own extension") == true)
  model.navigator.run()
  #expect(model.navigator.viewTitle == "Extensions › owner")
  #expect(model.navigator.results.contains { $0.row.title == "Captured" })
  #expect(!model.navigator.results.contains { $0.row.title == "Add Entry" })
  #expect(model.navigator.escape() && model.navigator.command == nil)
  let foreign = response.replacingOccurrences(of: #""setting""#, with: #""extension":"owner","setting""#)
  #expect(throws: DecodingError.self) {
    try JSONDecoder().decode(ProviderView.self, from: Data(foreign.utf8))
  }
  await model.finish()
}

@MainActor @Test func aSubmittedSaveResponseTakesPrecedenceOverMatchingSavedEntries() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  _ = try extensionFolder(
    root, name: "notes",
    script: #"echo '{"items":[],"actions":[{"type":"save","setting":"notes","values":{"title":"Draft"}}]}'"#,
    fields: [
      "submit": true,
      "settings": [
        [
          "name": "notes", "type": "list", "description": "Notes",
          "fields": [["name": "title", "type": "text", "description": "Title"]],
          "item": ["title": "{title}", "actions": [["type": "copy", "text": "{title}"]]],
        ]
      ],
    ])
  let model = LauncherModel.testing(in: root)
  model.store.start(watching: false)
  #expect(
    model.store.change {
      try $0.set("notes", to: ["notes": [["id": "old", "title": "Draft"]]], in: "extensions")
    })
  await model.extensions.reload()
  let surface = RecordingSurface()
  let nav = model.navigator
  nav.surface = surface
  nav.go(Address(extensionName: "notes", input: "Draft"), submitted: true)
  await nav.settled()
  #expect(nav.viewTitle == "Extensions › notes › Add Entry")
  #expect(nav.page?.fields["setting-title"]?.value == "Draft")
  await model.finish()
}

@MainActor @Test func reopeningQuicklinksWithItsHotkeyRestoresLiveFiltering() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let model = LauncherModel.testing(in: root, official: true)
  model.store.start(watching: false)
  #expect(
    model.store.change {
      try $0.set(
        "links-search",
        to: [
          "links": [
            ["id": "docs", "title": "Docs", "url": "https://example.com/docs"],
            ["id": "status", "title": "Status", "url": "https://example.com/status"],
          ],
          "searches": [
            ["id": "site", "title": "Site", "keyword": "site", "url": "https://example.com/?q={query}"]
          ],
        ], in: "extensions")
    })
  await model.extensions.reload()
  let nav = model.navigator
  let surface = RecordingSurface()
  nav.surface = surface
  model.press(HotkeyTarget(target: linksID, item: "site", entryList: "searches"))
  await nav.settled()
  #expect(nav.command?.promptedRun != nil)
  model.press(HotkeyTarget(target: linksID))
  await nav.settled()
  #expect(nav.results.contains { $0.row.title == "Status" })
  nav.editInput("Docs")
  await nav.settled()
  #expect(nav.results.filter { $0.row.entryList == "links" }.map(\.row.title) == ["Docs"])
  await model.finish()
}

@MainActor @Test func quicklinksEmptyRowOpensSettingsWithAddBookmarkSelected() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let model = LauncherModel.testing(in: root, official: true)
  await model.extensions.reload()
  let surface = RecordingSurface()
  model.navigator.surface = surface
  model.navigator.go(Address(id: linksID, link: true))
  await model.navigator.settled()
  #expect(model.navigator.results.map(\.row.title) == ["Add a Quicklink…"])
  model.navigator.run()
  #expect(model.navigator.viewTitle == "Extensions › Quicklinks")
  #expect(model.navigator.selected?.row.title == "Add Bookmark")
  #expect(model.navigator.results.contains { $0.row.title == "Add Site Search" })
  #expect(surface.effects.isEmpty)
  await model.finish()
}

@MainActor @Test func entrySavesMergeWithAgentEditsAndValidateTheExpandedBookmarkURL() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let model = LauncherModel.testing(in: root, official: true)
  model.store.start(watching: false)
  await model.extensions.reload()
  let list = try #require(model.extensions.commands[linksID]?.manifest.settings.first?.list)
  #expect(list.entryName == "Bookmark")
  let file = ConfigurationFile(url: model.store.url)
  let original = ["id": "docs", "title": "Original", "url": "https://example.com/", "keyword": "docs"]
  try file.changeEntry(in: list, folder: "links-search", id: "docs", values: original, inserting: true)

  var saved = original
  saved["title"] = "Agent Title"
  saved["url"] = "https://example.org/"
  saved["future"] = "preserve"
  try file.set("links-search", to: ["links": [saved]], in: "extensions")
  var edited = original
  edited["title"] = "User Title"
  edited["keyword"] = nil
  try file.changeEntry(in: list, folder: "links-search", id: "docs", values: edited, original: original)
  let config = try Configuration.load(at: file.url)
  let value = try #require(config.extensions["links-search"]?["links"].array.first)
  #expect(value["title"].string == "User Title")
  #expect(value["url"].string == "https://example.org/")
  #expect(value["future"].string == "preserve" && value["keyword"] == .null)

  for url in ["example.com", "https:///path", "https://", "https://example.com/a b"] {
    let bad = ["id": "bad", "title": "Bad", "url": url]
    #expect(list.urlProblem(bad) != nil && list.row(bad) == nil)
    #expect(throws: FormProblem.self) {
      try file.changeEntry(in: list, folder: "links-search", id: "bad", values: bad, inserting: true)
    }
  }
  for url in ["https://example.com/", "mailto:hi@example.com", "custom:bookmark", "wicket://settings"] {
    let good = ["id": "good", "title": "Good", "url": url]
    #expect(list.urlProblem(good) == nil && list.row(good) != nil)
  }
  let bad = ["id": "relative", "title": "Relative", "url": "example.com"]
  try file.set("links-search", to: ["links": [bad]], in: "extensions")
  model.store.load()
  #expect(model.extensions.commands[linksID]?.items.isEmpty == true)
  #expect(model.extensions.problems[linksID]?.settings != nil)
  await model.finish()
}

@Test func aRequiredHiddenFieldRulesOutAddingByHandAndMustComeFromSave() throws {
  func list(_ hidden: String) throws -> SettingList {
    let data = Data(
      #"""
      {"name":"Example","command":["./main"],"contract":2,"settings":[{"name":"moves","type":"list","description":"Moves",
        "fields":[{"name":"title","type":"text","description":"Title"},
                  {"name":"definition","type":"text","description":"Definition",\#(hidden)}]}]}
      """#.utf8)
    return try #require(try JSONDecoder().decode(ExtensionManifest.self, from: data).settings.first?.list)
  }
  let required = try list(#""hidden":true"#)
  #expect(!required.addable)
  #expect(required.missingHidden(["title": "Left"]) == ["definition"])
  #expect(required.missingHidden(["title": "Left", "definition": "  "]) == ["definition"])
  #expect(required.missingHidden(["title": "Left", "definition": "{}"]).isEmpty)
  let optional = try list(#""hidden":true,"optional":true"#)
  #expect(optional.addable && optional.missingHidden(["title": "Left"]).isEmpty)
}

@MainActor @Test func editingAListEntryKeepsOtherOnDiskEditsAndRestoresItsSelection() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let model = LauncherModel.testing(in: root, official: true)
  model.store.start(watching: false)
  let original = ["id": "docs", "title": "Docs", "url": "https://example.com/docs"]
  func write(_ entry: [String: String]) throws {
    try ConfigurationFile(url: model.store.url).set(
      "links-search", to: ["links": [entry]], in: "extensions")
  }
  try write(original)
  model.store.load()
  await model.extensions.reload()
  let nav = model.navigator
  nav.go(SettingsCommand.extensionAddress(linksID))
  let row = try #require(nav.results.first { $0.row.id == "#row:setting-links/docs" })
  nav.select(row.id)
  nav.run()
  #expect(nav.viewTitle == "Extensions › Quicklinks › Edit Bookmark")
  #expect(nav.focusedPageField == "setting-title")
  #expect(nav.escape() && nav.focusedPageField == nil)
  #expect(nav.selectedTarget == "#row:setting-links/docs")
  nav.run()
  let turn = nav.pageTurn
  nav.focusPageText("setting-url", turn: turn)
  nav.editPageText("setting-url", to: "broken", turn: turn)
  nav.run()
  #expect(nav.actionProblem == "Enter a complete URL, including its scheme.")
  #expect(nav.pageTurn == turn)
  nav.focusPageText("setting-url", turn: turn)
  nav.editPageText("setting-url", to: "https://example.com/docs", turn: turn)
  nav.focusPageText("setting-title", turn: turn)
  nav.editPageText("setting-title", to: "Documentation", turn: turn)
  try write(original.merging(["url": "https://example.com/new"]) { _, current in current })
  nav.run()
  #expect(nav.selectedTarget == "#row:setting-links/docs" && nav.selected?.row.title == "Documentation")
  #expect(
    model.configuration.extensions["links-search"]?["links"].array.first?["url"].string
      == "https://example.com/new")
  #expect(nav.escape() && nav.command == nil)
  await model.finish()
}

@MainActor @Test func aCaptureDuringARunningAnswerKeepsTheAnswerAndABlankTitleKeepsItsRow() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let response = #"{"items":[],"actions":[{"type":"save","setting":"moves","values":{"title":" "}}]}"#
  let list =
    [
      "name": "moves", "type": "list", "description": "Moves", "editable": false,
      "fields": [["name": "title", "type": "text", "description": "Title", "optional": true]],
    ] as [String: Any]
  _ = try extensionFolder(
    root, name: "owner", script: "echo '\(response)'", fields: ["settings": [list]])
  let model = LauncherModel.testing(in: root)
  model.store.start(watching: false)
  await model.extensions.reload()
  let surface = RecordingSurface()
  model.navigator.surface = surface
  let fake = FakeAgent()
  model.agent.connect = { _, _, _ in fake }
  model.navigator.input = "Plan my day"
  model.navigator.send()
  #expect(await eventually { fake.running })
  // The capture hotkey fires while the agent answers: the answer keeps running.
  model.navigator.runHidden(Address(extensionName: "owner", action: "capture"), from: nil)
  await model.navigator.settled()
  #expect(model.navigator.answering && model.navigator.command == nil)
  #expect(model.navigator.actionProblem?.contains("still answering") == true)
  fake.end()
  #expect(await eventually { !model.agent.busy })
  #expect(model.navigator.escape())

  // ⌘Return over the capture form asks with the question's input showing; Escape brings the form back.
  model.navigator.runHidden(Address(extensionName: "owner", action: "capture"), from: nil)
  await model.navigator.settled()
  #expect(model.navigator.hidesSearch)
  model.navigator.askAgent()
  #expect(model.agent.active && !model.navigator.hidesSearch)
  #expect(model.navigator.escape() && model.navigator.hidesSearch)
  // Saved with a blank title, the entry still has a row to edit and delete.
  model.navigator.run()
  #expect(model.navigator.viewTitle == "Extensions › owner")
  let entry = try #require(model.navigator.results.first { $0.row.id.hasPrefix("#row:setting-moves/") })
  #expect(!entry.row.title.isEmpty)
  await model.finish()
}

@MainActor @Test func returnSavesASettingsFormAndEscapeDiscardsItInOneStep() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let model = LauncherModel.testing(in: root, official: true)
  model.store.start(watching: false)
  await model.extensions.reload()
  let nav = model.navigator
  let surface = RecordingSurface()
  nav.surface = surface
  func links() -> [JSONValue] { model.configuration.extensions["links-search"]?["links"].array ?? [] }
  func openAddForm() {
    nav.go(SettingsCommand.listAddress("links-search", "links"))
    #expect(nav.selected?.row.title == "Add Bookmark")
    nav.run()
    #expect(nav.viewTitle == "Extensions › Quicklinks › Add Bookmark")
    #expect(nav.presentation.viewActions.isEmpty)
  }

  openAddForm()
  #expect(nav.escape() && nav.viewTitle == "Extensions › Quicklinks" && links().isEmpty)
  openAddForm()
  func fillBookmark() {
    let turn = nav.pageTurn
    nav.focusPageText("setting-url", turn: turn)
    nav.editPageText("setting-url", to: "https://example.com/", turn: turn)
    nav.focusPageText("setting-title", turn: turn)
    nav.editPageText("setting-title", to: "Example", turn: turn)
    #expect(surface.presentation.returnLabel == "Save")
  }
  fillBookmark()
  #expect(nav.escape() && surface.presentation.viewTitle == "Extensions › Quicklinks")
  #expect(nav.selected?.row.title == "Add Bookmark")
  #expect(links().isEmpty)

  openAddForm()
  #expect(nav.page?.fields["setting-url"]?.text == "")
  fillBookmark()
  nav.run()
  #expect(surface.presentation.viewTitle == "Extensions › Quicklinks")
  #expect(links().map { $0["title"].string } == ["Example"])

  for attemptSave in [false, true] {
    nav.runRow(try #require(nav.results.first { $0.row.title == "Example" }))
    let turn = nav.pageTurn
    nav.focusPageText("setting-url", turn: turn)
    nav.editPageText("setting-url", to: "broken", turn: turn)
    if attemptSave {
      nav.run()
      #expect(nav.pageTurn == turn && nav.focusedPageField == "setting-url")
      #expect(model.problem == "Enter a complete URL, including its scheme.")
    }
    #expect(nav.escape() && surface.presentation.viewTitle == "Extensions › Quicklinks")
    #expect(model.problem == nil)
  }
  #expect(links().map { $0["url"].string } == ["https://example.com/"])
  await model.finish()
}

@MainActor @Test func aChoiceInASettingsEntryStaysInTheDraftUntilSave() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let list: [String: Any] = [
    "name": "modes", "type": "list", "description": "Modes",
    "fields": [["name": "mode", "type": "choice", "description": "Mode", "options": ["a", "b"]]],
  ]
  _ = try extensionFolder(root, name: "owner", fields: ["settings": [list]])
  let model = LauncherModel.testing(in: root)
  model.store.start(watching: false)
  try ConfigurationFile(url: model.store.url).set(
    "owner", to: ["modes": [["id": "mode", "mode": "a"]]], in: "extensions")
  model.store.load()
  await model.extensions.reload()
  let nav = model.navigator
  let surface = RecordingSurface()
  nav.surface = surface
  func savedChoice() -> String? {
    model.configuration.extensions["owner"]?["modes"].array.first?["mode"].string
  }
  nav.go(SettingsCommand.extensionAddress("extension:owner"))
  for save in [false, true] {
    nav.runRow(try #require(nav.results.first { $0.row.id == "#row:setting-modes/mode" }))
    #expect(surface.presentation.page?.fields["setting-mode"]?.value == "a")
    nav.changeField(.init(name: "setting-mode", value: "b", phase: .commit), turn: nav.pageTurn)
    await nav.settled()
    #expect(surface.presentation.page?.fields["setting-mode"]?.value == "b")
    #expect(savedChoice() == "a")
    if save {
      #expect(surface.presentation.returnLabel == "Save")
      nav.run()
    } else {
      #expect(nav.escape())
    }
    #expect(savedChoice() == (save ? "b" : "a"))
  }
  await model.finish()
}

@MainActor @Test(arguments: ["links-search", "window"], [false, true])
func hidingASettingsEntryKeepsItsDraft(owner: String, valid: Bool) async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let model = LauncherModel.testing(in: root, official: true)
  model.store.start(watching: false)
  let links = owner == "links-search"
  let list = links ? "links" : "moves"
  let member: [String: String] =
    links
    ? ["id": "existing", "title": "Original", "url": "https://example.com/"]
    : ["id": "existing", "title": "Original", "width": "50", "height": "100", "anchor": "center"]
  try ConfigurationFile(url: model.store.url).set(owner, to: [list: [member]], in: "extensions")
  model.store.load()
  await model.extensions.reload()
  let nav = model.navigator
  let surface = RecordingSurface()
  nav.surface = surface
  nav.go(SettingsCommand.listAddress(owner, list))
  nav.runRow(try #require(nav.results.first { $0.row.title == "Original" }))
  let turn = nav.pageTurn
  let field = valid ? "setting-title" : links ? "setting-url" : "setting-width"
  let text = valid ? "Changed" : links ? "broken" : "5"
  nav.focusPageText(field, turn: turn)
  nav.editPageText(field, to: text, turn: turn)
  #expect(nav.presentation.returnLabel == "Save")

  func saved() throws -> JSONValue? {
    try Configuration.load(at: model.store.url).extensions[owner]?[list].array.first
  }
  let original = JSONValue.object(member.mapValues(JSONValue.string))
  surface.shown = false
  nav.dismiss()
  #expect(try saved() == original)

  surface.show { model.reopen() }
  nav.refreshOnReopen()
  #expect(surface.presentation.pageTurn == turn && surface.presentation.focusedPageField == field)
  #expect(surface.presentation.page?.fields[field]?.text == text)
  #expect(model.problem == nil)
  nav.run()
  if valid {
    let expected = member.merging(["title": "Changed"]) { _, new in new }
    #expect(try saved() == .object(expected.mapValues(JSONValue.string)))
    #expect(nav.pageTurn != turn)
  } else {
    #expect(try saved() == original)
    #expect(nav.pageTurn == turn && model.problem != nil)
    #expect(nav.escape() && nav.pageTurn != turn)
  }
  await model.finish()
}
