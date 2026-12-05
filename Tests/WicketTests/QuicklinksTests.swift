import CryptoKit
import Foundation
import ImageIO
import Testing

@testable import WicketApp

private let links = "extension:links-search"

private func siteCache(for base: String, in directory: URL) -> URL {
  let sha = SHA256.hash(data: Data((base + "/").utf8)).map { String(format: "%02x", $0) }.joined()
  return directory.appending(path: "favicon-\(sha).png")
}

@MainActor
@Test(arguments: [
  ("yt cats", "youtube", "cats"),
  ("wiki new york", "wiki", "new york"),
])
func headlessSiteKeywordsFillTheOriginalQuery(_ input: String, id: String, query: String) async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  try saveProviders([.init(links)], in: root)
  try writeQuicklinks(in: root)
  let (status, output) = try await cli(root, ["--query", input])
  let rows = output["items"].array
  let first = try #require(rows.first)
  let row = first["row"]
  let action = try #require(row["actions"].array.first)
  #expect(status == 0 && output["input"].string == input)
  #expect(first["provider"].string == links && row["id"].string == "entry:searches/" + id)
  #expect(row["subtitle"].string == "Quicklinks · " + query)
  #expect(action["require"] == .array([.string("query")]))
  #expect(action["action"].string == "open-link")
  #expect(
    action["fields"]["query"].string == query
      && action["fields"]["template"].string?.contains("{query}") == true)
  #expect(!rows.contains { $0["row"]["id"].string == "fallback" })
  #expect(rows.contains { $0["provider"].string == "agent" })
}

@MainActor @Test func quicklinksStartsEmptyAndListsOnlySavedLinks() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  try saveProviders([.init(links)], in: root)
  let empty = try await cli(root, ["--extension", "links-search"])
  let help = try #require(empty.1["items"].array.first)
  #expect(help["title"].string == "Add Bookmark…")
  let unknown = try await cli(root, ["--query", "yt cats"])
  #expect(!unknown.1["items"].array.contains { $0["provider"].string == links })

  try writeQuicklinks(in: root)
  let listing = try await cli(root, ["--extension", "links-search"])
  let items = listing.1["items"].array
  #expect(items.count == 2)
  #expect(items.compactMap { $0["id"].string }.sorted() == ["entry:searches/wiki", "entry:searches/youtube"])
  let filtered = try await cli(root, ["--extension", "links-search", "--input", "yt"])
  #expect(filtered.1["items"].array.map { $0["id"].string } == ["entry:searches/youtube"])
}

@MainActor @Test func aLocalQuicklinksProgramRendersItsOwnView() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let model = LauncherModel.testing(in: root, official: true)
  let navigator = model.navigator
  let title = "My Quicklinks view"
  _ = try extensionFolder(root, name: "links-search", script: answering(title))
  await model.extensions.reload()
  navigator.go(Address(id: links, link: true))
  await navigator.settled()
  #expect(navigator.results.map(\.row.title) == [title])
  let (status, output) = try await cli(root, ["--extension", "links-search"])
  #expect(status == 0 && output["items"].array.first?["title"].string == title)
  await model.finish()
}

let quicklinkSearches = [
  [
    "id": "youtube", "title": "Search YouTube", "keyword": "yt",
    "url": "https://www.youtube.com/results?search_query={query}",
  ],
  [
    "id": "wiki", "title": "Search Wikipedia", "keyword": "wiki",
    "url": "https://en.wikipedia.org/w/index.php?search={query}",
  ],
]

func writeQuicklinks(in root: URL) throws {
  let url = root.appending(path: "config.json")
  if !FileManager.default.fileExists(atPath: url.path) { try Configuration().save(at: url) }
  try ConfigurationFile(url: url).set("links-search", to: ["searches": quicklinkSearches], in: "extensions")
}

/// Compile the shipped request handlers with an inert Launch Services stand-in. The same binary
/// answers CLI and navigator requests without requiring a runtime test switch in the extension.
@MainActor private func installLinkProbe(in root: URL, fetchFavicons: Bool = false) async throws -> URL {
  let folder = root.appending(path: "extensions/links-search")
  try FileManager.default.createDirectory(
    at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
  try FileManager.default.copyItem(at: officialExtensions.appending(path: "links-search"), to: folder)
  let binary = folder.appending(path: "main")
  try FileManager.default.removeItem(at: binary)
  let favicon =
    fetchFavicons
    ? ["Favicon.swift", "IconRaster.swift", "QuicklinkSite.swift"]
    : [fixtureURL("FaviconProbe.swift").path]
  let compiled = try await Launch.capture(
    URL(filePath: "/usr/bin/xcrun"),
    [
      "swiftc", "-warnings-as-errors", "-swift-version", "6", "main.swift", "SearchURL.swift", "JSON.swift",
      fixtureURL("BrowserOpenerProbe.swift").path,
    ] + favicon + ["-o", binary.path], in: folder, limit: .seconds(30))
  guard compiled?.exit.isClean == true else { throw ExtensionFailure("Could not build the link probe") }
  return folder
}

private func takeOpenedURL(in folder: URL) throws -> String {
  let file = folder.appending(path: "opened")
  let value = try String(contentsOf: file, encoding: .utf8)
  try FileManager.default.removeItem(at: file)
  return value
}

private func didOpenURL(in folder: URL) -> Bool {
  FileManager.default.fileExists(atPath: folder.appending(path: "opened").path)
}

private func fields(_ values: [String: String]) throws -> String {
  String(decoding: try JSONEncoder().encode(values), as: UTF8.self)
}

@MainActor @Test func headlessLinksValidateTemplatesAndSendOnlySubmittedURLsToTheRightApp() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let folder = try await installLinkProbe(in: root)
  let direct = try await cli(
    root,
    [
      "--extension", "links-search", "--action", "open-link", "--input", "new york",
      "--fields",
      try fields(["template": "https://en.wikipedia.org/w/index.php?search={query}"]),
    ])
  #expect(direct.0 == 0 && direct.1 == .object([:]))
  #expect(try takeOpenedURL(in: folder) == "https://en.wikipedia.org/w/index.php?search=new%20york")

  let template = "https://example.com/find/{query}/tail?format=two%20words&q=pre{query}#section"
  let raw = "a/b & #%+ café"
  let selected = try fields(["template": template, "query": raw, "bundleID": "test.browser"])
  let unsubmitted = try await cli(root, ["--extension", "links-search", "--fields", selected])
  #expect(unsubmitted.0 == 0 && !didOpenURL(in: folder))
  let submitted = try await cli(
    root,
    [
      "--extension", "links-search", "--action", "open-link", "--fields", selected,
    ])
  #expect(submitted.0 == 0 && submitted.1 == .object([:]))
  let opened = try takeOpenedURL(in: folder)
  // macOS process arguments can arrive in decomposed Unicode.
  let expected = ["caf%C3%A9", "cafe%CC%81"].map { name in
    let encoded = "a%2Fb%20%26%20%23%25%2B%20" + name
    return "https://example.com/find/\(encoded)/tail?format=two%20words&q=pre\(encoded)#section\n/Probe.app"
  }
  #expect(expected.contains(opened))

  let staticFields = try fields(["template": "https://example.com/docs", "bundleID": "test.browser"])
  _ = try await cli(root, ["--extension", "links-search", "--fields", staticFields])
  #expect(!didOpenURL(in: folder))
  _ = try await cli(
    root,
    [
      "--extension", "links-search", "--action", "open-link", "--fields", staticFields,
    ])
  #expect(try takeOpenedURL(in: folder) == "https://example.com/docs\n/Probe.app")

  let empty = try await cli(
    root,
    [
      "--extension", "links-search", "--action", "open-link", "--fields",
      try fields(["template": "https://www.youtube.com/results?search_query={query}"]),
    ])
  #expect(empty.1["items"].array.first?["title"].string == "Enter a search query.")
  #expect(!didOpenURL(in: folder))

  for invalid in [
    "file:///etc/{query}", "https://user@example.com/?q={query}", "https://{query}.example.com/",
    "https://example.com/?{query}=foo", "https://example.com/#{query}", "https://example.com/?{query}",
    "https://example.com/%2e%2e?q={query}", "https://example.com/?q=%oops{query}", "https:///missing-host",
    "https://example.com/{query}", "https://example.com:99999/?q={query}",
  ] {
    let result = try await cli(
      root,
      [
        "--extension", "links-search", "--action", "open-link", "--input", "..",
        "--fields", try fields(["template": invalid]),
      ])
    #expect(result.1["items"].array.first?["id"].string == "status", "\(invalid)")
    #expect(!didOpenURL(in: folder), "\(invalid)")
  }
}

@MainActor @Test func linksRunThroughReturnTabAndItemHotkeys() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let folder = try await installLinkProbe(in: root)
  try Data(
    #"""
    {"extensions":{"links-search":{
      "links":[{"id":"mdn","title":"MDN Web Docs","keyword":"mdn","url":"https://developer.mozilla.org/"}],
      "searches":[{"id":"youtube","title":"Search YouTube","keyword":"yt","url":"https://www.youtube.com/results?search_query={query}"},
                  {"id":"old","title":"Search Old Site","keyword":"old","url":"https://example.com:99999/?q={query}"}]}}}
    """#.utf8
  ).write(to: root.appending(path: "config.json"))
  let items = try JSONSerialization.jsonObject(
    with: Data(
      #"""
      [{"id":"docs","title":"Search Docs","keywords":["docs"],"subtitle":"Test Browser","actions":[
        {"type":"run","extension":"links-search","action":"open-link","require": ["query"],"fields":{"template":"https://example.com/search?q={query}","bundleID":"test.browser"},"background": true}]},
      {"id":"missing","title":"Search Archive","keywords":["archive"],"actions":[
        {"type":"run","extension":"links-search","action":"open-link","require": ["query"],"fields":{"template":"https://example.com/search?q={query}","bundleID":"missing.browser"},"background": true}]},
      {"id":"fixed","title":"Saved Search","keywords":["fixed"],"actions":[
        {"type":"run","extension":"links-search","action":"open-link","input":"","fields":{"template":"https://example.com/search?q={query}","query":"fixed value"},"background": true}]}]
      """#.utf8))
  _ = try extensionFolder(root, name: "my-items", fields: ["items": items])
  let model = LauncherModel.testing(in: root, official: true)
  let navigator = model.navigator
  let surface = RecordingSurface()
  navigator.surface = surface
  surface.onEffect = { if $0 == .hide { navigator.dismiss() } }
  model.store.start(watching: false)
  await model.extensions.reload()
  func type(_ input: String) async {
    navigator.input = input
    await navigator.settled()
  }

  await type("yt cats")
  #expect(!didOpenURL(in: folder))
  navigator.run()
  await navigator.settled()
  #expect(try takeOpenedURL(in: folder) == "https://www.youtube.com/results?search_query=cats")

  await type("yt")
  #expect(navigator.fieldSlots.isEmpty && navigator.moveFocus(1))
  await navigator.settled()
  #expect(navigator.command?.id == links && navigator.commandPlaceholder == "Search query")
  #expect(navigator.input.isEmpty && navigator.focusedField == nil && !didOpenURL(in: folder))
  await type("dogs")
  #expect(!didOpenURL(in: folder))
  navigator.run()
  await navigator.settled()
  #expect(try takeOpenedURL(in: folder) == "https://www.youtube.com/results?search_query=dogs")

  let youtube = HotkeyTarget(target: links, item: "youtube", entryList: "searches")
  let docs = HotkeyTarget(target: "extension:my-items", item: "docs")
  model.press(docs)
  await navigator.settled()
  #expect(navigator.command?.id == links, Comment(rawValue: navigator.actionProblem ?? ""))
  #expect(navigator.input.isEmpty)
  #expect(!didOpenURL(in: folder))
  await type("swift testing")
  navigator.run()
  await navigator.settled()
  #expect(try takeOpenedURL(in: folder) == "https://example.com/search?q=swift%20testing\n/Probe.app")

  // A second hotkey from an open link starts with its own fixed fields.
  model.press(docs)
  await navigator.settled()
  await type("unsent query")
  model.press(youtube)
  await navigator.settled()
  #expect(navigator.command?.id == links, Comment(rawValue: navigator.actionProblem ?? ""))
  #expect(navigator.input.isEmpty)
  #expect(!didOpenURL(in: folder))
  await type("new cats")
  navigator.run()
  await navigator.settled()
  #expect(try takeOpenedURL(in: folder) == "https://www.youtube.com/results?search_query=new%20cats")

  await type("docs swift ui")
  #expect(navigator.results.first?.row.id == "item:docs")
  #expect(navigator.results.first?.row.subtitle == "Test Browser · swift ui")
  navigator.run()
  await navigator.settled()
  #expect(try takeOpenedURL(in: folder) == "https://example.com/search?q=swift%20ui\n/Probe.app")

  await type("fixed")
  #expect(navigator.fieldSlots.isEmpty)
  navigator.run()
  await navigator.settled()
  #expect(try takeOpenedURL(in: folder) == "https://example.com/search?q=fixed%20value")

  model.press(youtube)
  await navigator.settled()
  try #require(navigator.command?.id == links && surface.isShown && navigator.input.isEmpty)
  #expect(
    navigator.fieldValues["template"] == "https://www.youtube.com/results?search_query={query}"
      && !didOpenURL(in: folder))
  await type("unsent YouTube query")
  model.press(HotkeyTarget(target: "extension:my-items", item: "fixed"))
  await navigator.settled()
  #expect(try takeOpenedURL(in: folder) == "https://example.com/search?q=fixed%20value")

  await type("old modern swift")
  navigator.run()
  await navigator.settled()
  #expect(navigator.command?.id == links && !didOpenURL(in: folder))
  #expect(
    navigator.results.first?.row.title
      == "Use an HTTP or HTTPS URL with {query} in a path segment or query value.")
  navigator.dismiss()

  await type("archive keep this query")
  navigator.run()
  await navigator.settled()
  #expect(navigator.command?.id == links && navigator.input == "keep this query")
  #expect(navigator.results.first?.row.title.contains("missing.browser") == true && !didOpenURL(in: folder))
  navigator.dismiss()
  await navigator.settled()

  await type("mdn javascript")
  #expect(navigator.results.allSatisfy { $0.provider != links || $0.keywordArgument == nil })
  await type("mdn")
  #expect(navigator.fieldSlots.isEmpty)
  let bookmark = try #require(navigator.results.first)
  #expect(bookmark.row.id == "entry:links/mdn")
  let action = RowAction.open(try #require(URL(string: "https://developer.mozilla.org/")))
  navigator.run()
  #expect(surface.effects.last == .run(action, from: bookmark))
  model.press(HotkeyTarget(target: links, item: "mdn", entryList: "links"))
  #expect(surface.effects.last == .run(action, from: nil))
  await model.finish()
}

@MainActor @Test func youtubeHotkeyShowsQueryOverAKeptConversation() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let folder = try await installLinkProbe(in: root)
  try writeQuicklinks(in: root)
  let model = LauncherModel.testing(in: root, official: true)
  let navigator = model.navigator
  let surface = RecordingSurface()
  navigator.surface = surface
  surface.onEffect = { if $0 == .hide { navigator.dismiss() } }
  model.store.load()
  await model.extensions.reload()
  try await finishTurn(model, "Question", "Answer")
  navigator.editInput("Unsent follow-up")
  surface.perform(.hide)
  try #require(model.agent.active && !surface.isShown)

  model.press(HotkeyTarget(target: links, item: "youtube", entryList: "searches"))
  #expect(surface.shows == 1 && navigator.commandPlaceholder == "Search query" && !model.agent.active)
  await navigator.settled()
  #expect(navigator.input.isEmpty && navigator.results.first?.row.title == "Enter a search query.")
  #expect(!didOpenURL(in: folder))

  navigator.editInput("swift")
  navigator.run()
  await navigator.settled()
  #expect(try takeOpenedURL(in: folder) == "https://www.youtube.com/results?search_query=swift")
  await model.finish()
}

@MainActor @Test func quicklinksCacheFaviconsOnlyAfterOpeningAndShareThemBySite() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let folder = try await installLinkProbe(in: root, fetchFavicons: true)
  let opened = folder.appending(path: "opened")
  let mode = root.appending(path: "mode")
  let requests = root.appending(path: "requests")
  try FileManager.default.copyItem(
    at: fixtureURL("image-icons/favicon.png"), to: root.appending(path: "favicon.png"))
  let (server, base) = try await serveHTTPFixture(in: root, source: faviconServer)
  defer { server.terminate() }
  let legacySite = base.replacingOccurrences(of: "127.0.0.1", with: "localhost")

  let model = LauncherModel.testing(in: root, official: true)
  let navigator = model.navigator
  let surface = RecordingSurface()
  navigator.surface = surface
  model.store.update {
    $0.extensions["links-search"] = .object([
      "links": .array([
        .object(["id": .string("home"), "title": .string("Team Home"), "url": .string(base + "/news")]),
        .object(["id": .string("old"), "title": .string("Archive"), "url": .string(legacySite + "/archive")]),
      ]),
      "searches": .array([
        .object([
          "id": .string("find"), "title": .string("Find team posts"), "keyword": .string("find"),
          "url": .string(base + "/search?q={query}"),
        ]),
        .object([
          "id": .string("old"), "title": .string("Search archive"), "keyword": .string("archive"),
          "url": .string(legacySite + "/search?q={query}"),
        ]),
      ]),
    ])
  }
  await model.extensions.reload()
  let command = try #require(model.extensions.commands[links])
  #expect(Edition.sameFolder(command.folder, folder))
  let scope = model.extensions.iconScope(for: command)
  let revision = model.extensions.iconRevision
  let cache = siteCache(for: base, in: scope.data)
  let legacyCache = siteCache(for: legacySite, in: scope.data)
  try FileManager.default.createDirectory(at: scope.data, withIntermediateDirectories: true)
  try FileManager.default.copyItem(at: fixtureURL("image-icons/favicon.png"), to: legacyCache)
  #expect(
    command.items.map(\.icon) == [
      "data:links/home.png", "data:links/old.png", "data:searches/find.png", "data:searches/old.png",
    ])
  #expect(command.manifest.icon == "globe")

  try "declared".write(to: mode, atomically: true, encoding: .utf8)
  navigator.input = "team home"
  await navigator.settled()
  let bookmark = try #require(navigator.results.first)
  let choices = ExtensionIcons.choices(bookmark.row.icon, manifest: scope.manifest)
  let icon = ExtensionIcons.Request(paths: choices.paths, scope: scope)
  #expect(choices.symbol == "globe")
  #expect(await ExtensionIcons.load(icon.version).image == nil)
  #expect(!FileManager.default.fileExists(atPath: requests.path))
  let hotkey = HotkeyTarget(target: links, item: "home", entryList: "links")
  surface.effectSucceeds = false
  navigator.run()
  model.press(hotkey)
  #expect(
    surface.effects.suffix(2) == [
      .run(bookmark.row.actions[0], from: bookmark), .run(bookmark.row.actions[0], from: nil),
    ])
  try await Task.sleep(for: .milliseconds(300))
  #expect(!FileManager.default.fileExists(atPath: requests.path))
  #expect(model.extensions.iconRevision == revision)
  surface.effectSucceeds = true
  navigator.run()
  #expect(surface.effects.last == .run(bookmark.row.actions[0], from: bookmark))
  try #require(await eventually(within: .seconds(5)) { FileManager.default.fileExists(atPath: cache.path) })
  #expect(try String(contentsOf: requests, encoding: .utf8) == "/\n/assets/icon.png\n")
  #expect(await eventually { model.extensions.iconRevision > revision })
  #expect(await ExtensionIcons.load(icon.version).image != nil)
  let oldPNG = try Data(contentsOf: legacyCache)
  for path in ["links/old.png", "searches/old.png"] {
    #expect(try Data(contentsOf: scope.data.appending(path: path)) == oldPNG)
  }

  // Query and path differences share the bookmark's site cache.
  navigator.input = "find team notes"
  await navigator.settled()
  navigator.run()
  await navigator.settled()
  #expect(try takeOpenedURL(in: folder) == base + "/search?q=team%20notes")
  #expect(try String(contentsOf: requests, encoding: .utf8) == "/\n/assets/icon.png\n")

  // A hotkey still opens the bookmark through the native action even when its icon is missing.
  try FileManager.default.removeItem(at: cache)
  try "touch".write(to: mode, atomically: true, encoding: .utf8)
  model.press(hotkey)
  #expect(surface.effects.last == .run(bookmark.row.actions[0], from: nil))
  let priorRevision = model.extensions.iconRevision
  try #require(await eventually(within: .seconds(5)) { model.extensions.iconRevision > priorRevision })
  #expect(FileManager.default.fileExists(atPath: cache.path))
  #expect(try String(contentsOf: requests, encoding: .utf8).hasSuffix("/\n/same-site\n/touch.png\n"))

  try FileManager.default.removeItem(at: cache)
  try "oversized".write(to: mode, atomically: true, encoding: .utf8)
  navigator.run()
  await navigator.settled()
  #expect(try takeOpenedURL(in: folder) == base + "/search?q=team%20notes")
  let fetched = try String(contentsOf: requests, encoding: .utf8)
  #expect(fetched.hasSuffix("/ opened\n/huge opened\n/favicon.ico opened\n"))
  let data = try Data(contentsOf: cache)
  #expect(data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
  let image = try #require(CGImageSourceCreateWithData(data as CFData, nil))
  #expect(CGImageSourceCreateImageAtIndex(image, 0, nil)?.width == 128)
  #expect(!FileManager.default.fileExists(atPath: opened.path))

  for (scenario, expected) in [
    ("foreign-icons", "/ opened\n/redirect-icon opened\n/favicon.ico opened\n"),
    ("foreign-home", "/ opened\n/favicon.ico opened\n"),
  ] {
    try FileManager.default.removeItem(at: cache)
    try FileManager.default.removeItem(at: requests)
    try scenario.write(to: mode, atomically: true, encoding: .utf8)
    navigator.run()
    await navigator.settled()
    #expect(try takeOpenedURL(in: folder) == base + "/search?q=team%20notes")
    #expect(try String(contentsOf: requests, encoding: .utf8) == expected)
    #expect(FileManager.default.fileExists(atPath: cache.path))
  }

  try FileManager.default.removeItem(at: cache)
  try "missing".write(to: mode, atomically: true, encoding: .utf8)
  navigator.run()
  await navigator.settled()
  #expect(try takeOpenedURL(in: folder) == base + "/search?q=team%20notes")
  #expect(!FileManager.default.fileExists(atPath: cache.path))
  await model.finish()
}

@MainActor
@Test(arguments: [
  ("links", "example.com", "Enter a complete URL, including its scheme."),
  (
    "searches", "example.com/?q={query}",
    "Use an HTTP or HTTPS URL with {query} in a path segment or query value."
  ),
  (
    "searches", "https://example.com/",
    "Use an HTTP or HTTPS URL with {query} in a path segment or query value."
  ),
  (
    "searches", "https://example.com/#{query}",
    "Use an HTTP or HTTPS URL with {query} in a path segment or query value."
  ),
])
func savingAnInvalidQuicklinkKeepsTheFormOpenAndFocusesItsURL(
  list: String, url: String, message: String
) async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let model = LauncherModel.testing(in: root, official: true)
  model.store.start(watching: false)
  await model.extensions.reload()
  let nav = model.navigator
  let surface = RecordingSurface()
  nav.surface = surface
  nav.go(SettingsCommand.listAddress("links-search", list))
  nav.run()
  let turn = nav.pageTurn
  for (name, value) in [("setting-title", "Team"), ("setting-url", url), ("setting-keyword", "team")] {
    nav.focusPageText(name, turn: turn)
    nav.editPageText(name, to: value, turn: turn)
  }
  nav.run()
  #expect(model.problem == message && nav.pageTurn == turn)
  #expect(surface.presentation.focusedPageField == "setting-url")
  #expect(model.configuration.extensions["links-search"]?[list].array.isEmpty ?? true)
  await model.finish()
}

@MainActor @Test(arguments: [true, false])
func savedSiteSearchesFetchOnlyWhenSubmittedWhileEnabled(on: Bool) async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let folder = try await installLinkProbe(in: root, fetchFavicons: true)
  try "declared".write(to: root.appending(path: "mode"), atomically: true, encoding: .utf8)
  try FileManager.default.copyItem(
    at: fixtureURL("image-icons/favicon.png"), to: root.appending(path: "favicon.png"))
  let (server, base) = try await serveHTTPFixture(in: root, source: faviconServer)
  defer { server.terminate() }
  let model = LauncherModel.testing(in: root, official: true)
  model.store.start(watching: false)
  await model.extensions.reload()
  let command = try #require(model.extensions.commands[links])
  let scope = model.extensions.iconScope(for: command)
  let cache = siteCache(for: base, in: scope.data)
  if !on { #expect(model.store.change { try $0.setProvider(links, enabled: false) }) }

  let nav = model.navigator
  nav.go(SettingsCommand.listAddress("links-search", "searches"))
  #expect(nav.selected?.row.title == "Add Site Search")
  nav.run()
  let turn = nav.pageTurn
  for (name, value) in [
    ("setting-title", "Team"), ("setting-keyword", "team"), ("setting-url", base + "/search?q={query}"),
  ] {
    nav.focusPageText(name, turn: turn)
    nav.editPageText(name, to: value, turn: turn)
  }
  nav.run()
  #expect(
    nav.actionProblem == nil && model.configuration.extensions["links-search"]?["searches"].array.count == 1)
  #expect(nav.viewTitle == "Extensions › Quicklinks" && nav.selected?.row.title == "Add Site Search")
  try await Task.sleep(for: .milliseconds(500))
  let requests = root.appending(path: "requests")
  #expect(!FileManager.default.fileExists(atPath: requests.path) && !didOpenURL(in: folder))
  #expect(!FileManager.default.fileExists(atPath: cache.path))
  let id = try #require(model.configuration.extensions["links-search"]?["searches"].array.first?["id"].string)
  model.press(HotkeyTarget(target: links, item: id, entryList: "searches"))
  await nav.settled()
  if on {
    #expect(nav.results.first?.row.title == "Enter a search query.")
    #expect(!FileManager.default.fileExists(atPath: requests.path))
    nav.input = "team notes"
    await nav.settled()
    nav.run()
    await nav.settled()
    #expect(try takeOpenedURL(in: folder) == base + "/search?q=team%20notes")
    let alias = scope.data.appending(path: "searches/" + id + ".png")
    #expect(FileManager.default.fileExists(atPath: alias.path))
  } else {
    #expect(!FileManager.default.fileExists(atPath: requests.path) && !didOpenURL(in: folder))
  }
  await model.finish()
}

private let faviconServer = """
  from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
  from pathlib import Path
  from struct import pack

  class Handler(BaseHTTPRequestHandler):
      def reply(self, body, content_type, status=200):
          self.send_response(status)
          self.send_header("Content-Type", content_type)
          self.send_header("Content-Length", str(len(body)))
          self.end_headers()
          try:
              self.wfile.write(body)
          except (BrokenPipeError, ConnectionResetError):
              pass

      def redirect(self, location):
          self.send_response(302)
          self.send_header("Location", location)
          self.send_header("Content-Length", "0")
          self.end_headers()

      def do_GET(self):
          opened = Path("extensions/links-search/opened").is_file()
          with open("requests", "a") as log:
              print(self.path + (" opened" if opened else ""), file=log)
          mode = Path("mode").read_text()
          png = Path("favicon.png").read_bytes()
          foreign = self.headers["Host"].replace("127.0.0.1", "localhost")
          if self.path == "/" and mode == "foreign-home":
              self.redirect(f"http://{foreign}/redirected-home")
          elif self.path == "/":
              links = {
                  "declared": '<LINK HREF=icon.png REL="shortcut icon"><base href="/assets/">',
                  "touch": '<link rel="apple-touch-icon" href="/same-site">',
                  "oversized": '<link rel=icon href=/huge>',
                  "foreign-icons": f'<link rel=icon href="http://{foreign}/foreign.png">'
                                   '<link rel=icon href=/redirect-icon>',
              }.get(mode, "")
              self.reply(links.encode(), "text/html")
          elif self.path == "/same-site":
              self.redirect("/touch.png")
          elif self.path == "/redirect-icon":
              self.redirect(f"http://{foreign}/redirected.png")
          elif self.path in ("/assets/icon.png", "/touch.png", "/foreign.png", "/redirected.png"):
              self.reply(png, "image/png")
          elif self.path == "/huge":
              self.reply(b"x" * (256 * 1024 + 1), "image/png")
          elif self.path == "/favicon.ico" and mode in ("oversized", "foreign-icons", "foreign-home"):
              directory = pack("<HHHBBBBHHII", 0, 1, 1, 144, 144, 0, 0, 1, 32, len(png), 22)
              self.reply(directory + png, "image/x-icon")
          else:
              self.reply(b"", "text/plain", status=404)

      def log_message(self, *args):
          pass

  with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
      print(server.server_port)
      server.serve_forever()
  """
