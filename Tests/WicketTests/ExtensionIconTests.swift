import CoreGraphics
import Darwin
import Foundation
import Testing

@testable import WicketApp

@Test func extensionImagesUseRealPathsAndFallBackToTheManifest() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let files = FileManager.default
  let folder = root.appending(path: "extension")
  let outside = root.appending(path: "extension-other")
  let data = root.appending(path: "data/owner")
  for directory in [folder, outside, data] {
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
  }
  let png = fixtureURL("image-icons/release.png")
  let bundled = folder.appending(path: "bundled.PNG")
  let cached = data.appending(path: "cached.png")
  let foreign = outside.appending(path: "foreign.png")
  for target in [bundled, cached, foreign] { try files.copyItem(at: png, to: target) }
  try files.createSymbolicLink(at: folder.appending(path: "escape.png"), withDestinationURL: foreign)
  try files.createSymbolicLink(at: folder.appending(path: "internal.png"), withDestinationURL: bundled)
  try files.createSymbolicLink(at: folder.appending(path: "cache.png"), withDestinationURL: cached)
  try files.createSymbolicLink(at: data.appending(path: "bundle.png"), withDestinationURL: bundled)
  try files.createSymbolicLink(at: folder.appending(path: "wrong-type.svg"), withDestinationURL: bundled)
  try Data("broken".utf8).write(to: folder.appending(path: "broken.png"))
  let svg =
    #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 12"><rect width="24" height="12" fill="red"/></svg>"#
  try Data(svg.utf8).write(to: folder.appending(path: "wide.svg"))
  let scope = ExtensionIcons.Scope(folder: folder, data: data, manifest: "wide.svg")
  func image(_ paths: [String]) async -> CGImage? {
    let request = ExtensionIcons.Request(paths: paths, scope: scope)
    return await ExtensionIcons.load(request.version).image
  }

  for path in ["bundled.PNG", "internal.png", bundled.path, cached.path, "data:cached.png"] {
    #expect(await image([path]) != nil)
  }
  for path in [
    foreign.path, "../extension-other/foreign.png", "escape.png", "cache.png", "wrong-type.svg",
    "broken.png", "missing.png", cached.absoluteString, "https://example.com/icon.png", "wide.svg.",
    "data:bundle.png", "data:missing.png", "data:\(cached.path)",
  ] {
    #expect(await image([path]) == nil)
    let choices = ExtensionIcons.choices(path, manifest: scope.manifest)
    let fallback = try #require(await image(choices.paths))
    #expect(fallback.width == 78 && fallback.height == 39)
  }

  try Data("no longer an image".utf8).write(to: cached, options: .atomic)
  #expect(await image([cached.path]) == nil)
  let fallback = ExtensionIcons.choices("missing.png", manifest: "globe")
  #expect(fallback.paths == ["missing.png"] && fallback.symbol == "globe")
}

@MainActor @Test func indexedSavedItemsUseTheirOwnDataIcons() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  _ = try extensionFolder(
    root, name: "notes",
    fields: [
      "name": "Notes", "command": NSNull(), "icon": "note.text",
      "settings": [
        [
          "name": "notes", "type": "list", "description": "Notes",
          "fields": [["name": "title", "type": "text", "description": "Title"]],
          "item": [
            "title": "{title}", "icon": "data:notes/{id}.png",
            "actions": [["type": "copy", "text": "{title}"]],
          ],
        ]
      ],
    ])
  let host = ExtensionHost(folder: root)
  _ = host.applySettings([
    "notes": .object([
      "notes": .array([
        .object(["id": .string("work/plan"), "title": .string("Work Plan")])
      ])
    ])
  ])
  await host.reload()
  let command = try #require(host.commands["extension:notes"])
  let row = try #require(command.rootItems(SearchQuery("work plan")).first?.row)
  #expect(row.icon == "data:notes/work%2Fplan.png")
  let scope = host.iconScope(for: command)
  let choices = ExtensionIcons.choices(row.icon, manifest: scope.manifest)
  #expect(choices.symbol == "note.text")
  let request = ExtensionIcons.Request(paths: choices.paths, scope: scope)
  #expect(await ExtensionIcons.load(request.version).image == nil)
  let folder = scope.data.appending(path: "notes")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  try FileManager.default.copyItem(
    at: fixtureURL("image-icons/favicon.png"), to: folder.appending(path: "work%2Fplan.png"))
  #expect(await ExtensionIcons.load(request.version).image != nil)
  await host.shutdown()
}

@MainActor @Test func jsonPageItemsUseExtensionImagesAndTagsKeepSymbols() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  try FileManager.default.copyItem(
    at: fixtureURL("image-icons/release.png"), to: folder.appending(path: "release.png"))
  let scope = ExtensionIcons.Scope(folder: folder, data: folder, manifest: "bookmark")
  let page = Page(
    body: #"<row icon="release.png" title="A tagged row" copy="text"/>"#,
    items: [
      Row(id: "note", title: "An appended item", icon: "release.png", actions: []),
      Row(id: "other", title: "Another item with the same icon", icon: "release.png", actions: []),
      Row(id: "gone", title: "Missing icon", icon: "gone.png", actions: []),
    ], iconScope: scope)
  #expect(page.iconRequests.keys.sorted() == ["gone", "note", "other"])
  let renderer = NativePageRenderer()
  renderer.update(page, turn: "images")
  func items() -> [PageItem] {
    renderer.document.blocks.flatMap { block -> [PageItem] in
      if case .rows(let rows) = block { rows } else { [] }
    }
  }
  let originals = items()
  #expect(originals.map(\.icon) == ["doc.on.doc", "bookmark", "bookmark", "bookmark"])
  let version = try #require(originals[1].target.flatMap { renderer.icons[$0] })
  #expect(originals[2].target.flatMap { renderer.icons[$0] } == version)
  #expect(await ExtensionIcons.load(version).image != nil)
  try Data("removed image".utf8).write(to: folder.appending(path: "release.png"), options: .atomic)
  renderer.refreshExtensionIcons()
  let changed = try #require(items()[1].target.flatMap { renderer.icons[$0] })
  #expect(changed != version && items()[2].target.flatMap { renderer.icons[$0] } == changed)
  #expect(await ExtensionIcons.load(changed).image == nil)
}

@Test func extensionIconReadsCheckTheOpenedFileAndCapItsBytes() throws {
  let root = try scratch().resolvingSymlinksInPath()
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appending(path: "icon.png")
  let other = root.appending(path: "other.png")
  let limit = 256 * 1024
  let approved = Data(repeating: 42, count: limit)
  try approved.write(to: file)
  try Data([1, 2, 3]).write(to: other)
  let approvedFD = open(file.path, O_RDONLY)
  defer { close(approvedFD) }
  let otherFD = open(other.path, O_RDONLY)
  defer { close(otherFD) }
  try #require(approvedFD >= 0 && otherFD >= 0)
  let resolved = try #require(realpath(file.path, nil))
  defer { free(resolved) }
  let path = String(cString: resolved)
  #expect(ExtensionIcons.contents(of: otherFD, at: path) == nil)
  #expect(ExtensionIcons.contents(of: approvedFD, at: path) == approved)
  try Data(repeating: 0, count: limit + 1).write(to: file)
  #expect(lseek(approvedFD, 0, SEEK_SET) == 0)
  #expect(ExtensionIcons.contents(of: approvedFD, at: path) == nil)
}

@MainActor @Test func indexedFileItemsKeepNativeIconsUnlessTheySpecifyAnImage() throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appending(path: "document.txt")
  let items = [
    Row(id: "open", title: "Open Document", actions: [RowAction(.open(file))]),
    Row(id: "reveal", title: "Reveal Document", actions: [RowAction(.reveal(file))]),
    Row(id: "image", title: "Image Document", icon: "explicit.png", actions: [RowAction(.open(file))]),
  ]
  let manifestJSON = """
    {"name":"Documents","icon":"manifest.png","items":\(String(decoding: try JSONEncoder().encode(items), as: UTF8.self))}
    """
  let manifest = try JSONDecoder().decode(ExtensionManifest.self, from: Data(manifestJSON.utf8))
  let command = ExtensionCommand(id: "extension:documents", folder: root, manifest: manifest)
  let rootRows = command.rootItems(SearchQuery("document")).map(\.row)
  let host = ExtensionHost(folder: root)
  guard case .view(let view) = host.dispatch(command, request: .init(input: "")) else {
    Issue.record("Expected the static document list")
    return
  }
  for rows in [rootRows, view.items] {
    #expect(rows.count == 3)
    let fileRows = rows.filter { ExtensionIcons.nativeFile(for: $0) == file }
    #expect(Set(fileRows.map(\.title)) == ["Open Document", "Reveal Document"])
    #expect(fileRows.allSatisfy { $0.icon == nil })
  }
  let scope = ExtensionIcons.Scope(folder: root, data: root, manifest: manifest.icon)
  let page = Page(body: "", items: view.items, iconScope: scope)
  #expect(page.iconRequests.keys.sorted() == ["image"])
}

@MainActor @Test func aSubmittedExtensionRunRefreshesDataIcons() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = try extensionFolder(
    root, name: "icon-probe",
    script: """
      cp -- fixture.png "$WICKET_DATA_DIR/test.png"
      echo '{"items":[]}'
      """)
  try FileManager.default.copyItem(
    at: fixtureURL("image-icons/release.png"), to: folder.appending(path: "fixture.png"))
  let host = ExtensionHost(folder: root, dataDirectory: root.appending(path: "data"))
  await host.reload()
  let command = try #require(host.commands["extension:icon-probe"])
  let scope = host.iconScope(for: command)
  let path = scope.data.appending(path: "test.png")
  let icon = ExtensionIcons.Request(paths: [path.path], scope: scope)
  let revision = host.iconRevision
  let before = icon.version

  let (preview, _) = try await Headless.extensionReply(command, request: .init(input: ""), host: host)
  #expect(preview == 0 && host.iconRevision == revision)
  try FileManager.default.removeItem(at: path)
  let (status, _) = try await Headless.extensionReply(
    command, request: .init(input: "", action: "submit"), host: host)
  #expect(status == 0 && host.iconRevision == revision + 1)
  #expect(icon.version != before)
  #expect(await ExtensionIcons.load(icon.version).image != nil)
  await host.shutdown()
}

@MainActor @Test func changingOnlyAnIconRefreshesItsRequestWithoutChangingTheCatalog() async throws {
  let root = try scratch().resolvingSymlinksInPath()
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = try extensionFolder(root, name: "status", fields: ["icon": "icon.png"])
  let icon = folder.appending(path: "icon.png")
  try FileManager.default.copyItem(at: fixtureURL("image-icons/release.png"), to: icon)
  let host = ExtensionHost(folder: root)
  host.start()
  await host.firstScan()
  let command = try #require(host.commands["extension:status"])
  let request = ExtensionIcons.Request(paths: ["icon.png"], scope: host.iconScope(for: command))
  let before = request.version
  #expect(await ExtensionIcons.load(before).image != nil)

  var changed: Set<String> = []
  host.onCatalogChange = { changed.formUnion($0) }
  let revision = host.iconRevision
  try Data(contentsOf: fixtureURL("image-icons/favicon.png")).write(to: icon)
  try #require(await eventually(within: .seconds(3)) { host.iconRevision > revision })
  #expect(changed.isEmpty)
  let after = request.version
  #expect(before != after)
  #expect(ExtensionIcons.cached(after) == nil)
  #expect(await ExtensionIcons.load(after).image != nil)
  await host.shutdown()
}

@Test func extensionSymbolColorsRespectLegacyManifestsAndContrast() throws {
  func command(_ color: Any? = nil, id: String = "extension:echo") throws -> ExtensionCommand {
    var fields: [String: Any] = ["name": "Echo", "items": []]
    fields["color"] = color
    let decoder = JSONDecoder()
    let warnings = ExtensionWarnings()
    decoder.userInfo[ExtensionWarnings.key] = warnings
    let manifest = try decoder.decode(
      ExtensionManifest.self, from: JSONSerialization.data(withJSONObject: fields))
    #expect(warnings.messages.isEmpty)
    return ExtensionCommand(id: id, folder: URL(filePath: "/unused"), manifest: manifest)
  }

  let legacy = try command()
  #expect(legacy.iconColor == 0x7C3AED)
  #expect(legacy.manifest.warnings.isEmpty)
  #expect(try command(NSNull()) == legacy)
  #expect(try command(id: "extension:demo").iconColor == 0xB91C1C)
  #expect(try command("#aBcD09").iconColor == 0xABCD09)
  #expect(try command("#FFFFFF").usesDarkSymbol)
  #expect(try !command("#000000").usesDarkSymbol)
  for value: Any in [
    "blue", "#fff", "#000000FF", "123456", "#12345g", " #112233", "#112233\n", 42, true, ["red"],
  ] {
    let invalid = try command(value)
    #expect(invalid.iconColor == legacy.iconColor)
    #expect(invalid.manifest.warnings.count == 1)
  }
}
