import CryptoKit
import Foundation
import Testing

@testable import WicketApp

/// Writes a catalog index for extension folders as `Scripts/build-app.sh` does for Wicket Dev: each folder
/// zipped beside the index, with a file URL and its SHA-256 (or `sha256` instead, for a bad download).
func writeCatalog(
  _ extensions: [URL], to index: URL, sha256: String? = nil, featured: [String] = [], serial: Int = 0,
  minimumApp: [String: String] = [:]
) throws {
  let zips = index.deletingPathExtension().appendingPathExtension("zips")
  try? FileManager.default.removeItem(at: zips)
  try FileManager.default.createDirectory(at: zips, withIntermediateDirectories: true)
  var entries: [Any] = []
  for folder in extensions {
    let id = folder.lastPathComponent
    let zip = zips.appending(path: id + ".zip")
    let ditto = Process()
    ditto.executableURL = URL(filePath: "/usr/bin/ditto")
    ditto.arguments = ["-c", "-k", "--norsrc", "--noextattr", "--noacl", folder.path, zip.path]
    try ditto.run()
    ditto.waitUntilExit()
    let hash =
      try sha256 ?? SHA256.hash(data: Data(contentsOf: zip)).map { String(format: "%02x", $0) }.joined()
    let manifest = try JSONSerialization.jsonObject(
      with: Data(contentsOf: folder.appending(path: "wicket.json")))
    var entry = ["id": id, "url": zip.absoluteString, "sha256": hash, "manifest": manifest]
    entry["order"] = featured.firstIndex(of: id)
    entry["minimumApp"] = minimumApp[id]
    entries.append(entry)
  }
  try JSONSerialization.data(withJSONObject: ["serial": serial, "entries": entries])
    .write(to: index, options: .atomic)
}

private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

@Test(arguments: [
  ("1.3.1", "1.3.0", false),
  ("1.3.1", "1.3.1+fix", false),
  ("1.3.1-rc.2", "1.3.1-rc.10", true),
  ("1.3.1-rc.10", "1.3.1", true),
])
func catalogReleaseRequiresHigherVersionPrecedence(old: String, new: String, increases: Bool) throws {
  let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()
  let process = Process()
  let errors = Pipe()
  process.executableURL = repository.appending(path: "Scripts/check-extension-version.sh")
  process.arguments = [old, new]
  process.standardError = errors
  try process.run()
  let diagnostic = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
  process.waitUntilExit()
  #expect(process.terminationStatus == (increases ? 0 : 1))
  if !increases { #expect(diagnostic.contains("\(old) → \(new)")) }
}

@MainActor @Test func signedCatalogUpdatesInstallsAndSharesTheChosenIndexWithSettings() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = root.appending(path: "config")
  let key = Curve25519.Signing.PrivateKey()
  let bundled = root.appending(path: "bundled.json")
  let remote = root.appending(path: "remote.json")
  let ids = ["stock", "edited", "local", "new-app"]
  let sources = root.appending(path: "source")
  func release(_ version: String) throws -> [URL] {
    try ids.map {
      var fields = ["version": version]
      if version == "2.0.0" { fields["color"] = "#123abc" }
      return try extensionFolder(sources, name: $0, script: "echo \(version)", fields: fields)
    }
  }
  try writeCatalog(try release("1.0.0"), to: bundled, serial: 1)
  let bundledSignature = try key.signature(for: Data(contentsOf: bundled)).base64EncodedData()
  try bundledSignature.write(to: bundled.appendingPathExtension("sig"))
  let future = try extensionFolder(
    sources, name: "future", fields: ["contract": ExtensionManifest.currentContract + 1])
  let unknown = try extensionFolder(sources, name: "unknown", fields: ["futureKey": true])
  try writeCatalog(
    try [future, unknown] + release("2.0.0"), to: remote, serial: 2,
    minimumApp: ["new-app": "1.1.0", "future": "3.0.0"])
  let data = try Data(contentsOf: remote)
  let signature = try key.signature(for: data).base64EncodedData()
  let feed = CatalogIndex.Feed(
    url: URL(string: "https://example.invalid/extensions.json")!, key: key.publicKey,
    fetch: { $0.pathExtension == "sig" ? signature : data })
  let catalog = try Catalog(folder: folder, index: bundled, feed: feed, appVersion: "1.0.0")
  for id in ["stock", "edited", "new-app"] { try await catalog.install(id) }
  let edited = folder.appending(path: "extensions/edited/main.sh")
  try Data("my edits".utf8).write(to: edited)
  let local = try extensionFolder(folder, name: "local", script: "my script")
  try Catalog.mutate(in: folder) { $0.unbundled = true }
  let model = LauncherModel.testing(in: folder)
  model.settingsCommand.catalog = catalog
  let maintenance = Catalog.Maintenance(catalog: catalog, existing: true) {
    model.settingsCommand.catalog = $0
  }
  await maintenance.request()?.value

  for id in ["stock", "edited", "local", "new-app"] {
    let file = folder.appending(path: "extensions/\(id)/wicket.json")
    let manifest = try JSONDecoder().decode(ExtensionManifest.self, from: Data(contentsOf: file))
    #expect(manifest.color == (id == "stock" ? 0x123ABC : nil))
  }
  let installs = Catalog.installs(in: folder).mapValues(\.version)
  #expect(installs == ["stock": "2.0.0", "edited": "1.0.0", "new-app": "1.0.0"])
  #expect(try String(contentsOf: edited, encoding: .utf8) == "my edits")
  #expect(try String(contentsOf: local.appending(path: "main.sh"), encoding: .utf8) == "my script")
  let settings = try #require(model.settingsCommand.catalog)
  #expect(try settings.entry("edited").manifest.version?.rawValue == "2.0.0")
  #expect(throws: ExtensionFailure.self) { try settings.entry("new-app") }
  #expect(throws: ExtensionFailure.self) { try settings.entry("future") }
  #expect(try settings.entry("unknown").id == "unknown")
  let current = try Catalog(folder: folder, index: bundled, feed: feed, appVersion: "1.1.0")
  #expect(try current.entry("new-app").manifest.version?.rawValue == "2.0.0")
}

@Test func signedCatalogRejectsInvalidAndOlderIndexesAndFallsBackOffline() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = root.appending(path: "config")
  let key = Curve25519.Signing.PrivateKey()
  let bundled = root.appending(path: "bundled.json")
  let remote = root.appending(path: "remote.json")
  let sources = root.appending(path: "source")
  let bundledSource = try extensionFolder(sources, name: "bundled")
  let remoteSource = try extensionFolder(sources, name: "remote")
  try writeCatalog([bundledSource], to: bundled, serial: 2)
  let bundledSignature = try key.signature(for: Data(contentsOf: bundled)).base64EncodedData()
  try bundledSignature.write(to: bundled.appendingPathExtension("sig"))
  func catalog(_ fetch: @escaping @Sendable (URL) async throws -> Data) throws -> Catalog {
    let feed = CatalogIndex.Feed(
      url: URL(string: "https://example.invalid/extensions.json")!, key: key.publicKey, fetch: fetch)
    return try Catalog(folder: folder, index: bundled, feed: feed)
  }
  func online(serial: Int, valid: Bool = true) throws -> Catalog {
    try writeCatalog([remoteSource], to: remote, serial: serial)
    let data = try Data(contentsOf: remote)
    let signer = valid ? key : Curve25519.Signing.PrivateKey()
    let signature = try signer.signature(for: data).base64EncodedData()
    return try catalog { $0.pathExtension == "sig" ? signature : data }
  }
  func offline() throws -> Catalog {
    try catalog { _ in throw URLError(.notConnectedToInternet) }
  }
  #expect(try await online(serial: 4, valid: false).refresh() == nil)
  #expect(try await online(serial: 1).refresh() == nil)
  #expect(try await online(serial: 2).refresh() == nil)
  #expect(try offline().entries.map(\.id) == ["bundled"])
  #expect(try await offline().refresh() == nil)
  let newer = try await #require(online(serial: 4).refresh())
  #expect(newer.entries.map(\.id) == ["remote"])
  #expect(try await online(serial: 3).refresh() == nil)
  #expect(try offline().entries.map(\.id) == ["remote"])
  #expect(try await offline().refresh() == nil)

  let cache = folder.appending(path: "extensions-cache.json")
  var cached = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: cache)) as? [String: String])
  cached["signature"] = bundledSignature.base64EncodedString()
  try JSONSerialization.data(withJSONObject: cached).write(to: cache)
  #expect(try offline().entries.map(\.id) == ["bundled"])
  try FileManager.default.removeItem(at: bundled.appendingPathExtension("sig"))
  #expect(try offline().entries.isEmpty)
}

@MainActor @Test func catalogInstallLinkOpensDetailsWithoutInstalling() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let catalog = try twoExtensionCatalog(in: root)
  let model = LauncherModel.testing(in: catalog.folder)
  model.settingsCommand.catalog = catalog
  let navigator = model.navigator
  let surface = RecordingSurface()
  surface.shown = false
  navigator.surface = surface
  let url = try #require(URL(string: "wicket://settings?input=extension-catalog&focus=field:setting-bravo"))
  navigator.open(try #require(Address(url: url)))
  await model.extensions.reload()

  #expect(await eventually { surface.isShown })
  #expect(surface.shows == 1)
  #expect(navigator.viewTitle == "Get Extensions › bravo")
  #expect(navigator.selectedTarget == "#row:install")
  #expect(navigator.selected?.row.title == "Install")
  #expect(Catalog.installs(in: catalog.folder).isEmpty)
  await model.finish()
}

@MainActor @Test func catalogRecognizesLocalCopiesWithoutReplacingThem() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let catalog = try twoExtensionCatalog(in: root)
  let folder = catalog.folder
  let local = try extensionFolder(folder, name: "alpha", script: "echo personal")
  try FileManager.default.removeItem(at: root.appending(path: "extensions.zips/alpha.zip"))
  let failure = await #expect(throws: ExtensionFailure.self) { try await catalog.install("alpha") }
  #expect(failure?.localizedDescription.contains("extensions/alpha already has a manifest") == true)

  try saveProviders([.init("extension:alpha", enabled: false)], in: folder)
  let model = LauncherModel.testing(in: folder)
  model.settingsCommand.catalog = catalog
  model.store.load()
  await model.extensions.reload()
  let nav = model.navigator
  nav.go(SettingsCommand.address("extension-catalog", focus: "field:setting-alpha"))
  #expect(nav.viewTitle == "Get Extensions › alpha")
  #expect(nav.selected?.row.title == "Open in Extensions")
  #expect(!nav.results.contains { $0.row.title == "Install" })
  nav.run()
  #expect(nav.viewTitle == "Extensions › alpha" && nav.page?.fields["enabled"]?.value == "false")
  #expect(nav.results.contains { $0.row.title == "Move to Trash…" })
  #expect(Catalog.installs(in: folder).isEmpty)
  #expect(try String(contentsOf: local.appending(path: "main.sh"), encoding: .utf8) == "echo personal")
  await model.finish()
}

@MainActor @Test func installedAndCatalogRowsOpenDetailsAndKeepTheirOwnOrder() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = root.appending(path: "config")
  let index = root.appending(path: "extensions.json")
  let entries = try [
    extensionFolder(root, name: "alpha"),
    extensionFolder(root, name: "bravo", fields: ["name": "Alpha Bravo"]),
    extensionFolder(root, name: "charlie"),
  ]
  try writeCatalog(entries, to: index, featured: ["bravo"])
  let catalog = try Catalog(folder: folder, index: index)
  try await catalog.install("alpha")
  _ = try extensionFolder(folder, name: "personal")
  let model = LauncherModel.testing(in: folder)
  model.settingsCommand.catalog = catalog
  model.store.start(watching: false)
  await model.extensions.reload()
  let nav = model.navigator
  nav.go(SettingsCommand.address("extensions"))
  #expect(
    nav.results.map(\.row.id)
      == [
        "extension-catalog", "extension:alpha", "apps", "clipboard", "files", "extension:personal",
        "extensions-folder",
      ])
  let installed = try #require(nav.results.first { $0.row.id == "extension:alpha" })
  #expect(installed.row.status == nil && Page.discloses(installed.row))
  nav.select(installed.id)
  nav.run()
  #expect(nav.viewTitle == "Extensions › alpha" && nav.page?.fields["enabled"]?.value == "true")
  #expect(nav.results.first?.row.id == "#field:enabled")
  #expect(nav.escape() && nav.selection == installed.id)
  let turnOff = try #require(nav.actions(of: installed).first { $0.label == "Turn Off" })
  nav.runRow(installed, action: turnOff)
  #expect(nav.selected?.row.status == "Off")
  #expect(exists(folder.appending(path: "extensions/alpha/main.sh")))

  let getExtensions = try #require(nav.results.first { $0.row.id == "extension-catalog" })
  nav.runRow(getExtensions)
  #expect(nav.results.map(\.row.id) == ["bravo", "alpha", "charlie"])
  #expect(nav.results.first { $0.row.id == "alpha" }?.row.status == "Installed")
  #expect(nav.results.allSatisfy { $0.row.actions.map(\.label) == ["Open"] })
  nav.input = "alpha"
  #expect(nav.results.map(\.row.id) == ["alpha", "bravo"])
  nav.run()
  #expect(nav.viewTitle == "Get Extensions › alpha")
  #expect(nav.selected?.row.title == "Open in Extensions")
  nav.run()
  #expect(nav.viewTitle == "Extensions › alpha" && nav.page?.fields["enabled"]?.value == "false")
  await model.finish()
}

@MainActor
@Test(arguments: [(true, false, false), (true, false, true), (false, false, false), (false, true, false)])
func catalogDetailInstallsAndReportsFailure(succeeds: Bool, leaves: Bool, granted: Bool) async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = root.appending(path: "config")
  let index = root.appending(path: "extensions.json")
  let source = try extensionFolder(
    root, name: "echo", fields: ["version": "1.0.0", "permissions": ["accessibility"]])
  try writeCatalog([source], to: index, sha256: succeeds ? nil : String(repeating: "0", count: 64))
  let model = LauncherModel.testing(in: folder)
  var prepared = 0
  model.extensions.permissions = Permissions(
    status: { _ in granted ? .granted : .denied },
    request: { _ in Issue.record("Catalog install requested Calendar access") },
    prepareAccessibility: { prepared += 1 })
  model.settingsCommand.catalog = try Catalog(folder: folder, index: index)
  try saveProviders([.init("extension:echo", enabled: false)], in: folder)
  model.store.load()
  await model.extensions.reload()
  let nav = model.navigator
  let surface = RecordingSurface()
  nav.surface = surface
  nav.go(SettingsCommand.address("extension-catalog/echo"))
  #expect(nav.selectedTarget == "#row:install")
  nav.run()
  #expect(nav.returnAction == nil)
  #expect(nav.page?.blocks.flatMap(\.rows).contains { $0.title == "Installing…" } == true)
  if leaves {
    nav.go(SettingsCommand.address("general"))
    let draws = surface.changes.count
    #expect(await eventually { surface.changes.count > draws })
    #expect(nav.viewTitle == "General")
    #expect(surface.presentation.footerProblem == nil)
    nav.go(SettingsCommand.address("extension-catalog/echo"))
  }

  let title = succeeds ? "Open in Extensions" : "Install"
  #expect(await eventually(within: .seconds(5)) { nav.selected?.row.title == title })
  await nav.settled()
  #expect(prepared == (succeeds && !granted ? 1 : 0))
  #expect(surface.effects.isEmpty)
  #expect((Catalog.installs(in: folder)["echo"]?.version == "1.0.0") == succeeds)
  #expect(model.configuration.isEnabled("extension:echo", extensions: model.extensions.ids) == succeeds)
  if succeeds {
    #expect(surface.presentation.footerProblem == nil)
    #expect(exists(folder.appending(path: "extensions/echo/main.sh")))
    nav.run()
    #expect(nav.viewTitle == "Extensions › echo")
  } else {
    #expect(
      surface.presentation.footerProblem?.contains("does not match the catalog") == (leaves ? nil : true))
    #expect(!exists(folder.appending(path: "extensions/echo")))
  }
  await model.finish()
}

@MainActor @Test func catalogInstallVerifiesTheDownloadEnablesAndRemoves() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let source = try extensionFolder(root.appending(path: "source"), name: "echo", fields: ["version": "1.0.0"])
  let folder = root.appending(path: "config")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  try saveProviders([.init("extension:echo", enabled: false)], in: folder)
  let installed = folder.appending(path: "extensions/echo")

  let index = root.appending(path: "extensions.json")
  try writeCatalog([source], to: index, sha256: String(repeating: "0", count: 64))
  await #expect(throws: ExtensionFailure.self) {
    try await Catalog(folder: folder, index: index).install("echo")
  }
  #expect(!exists(installed))
  #expect(Catalog.installs(in: folder).isEmpty)

  try writeCatalog([source], to: index)
  let catalog = try Catalog(folder: folder, index: index)
  await #expect(throws: ExtensionFailure.self) { try await catalog.install("missing") }
  try await catalog.install("echo")
  #expect(Catalog.installs(in: folder)["echo"]?.version == "1.0.0")
  #expect(exists(installed.appending(path: "main.sh")))
  let config = try Configuration.load(at: folder.appending(path: "config.json"))
  #expect(config.isEnabled("extension:echo", extensions: ["extension:echo"]))
  try await catalog.install("echo")

  let host = ExtensionHost(folder: folder)
  await host.reload()
  let location = try #require(host.locations["extension:echo"])
  #expect(location.source == .installed)
  #expect(!location.changed)
  #expect(host.commands["extension:echo"].map { Edition.sameFolder($0.folder, installed) } == true)

  try Catalog.remove("echo", in: folder)
  #expect(!exists(installed))
  #expect(Catalog.installs(in: folder).isEmpty)
  #expect(throws: ExtensionFailure.self) { try Catalog.remove("echo", in: folder) }

  // Offline: the download fails and nothing is installed.
  try FileManager.default.removeItem(at: index.deletingPathExtension().appendingPathExtension("zips"))
  await #expect(throws: ExtensionFailure.self) { try await catalog.install("echo") }
  #expect(!exists(installed))
}

@Test func catalogReportsHTTPFailuresBeforeVerifyingTheDownload() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let (server, base) = try await serveHTTPFixture(
    in: root,
    source: """
      from http.server import BaseHTTPRequestHandler, HTTPServer
      class Handler(BaseHTTPRequestHandler):
          def do_GET(self):
              self.send_response(int(self.path[1:]))
              self.end_headers()
              self.wfile.write(b'<html>Unavailable</html>')
      server = HTTPServer(('127.0.0.1', 0), Handler)
      print(server.server_port)
      server.serve_forever()
      """)
  defer { server.terminate() }
  let index = root.appending(path: "extensions.json")
  for status in [404, 503, 200] {
    let entry: [String: Any] = [
      "id": "echo", "url": base + "/\(status)", "sha256": String(repeating: "0", count: 64),
      "manifest": ["name": "Echo", "command": ["./main"], "contract": 3],
    ]
    try JSONSerialization.data(withJSONObject: ["serial": 0, "entries": [entry]]).write(to: index)
    let catalog = try Catalog(folder: root, index: index)
    let error = await #expect(throws: ExtensionFailure.self) { try await catalog.install("echo") }
    let expected =
      status == 200
      ? "The download of Echo does not match the catalog, so nothing was installed"
      : "Could not download Echo: HTTP \(status)"
    #expect(error?.localizedDescription == expected)
    #expect(!exists(root.appending(path: "extensions/echo")))
  }
}

@Test func catalogInstallSucceedsIfUpgradeAdoptsTheSameExtensionDuringDownload() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = root.appending(path: "config")
  try saveProviders([.init("extension:calculator")], in: folder)
  let source = try extensionFolder(root, name: "calculator", fields: ["version": "1.0.0"])
  let index = root.appending(path: "extensions.json")
  try writeCatalog([source], to: index)
  let migration = try Catalog(folder: folder, index: index)
  let waiting = DispatchSemaphore(value: 0)
  let resume = DispatchSemaphore(value: 0)
  var catalog = migration
  catalog.willPlace = {
    waiting.signal()
    _ = resume.wait(timeout: .now() + 10)
  }
  let install = Task { [catalog] in try await catalog.install("calculator") }
  defer { resume.signal() }
  #expect(await eventually(within: .seconds(5)) { waiting.wait(timeout: .now()) == .success })
  await migration.adoptBundled(existing: true)
  #expect(try Catalog.lock(in: folder).unbundled == true)
  let adopted = try #require(Catalog.installs(in: folder)["calculator"])
  resume.signal()
  try await install.value
  #expect(Catalog.installs(in: folder)["calculator"] == adopted)
}

@MainActor @Test func catalogMaintenanceRetriesMissedAdoptionAndUpdatesOnceAnHour() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let previousIndex = root.appending(path: "extensions.json")
  let folder = root.appending(path: "config")
  let previousSource = try extensionFolder(root, name: "calculator", fields: ["version": "1.0.0"])
  try writeCatalog([previousSource], to: previousIndex)
  try await Catalog(folder: folder, index: previousIndex).install("calculator")
  try saveProviders([.init("extension:calculator"), .init("extension:units")], in: folder)
  let index = root.appending(path: "new.json")
  let sources = try ["calculator", "units"].map {
    try extensionFolder(root, name: $0, fields: ["version": "2.0.0"])
  }
  try writeCatalog(sources, to: index)
  let catalog = try Catalog(folder: folder, index: index)
  let maintenance = Catalog.Maintenance(catalog: catalog, existing: true)
  let downloads = root.appending(path: "new.zips")
  let offline = root.appending(path: "offline")
  try FileManager.default.moveItem(at: downloads, to: offline)

  let start = ContinuousClock.now
  let launch = try #require(maintenance.request(now: start))
  #expect(maintenance.request(now: start + .seconds(3600)) == nil)
  await launch.value
  #expect(try Catalog.lock(in: catalog.folder).unbundled == nil)
  #expect(Catalog.installs(in: catalog.folder)["calculator"]?.version == "1.0.0")
  #expect(Catalog.installs(in: catalog.folder)["units"] == nil)

  try FileManager.default.moveItem(at: offline, to: downloads)
  #expect(maintenance.request(now: start + .seconds(3599)) == nil)
  let shown = try #require(maintenance.request(now: start + .seconds(3600)))
  await shown.value
  #expect(try Catalog.lock(in: catalog.folder).unbundled == true)
  #expect(
    Catalog.installs(in: catalog.folder).mapValues(\.version) == ["calculator": "2.0.0", "units": "2.0.0"])
}

@MainActor @Test(arguments: [false, true])
func settingsRestoreOriginalRequiresConfirmation(confirm: Bool) async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let previous = try twoExtensionCatalog(in: root)
  let folder = previous.folder
  try await previous.install("alpha")
  let target = folder.appending(path: "extensions/alpha")
  let script = target.appending(path: "main.sh")
  let personal = target.appending(path: "personal.json")
  try Data("edited".utf8).write(to: script)
  try Data("personal".utf8).write(to: personal)
  let index = root.appending(path: "new.json")
  let source = try extensionFolder(
    root, name: "alpha", script: "echo current", fields: ["version": "2.0.0"])
  try writeCatalog([source], to: index)
  try saveProviders([.init("extension:alpha", enabled: false)], in: folder)
  let model = LauncherModel.testing(in: folder)
  model.settingsCommand.catalog = try Catalog(folder: folder, index: index)
  model.store.load()
  let config = try Data(contentsOf: model.store.url)
  await model.extensions.reload()
  let nav = model.navigator
  nav.go(SettingsCommand.extensionAddress("extension:alpha"))

  let restore = try #require(nav.results.first { $0.row.id == "#row:restore-original" })
  #expect(nav.page?.blocks.flatMap(\.rows).first { $0.target == restore.row.id }?.value == "Update available")
  #expect(restore.row.title == "Restore Original…")
  nav.runRow(restore)
  #expect(nav.selectedTarget == ConfirmationContent.target(false))
  #expect(nav.page?.confirmation?.allow == "Restore Original")
  #expect(try String(contentsOf: script, encoding: .utf8) == "edited")
  if confirm { nav.move(1) }
  nav.run()
  #expect(!nav.inDetail)

  if confirm {
    #expect(await eventually { model.extensions.locations["extension:alpha"]?.changed == false })
    #expect(!nav.results.contains { $0.row.id == "#row:restore-original" })
  }
  #expect(try String(contentsOf: script, encoding: .utf8) == (confirm ? "echo current" : "edited"))
  #expect(Catalog.installs(in: folder)["alpha"]?.version == (confirm ? "2.0.0" : "1.0.0"))
  #expect(try String(contentsOf: personal, encoding: .utf8) == "personal")
  #expect(try Data(contentsOf: model.store.url) == config)
  await model.finish()
}

@MainActor @Test func catalogUpdateReplacesEditedDocsAndKeepsEditedCode() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let sources = root.appending(path: "source")
  func release(_ version: String) throws -> [URL] {
    try ["same", "mine"].map {
      let source = try extensionFolder(
        sources, name: $0, script: "echo \(version)", fields: ["version": version])
      try Data("README \(version)".utf8).write(to: source.appending(path: "README.md"))
      try Data("LICENSE \(version)".utf8).write(to: source.appending(path: "LICENSE"))
      return source
    }
  }
  let folder = root.appending(path: "config")
  let first = root.appending(path: "first.json")
  let original = try release("1.0.0")
  let obsolete = original[0].appending(path: "assets/obsolete.txt")
  try FileManager.default.createDirectory(
    at: obsolete.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data("old asset".utf8).write(to: obsolete)
  try writeCatalog(original, to: first)
  for id in ["same", "mine"] { try await Catalog(folder: folder, index: first).install(id) }
  let stock = folder.appending(path: "extensions/same")
  let readme = stock.appending(path: "README.md")
  let license = stock.appending(path: "LICENSE")
  try Data("My notes".utf8).write(to: readme)
  try Data("My license".utf8).write(to: license)
  let mine = folder.appending(path: "extensions/mine/main.sh")
  try Data("echo mine".utf8).write(to: mine)
  let personal = stock.appending(path: "assets/user.json")
  try Data("saved data".utf8).write(to: personal)

  let host = ExtensionHost(folder: folder)
  await host.reload()
  #expect(host.locations["extension:same"]?.changed == false)
  #expect(host.locations["extension:mine"]?.changed == true)

  let second = root.appending(path: "second.json")
  try FileManager.default.removeItem(at: obsolete.deletingLastPathComponent())
  try writeCatalog(try release("1.1.0"), to: second)
  let catalog = try Catalog(folder: folder, index: second)
  await catalog.update()

  let installs = Catalog.installs(in: folder)
  #expect(installs["same"]?.version == "1.1.0")
  #expect(try String(contentsOf: personal, encoding: .utf8) == "saved data")
  #expect(!exists(stock.appending(path: "assets/obsolete.txt")))
  let same = stock.appending(path: "main.sh")
  #expect(try String(contentsOf: same, encoding: .utf8) == "echo 1.1.0")
  #expect(installs["mine"]?.version == "1.0.0")
  #expect(try String(contentsOf: mine, encoding: .utf8) == "echo mine")
  #expect(try String(contentsOf: readme, encoding: .utf8) == "README 1.1.0")
  #expect(try String(contentsOf: license, encoding: .utf8) == "LICENSE 1.1.0")
  await host.reload()
  #expect(host.locations["extension:same"]?.changed == false)
  #expect(host.locations["extension:mine"]?.changed == true)
  #expect(host.locations["extension:mine"]?.source == .installed)

  // A rebuild of the same version has a new zip but is not an update.
  let rebuilt = sources.appending(path: "extensions/same")
  try Data("echo rebuilt".utf8).write(to: rebuilt.appending(path: "main.sh"))
  try writeCatalog([rebuilt], to: second)
  await (try Catalog(folder: folder, index: second)).update()
  #expect(try String(contentsOf: same, encoding: .utf8) == "echo 1.1.0")
}

@MainActor @Test func catalogUpdateKeepsACopyEditedOrRemovedDuringTheDownload() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let sources = root.appending(path: "source")
  let folder = root.appending(path: "config")
  let index = root.appending(path: "extensions.json")
  func release(_ version: String) throws {
    let source = try extensionFolder(
      sources, name: "echo", script: "echo \(version)", fields: ["version": version])
    try writeCatalog([source], to: index)
  }
  try release("1.0.0")
  try await Catalog(folder: folder, index: index).install("echo")
  try release("1.1.0")
  let script = folder.appending(path: "extensions/echo/main.sh")

  var edit = try Catalog(folder: folder, index: index)
  edit.willPlace = { try? Data("echo mine".utf8).write(to: script) }
  await edit.update()
  #expect(try String(contentsOf: script, encoding: .utf8) == "echo mine")
  #expect(Catalog.installs(in: folder)["echo"]?.version == "1.0.0")

  try Data("echo 1.0.0".utf8).write(to: script)
  var remove = try Catalog(folder: folder, index: index)
  remove.willPlace = { _ = try? Catalog.remove("echo", in: folder) }
  await remove.update()
  #expect(!exists(script.deletingLastPathComponent()))
  #expect(Catalog.installs(in: folder).isEmpty)
}

@MainActor @Test(arguments: [false, true])
func settingsConfirmsRemovalAndPreservesConfiguration(edited: Bool) async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let catalog = try twoExtensionCatalog(in: root)
  let folder = catalog.folder
  try await catalog.install("alpha")
  let source = folder.appending(path: "extensions/alpha")
  let script = source.appending(path: "main.sh")
  let personal = source.appending(path: "personal.json")
  try Data("personal".utf8).write(to: personal)
  try saveProviders([.init("extension:alpha", enabled: false)], in: folder)
  let model = LauncherModel.testing(in: folder)
  model.settingsCommand.catalog = catalog
  model.store.load()
  let configuration = try Data(contentsOf: model.store.url)
  let trash = root.appending(path: "Trash")
  model.extensions.moveToTrash = { try FileManager.default.moveItem(at: $0, to: trash) }
  await model.extensions.reload()
  let nav = model.navigator
  nav.go(SettingsCommand.address("extensions"))
  if edited {
    try Data("edited".utf8).write(to: script)
    await model.extensions.reload()
    #expect(nav.results.first { $0.row.id == "extension:alpha" }?.row.status == "Edited")
  }
  nav.runRow(try #require(nav.results.first { $0.row.id == "extension:alpha" }))
  let removal = try #require(
    nav.results.first { $0.row.id == (edited ? "#row:trash" : "#row:remove") })
  #expect(removal.row.title == (edited ? "Move to Trash…" : "Remove"))
  nav.runRow(removal)
  #expect(nav.selectedTarget == ConfirmationContent.target(false))
  nav.run()
  #expect(exists(script))
  nav.runRow(removal)
  #expect(nav.page?.confirmation?.allow == (edited ? "Move to Trash" : "Remove"))
  nav.move(1)
  nav.run()
  #expect(nav.viewTitle == "Extensions")
  #expect(!exists(script))
  #expect(Catalog.installs(in: folder).isEmpty)
  #expect(try Data(contentsOf: model.store.url) == configuration)
  let retained = edited ? trash.appending(path: "personal.json") : personal
  #expect(exists(retained))
  if edited {
    #expect(try Data(contentsOf: trash.appending(path: "main.sh")) == Data("edited".utf8))
  }
  await model.finish()
}

@MainActor @Test func trashingKeepsTheFolderWhileItsRecordCannotBeRead() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let source = try extensionFolder(root.appending(path: "source"), name: "echo", fields: ["version": "1.0.0"])
  let folder = root.appending(path: "config")
  let index = root.appending(path: "extensions.json")
  try writeCatalog([source], to: index)
  try await Catalog(folder: folder, index: index).install("echo")
  let host = ExtensionHost(folder: folder)
  var moved = false
  host.moveToTrash = { _ in moved = true }
  await host.reload()
  let lock = folder.appending(path: "extensions-lock.json")
  try Data("{".utf8).write(to: lock)

  #expect(throws: ExtensionFailure.self) { try host.trash("extension:echo") }
  #expect(!moved)
  #expect(try Data(contentsOf: lock) == Data("{".utf8))
}

@MainActor @Test(arguments: [false, true])
func anExistingUserKeepsTheEnabledFormerlyBundledExtensionsOnce(linked: Bool) async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let sources = try ["calculator", "window", "units"].map {
    try extensionFolder(root.appending(path: "source"), name: $0)
  }
  let folder = root.appending(path: "config")
  let index = root.appending(path: "extensions.json")
  try writeCatalog(sources, to: index)
  let zips = index.deletingPathExtension().appendingPathExtension("zips")
  let offline = root.appending(path: "offline")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  try saveProviders(
    [.init("extension:calculator"), .init("extension:units"), .init("extension:window", enabled: false)],
    in: folder)
  let mine = try extensionFolder(
    linked ? root.appending(path: "custom") : folder, name: "units", script: "echo mine")
  if linked {
    let target = folder.appending(path: "extensions/units")
    try FileManager.default.createDirectory(
      at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: target, withDestinationURL: mine)
  }
  let catalog = try Catalog(folder: folder, index: index)

  // Offline: nothing is installed and the next launch tries again.
  try FileManager.default.moveItem(at: zips, to: offline)
  await catalog.adoptBundled(existing: true)
  #expect(try Catalog.lock(in: folder).unbundled == nil)
  #expect(!exists(folder.appending(path: "extensions/calculator")))

  try FileManager.default.moveItem(at: offline, to: zips)
  await catalog.adoptBundled(existing: true)
  #expect(try Catalog.lock(in: folder).unbundled == true)
  #expect(Catalog.installs(in: folder).keys.sorted() == ["calculator"])
  #expect(!exists(folder.appending(path: "extensions/window")))
  #expect(try String(contentsOf: mine.appending(path: "main.sh"), encoding: .utf8) == "echo mine")

  // Once: a removal stays removed.
  try Catalog.remove("calculator", in: folder)
  await catalog.adoptBundled(existing: true)
  #expect(!exists(folder.appending(path: "extensions/calculator")))
  // Removing also turns it off, which keeps an unfinished adoption from installing it again.
  let ids = ["extension:calculator", "extension:window"]
  #expect(
    try !Configuration.load(at: folder.appending(path: "config.json")).isEnabled(
      "extension:calculator", extensions: ids))
}

@MainActor @Test(arguments: [true, false])
func trashDuringBundledMigrationSurvivesRetry(headless: Bool) async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = root.appending(path: "config")
  let source = try extensionFolder(root.appending(path: "source"), name: "calculator")
  let index = root.appending(path: "extensions.json")
  try writeCatalog([source], to: index)
  let catalog = try Catalog(folder: folder, index: index)
  try await catalog.install("calculator")
  try saveProviders([.init("extension:calculator")], in: folder)
  let target = folder.appending(path: "extensions/calculator")
  try Data("edited".utf8).write(to: target.appending(path: "main.sh"))
  let config = folder.appending(path: "config.json")
  let saved = try Data(contentsOf: config)
  try Data("{".utf8).write(to: config)
  #expect(throws: DecodingError.self) {
    try Catalog.remove("calculator", in: folder) { _ in Issue.record("Moved before reading config") }
  }
  try saved.write(to: config)
  #expect(throws: CocoaError.self) {
    try Catalog.remove("calculator", in: folder) { _ in throw CocoaError(.fileWriteNoPermission) }
  }
  #expect(try Data(contentsOf: config) == saved)
  let move = { (url: URL) in try FileManager.default.moveItem(at: url, to: root.appending(path: "Trash")) }
  if headless {
    try Catalog.remove("calculator", in: folder, trashEdits: move)
  } else {
    let host = ExtensionHost(folder: folder)
    host.moveToTrash = move
    await host.reload()
    try host.trash("extension:calculator")
    await host.shutdown()
  }
  await catalog.adoptBundled(existing: true)
  #expect(!exists(target))
  #expect(try Catalog.lock(in: folder).unbundled == true)
}

@Test func bundledMigrationRespectsDisableDuringDownload() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let source = try extensionFolder(root.appending(path: "source"), name: "calculator")
  let index = root.appending(path: "extensions.json")
  try writeCatalog([source], to: index)
  try saveProviders([.init("extension:calculator")], in: root)
  var catalog = try Catalog(folder: root, index: index)
  catalog.willPlace = { try? saveProviders([], in: root) }
  await catalog.adoptBundled(existing: true)
  #expect(!exists(root.appending(path: "extensions/calculator")))
  #expect(try Catalog.lock(in: root).unbundled == true)
}

@MainActor @Test func aNewUserGetsNoFormerlyBundledExtensions() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let source = try extensionFolder(root.appending(path: "source"), name: "calculator")
  let folder = root.appending(path: "config")
  let index = root.appending(path: "extensions.json")
  try writeCatalog([source], to: index)
  let catalog = try Catalog(folder: folder, index: index)
  await catalog.adoptBundled(existing: false)
  // From the second launch on, config.json exists, but the first launch's mark holds.
  try Configuration().save(at: folder.appending(path: "config.json"))
  await catalog.adoptBundled(existing: true)
  #expect(try Catalog.lock(in: folder).unbundled == true)
  #expect(!exists(folder.appending(path: "extensions/calculator")))
}

@Test func adoptionWaitsForCompatibleBundledEntriesAndSkipsNewExtensions() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let sources = try ["calculator", "units", "system"].map {
    try extensionFolder(root.appending(path: "source"), name: $0)
  }
  var configuration = Configuration()
  configuration.providers += ["weather", "window", "shell", "links-search", "caffeinate", "calendar"].map {
    .init("extension:" + $0, enabled: false)
  }
  try configuration.save(at: root.appending(path: "config.json"))
  let index = root.appending(path: "extensions.json")
  try writeCatalog(sources, to: index, minimumApp: ["units": "1.1.0"])

  await (try Catalog(folder: root, index: index, appVersion: "1.0.0")).adoptBundled(existing: true)
  #expect(try Catalog.lock(in: root).unbundled == nil)
  #expect(Catalog.installs(in: root).keys.sorted() == ["calculator"])

  await (try Catalog(folder: root, index: index, appVersion: "1.1.0")).adoptBundled(existing: true)
  #expect(try Catalog.lock(in: root).unbundled == true)
  #expect(Catalog.installs(in: root).keys.sorted() == ["calculator", "units"])
  #expect(!exists(root.appending(path: "extensions/system")))
}

@Test func catalogAdoptionFillsADataOnlyFolderOnceCollisionsAreCleared() async throws {
  let root = try scratch()
  let files = FileManager.default
  defer { try? files.removeItem(at: root) }
  let source = try extensionFolder(root.appending(path: "source"), name: "links-search")
  let assets = source.appending(path: "assets/icons")
  try files.createDirectory(at: assets, withIntermediateDirectories: true)
  try Data("stock".utf8).write(to: assets.appending(path: "stock.txt"))
  let index = root.appending(path: "extensions.json")
  try writeCatalog([source], to: index)
  let home = root.appending(path: "config")
  let folder = home.appending(path: "extensions/links-search")
  try files.createDirectory(at: folder, withIntermediateDirectories: true)
  let config = home.appending(path: "config.json")
  try saveProviders([.init("extension:links-search")], in: home)
  try ConfigurationFile(url: config).edit { $0["migratedPersonalItems"] = ["links-search"] }
  let user = folder.appending(path: "user.json")
  let personal = Data(#"{"items":[{"id":"docs","title":"Docs","url":"https://example.com/"}]}"#.utf8)
  try personal.write(to: user)
  let collision = folder.appending(path: "main.sh")
  try Data("mine".utf8).write(to: collision)
  let catalog = try Catalog(folder: home, index: index)

  await catalog.adoptBundled(existing: true)
  #expect(try Catalog.lock(in: home).unbundled == nil)
  #expect(Catalog.installs(in: home).isEmpty)
  #expect(!exists(folder.appending(path: "wicket.json")))
  #expect(try String(contentsOf: collision, encoding: .utf8) == "mine")

  try files.moveItem(at: collision, to: folder.appending(path: "personal.sh"))
  await catalog.adoptBundled(existing: true)
  #expect(try Catalog.lock(in: home).unbundled == true)
  #expect(Catalog.installs(in: home)["links-search"] != nil)
  #expect(exists(folder.appending(path: "wicket.json")) && exists(collision))
  #expect(try Data(contentsOf: user) == personal)
  #expect(try String(contentsOf: folder.appending(path: "personal.sh"), encoding: .utf8) == "mine")
  #expect(try Configuration.load(at: config).extensions["links-search"] == nil)

  try Catalog.remove("links-search", in: home)
  #expect(Catalog.installs(in: home).isEmpty)
  #expect(try files.contentsOfDirectory(atPath: folder.path).sorted() == ["personal.sh", "user.json"])
  #expect(try Data(contentsOf: user) == personal)
}

@Test func legacyItemHotkeysAreDroppedBeforeAdoptingExtensions() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let source = try extensionFolder(root.appending(path: "source"), name: "window")
  let index = root.appending(path: "extensions.json")
  try writeCatalog([source], to: index)
  let file = ConfigurationFile(url: root.appending(path: "config.json"))
  try saveProviders([.init("extension:window")], in: root)
  try file.edit { config in
    config["hotkeys"] = [
      ["keys": "ctrl+option+1", "address": "wicket://window?user-item=left"],
      ["keys": "ctrl+option+2", "address": "wicket://window?user-item=right"],
      ["keys": "ctrl+option+3", "address": "wicket://window?item=restore"],
    ]
  }

  await (try Catalog(folder: root, index: index)).adoptBundled(existing: true)
  #expect(try Catalog.lock(in: root).unbundled == true)
  #expect(Catalog.installs(in: root)["window"] != nil)
  #expect(
    try Configuration.load(at: file.url).hotkeys.map(\.target.description) == ["wicket://window?item=restore"]
  )
}

@Test(arguments: [false, true]) func catalogAdoptionReplacesOnlyRetiredStockFiles(edited: Bool) async throws {
  let root = try scratch()
  let files = FileManager.default
  defer { try? files.removeItem(at: root) }
  let source = try extensionFolder(
    root.appending(path: "source"), name: "units", fields: ["version": "1.0.0"])
  let index = root.appending(path: "extensions.json")
  try writeCatalog([source], to: index)
  let extensions = root.appending(path: "extensions")
  try files.createDirectory(at: extensions, withIntermediateDirectories: true)
  let units = extensions.appending(path: "units")
  try files.copyItem(at: fixtureURL("retired-units"), to: units)
  let notes = Data("my notes".utf8)
  try notes.write(to: units.appending(path: "notes.txt"))
  let program = units.appending(path: "main.py")
  if edited { try (Data(contentsOf: program) + Data("# mine\n".utf8)).write(to: program) }
  try saveProviders([.init("extension:units")], in: root)

  await (try Catalog(folder: root, index: index)).adoptBundled(existing: true)
  #expect(try Catalog.lock(in: root).unbundled == true)
  #expect(try Data(contentsOf: units.appending(path: "notes.txt")) == notes)
  if edited {
    #expect(Catalog.installs(in: root).isEmpty)
    #expect(try String(contentsOf: program, encoding: .utf8).hasSuffix("# mine\n"))
  } else {
    #expect(Catalog.installs(in: root)["units"]?.version == "1.0.0")
    #expect(!exists(program) && exists(units.appending(path: "main.sh")))
  }
}

@Test(arguments: [false, true]) func catalogAdoptionConvertsLegacyItemsAndWindowMoves(quicklinksOn: Bool)
  async throws
{
  let root = try scratch()
  let files = FileManager.default
  defer { try? files.removeItem(at: root) }
  let index = root.appending(path: "extensions.json")
  try writeCatalog(["links-search", "window"].map { officialExtensions.appending(path: $0) }, to: index)
  let links = root.appending(path: "extensions/links-search")
  try files.createDirectory(at: links, withIntermediateDirectories: true)
  let user = links.appending(path: "user.json")
  let items = Data(
    #"""
    {"items":[
      {"id":"docs","title":"Docs","url":"https://example.com/"},
      {"id":"fixed","title":"Fixed","actions":[{"type":"run","action":"open-link","background": true,
        "fields":{"query":"fixed","template":"https://example.com/?q={query}"}}]}]}
    """#.utf8
  )
  try Data("malformed legacy file".utf8).write(to: user)
  let file = ConfigurationFile(url: root.appending(path: "config.json"))
  try saveProviders(
    [.init("extension:links-search", enabled: quicklinksOn), .init("extension:window")], in: root)
  let move = [
    "id": "legacy", "title": "Coding", "future": "kept",
    "definition": #"{"kind":"move","placement":{"display":"current","rect":[0,0,0.5,1]}}"#,
  ]
  let target = try #require(HotkeyTarget("wicket://window?entry=moves/legacy"))
  try file.bind(Shortcut("ctrl+option+1"), to: target)
  try file.set("window", to: ["moves": [move]], in: "extensions")

  let catalog = try Catalog(folder: root, index: index)
  await catalog.adoptBundled(existing: true)
  #expect(try Catalog.lock(in: root).unbundled == nil)
  #expect(Catalog.installs(in: root)["window"] != nil)

  try items.write(to: user)
  await catalog.adoptBundled(existing: true)
  #expect(try Catalog.lock(in: root).unbundled == true)
  #expect((Catalog.installs(in: root)["links-search"] != nil) == quicklinksOn)
  let configuration = try Configuration.load(at: file.url)
  #expect(configuration.hotkeys.map(\.target) == [target])
  #expect(configuration.extensions["links-search"]?["links"].array.first?["id"].string == "docs")
  let expected = [
    "id": "legacy", "title": "Coding", "future": "kept", "anchor": "left",
    "width": "50", "height": "100",
  ]
  #expect(
    configuration.extensions["window"]?["moves"].array == [.object(expected.mapValues(JSONValue.string))])
  let (commands, _, _) = ExtensionHost.discover(root.appending(path: "extensions"))
  let fixed = try #require(commands["extension:my-items"]?.items.first)
  #expect(fixed.id == "fixed")
  #expect(configuration.isEnabled("extension:my-items", extensions: commands.keys) == quicklinksOn)
  let action = try #require(fixed.actions.first)
  #expect(
    action.kind
      == .run(
        Address(
          extensionName: "links-search",
          fields: [
            "query": "fixed", "template": "https://example.com/?q={query}",
          ], action: "open-link", background: true)))

  let saved = try Data(contentsOf: file.url)
  await catalog.adoptBundled(existing: true)
  #expect(try Data(contentsOf: file.url) == saved)
}

/// The index an unbundled Wicket reads beside its executable, holding the official calculator.
let testCatalog: Void = {
  try! writeCatalog(
    [officialExtensions.appending(path: "calculator")], to: testProducts.appending(path: "extensions.json"))
}()

@Test func headlessCatalogInstallsListsAndRemoves() async throws {
  _ = testCatalog
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let (listed, list) = try await cli(root, ["--catalog"], official: false)
  #expect(listed == 0)
  let entry = try #require(list.array.first { $0["id"] == .string("calculator") })
  #expect(entry["name"] == .string("Calculator"))
  #expect(entry["installed"] == .null)

  let target = root.appending(path: "extensions/calculator")
  try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
  let personal = target.appending(path: "user.json")
  try Data("saved data".utf8).write(to: personal)
  try saveProviders([.init("extension:calculator", enabled: false)], in: root)
  let (installStatus, installed) = try await cli(root, ["--install", "calculator"], official: false)
  #expect(installStatus == 0)
  #expect(installed["installed"] == entry["version"])
  #expect(installed["changed"] == .bool(false))
  #expect(installed["updateAvailable"] == .bool(false))
  let config = try Configuration.load(at: root.appending(path: "config.json"))
  #expect(config.isEnabled("extension:calculator", extensions: ["extension:calculator"]))
  let (_, report) = try await cli(root, ["--diagnose", "extensions"], official: false)
  let calculator = report.array.first { $0["id"] == .string("extension:calculator") }
  #expect(calculator?["source"] == .string("installed from catalog"))

  let (unknown, error) = try await cli(root, ["--install", "nope"], official: false)
  #expect(unknown == 1)
  #expect(error["error"].string?.contains("nope") == true)

  let readme = target.appending(path: "README.md")
  #expect(
    try Data(contentsOf: readme)
      == Data(contentsOf: officialExtensions.appending(path: "calculator/README.md")))
  #expect(Catalog.installs(in: root)["calculator"]?.files["README.md"] != nil)
  try Data("edited".utf8).write(to: readme)
  try Catalog.mutate(in: root) { lock in
    let install = try #require(lock.installs["calculator"])
    lock.installs["calculator"] = .init(version: "0.0.0", files: install.files)
  }
  let (editedStatus, editedList) = try await cli(root, ["--catalog"], official: false)
  let edited = try #require(editedList.array.first { $0["id"] == .string("calculator") })
  #expect(editedStatus == 0)
  #expect(edited["changed"] == .bool(false) && edited["updateAvailable"] == .bool(true))
  try saveProviders([.init("extension:calculator", enabled: false)], in: root)
  let (restoreStatus, restored) = try await cli(root, ["--restore-original", "calculator"], official: false)
  #expect(restoreStatus == 0)
  #expect(restored["changed"] == .bool(false))
  #expect(restored["installed"] == entry["version"])
  #expect(
    try Data(contentsOf: readme)
      == Data(contentsOf: officialExtensions.appending(path: "calculator/README.md")))
  let restoredConfig = try Configuration.load(at: root.appending(path: "config.json"))
  #expect(!restoredConfig.isEnabled("extension:calculator", extensions: ["extension:calculator"]))
  let (removed, result) = try await cli(root, ["--remove", "calculator"], official: false)
  #expect(removed == 0)
  #expect(result["removal"] == .string("removedFiles"))
  #expect(try FileManager.default.contentsOfDirectory(atPath: target.path) == ["user.json"])
  #expect(try String(contentsOf: personal, encoding: .utf8) == "saved data")
}

@MainActor @Test func headlessRemovalTrashesEditsAndExtrasTogether() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let catalog = try twoExtensionCatalog(in: root)
  let folder = catalog.folder
  try await catalog.install("alpha")
  try await catalog.install("bravo")
  let config = folder.appending(path: "config.json")
  var settings = Configuration()
  settings.providers = [.init("extension:alpha")]
  settings.extensions = ["alpha": .object(["color": .string("blue")])]
  settings.hotkeys = [.init(keys: try Shortcut("ctrl+option+left"), target: .init(target: "extension:alpha"))]
  try settings.save(at: config)
  let saved = try Data(contentsOf: config)
  let source = folder.appending(path: "extensions/alpha")
  let trash = root.appending(path: "Trash")
  try Data("edited".utf8).write(to: source.appending(path: "main.sh"))
  try Data("personal".utf8).write(to: source.appending(path: "personal.json"))

  // Settings may have confirmed Remove just before the edit.
  #expect(throws: ExtensionFailure.self) { try Catalog.remove("alpha", in: folder) }
  let args = ["--remove", "extension:alpha"]
  #expect(throws: CocoaError.self) {
    try Catalog.remove("alpha", in: folder) { _ in throw CocoaError(.fileWriteNoPermission) }
  }
  #expect(try Catalog.lock(in: folder).installs["alpha"] != nil)
  #expect(try Data(contentsOf: config) == saved)

  // Alpha is installed but absent from the bundled index.
  let response = try await Headless.catalog(args, in: folder) {
    try FileManager.default.moveItem(at: $0, to: trash)
  }
  let result = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(response))
  #expect(result["id"] == .string("alpha"))
  #expect(result["removal"] == .string("trashedFolder"))
  #expect(!exists(source))
  #expect(try Data(contentsOf: trash.appending(path: "main.sh")) == Data("edited".utf8))
  #expect(try Data(contentsOf: trash.appending(path: "personal.json")) == Data("personal".utf8))
  #expect(try Catalog.lock(in: folder).installs.keys.sorted() == ["bravo"])
  #expect(try Data(contentsOf: config) == saved)
}

@Test func catalogReinstallsAnExtensionDeletedByHand() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = root.appending(path: "config")
  let index = root.appending(path: "extensions.json")
  try writeCatalog([try extensionFolder(root, name: "alpha")], to: index)
  let catalog = try Catalog(folder: folder, index: index)
  let installed = folder.appending(path: "extensions/alpha")
  try await catalog.install("alpha")
  // Personal data left behind must not make the record look installed.
  try FileManager.default.removeItem(at: installed)
  try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
  try Data("{}".utf8).write(to: installed.appending(path: "user.json"))
  try await catalog.install("alpha")
  #expect(exists(installed.appending(path: "main.sh")))
  #expect(exists(installed.appending(path: "user.json")))
}

private func twoExtensionCatalog(in root: URL) throws -> Catalog {
  let index = root.appending(path: "extensions.json")
  try writeCatalog(
    try ["alpha", "bravo"].map {
      try extensionFolder(root, name: $0, fields: ["version": "1.0.0"])
    }, to: index)
  return try Catalog(folder: root.appending(path: "config"), index: index)
}

@Test func catalogInstallKeepsARecordWhileItsManifestIsMissing() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let catalog = try twoExtensionCatalog(in: root)
  try await catalog.install("alpha")
  let manifest = catalog.folder.appending(path: "extensions/alpha/wicket.json")
  let backup = root.appending(path: "saved.json")
  try FileManager.default.moveItem(at: manifest, to: backup)
  try await catalog.install("bravo")
  #expect(Catalog.installs(in: catalog.folder).keys.sorted() == ["bravo"])
  try FileManager.default.moveItem(at: backup, to: manifest)
  #expect(Catalog.installs(in: catalog.folder)["alpha"]?.version == "1.0.0")
  try await catalog.install("alpha")
  try Catalog.remove("alpha", in: catalog.folder)
  #expect(Catalog.installs(in: catalog.folder).keys.sorted() == ["bravo"])
}

@Test(arguments: [false, true])
func catalogUndoesPlacementWhenRecordCannotBeSaved(replacing: Bool) async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let catalog = try twoExtensionCatalog(in: root)
  let files = FileManager.default
  let target = catalog.folder.appending(path: "extensions/alpha")
  let program = target.appending(path: "main.sh")
  let extra = target.appending(path: "user.json")
  let edit = Data("local".utf8)
  try files.createDirectory(
    at: catalog.folder.appending(path: "extensions"), withIntermediateDirectories: true)
  if replacing {
    try await catalog.install("alpha")
    try edit.write(to: program)
    try edit.write(to: extra)
  }
  func place() async throws {
    if replacing { try await catalog.restoreOriginal("alpha") } else { try await catalog.install("alpha") }
  }
  // The extensions directory remains writable, but the record beside it cannot be replaced.
  try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: catalog.folder.path)
  await #expect(throws: (any Error).self) { try await place() }
  try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: catalog.folder.path)
  if replacing {
    #expect(try Data(contentsOf: program) == edit)
    #expect(try Data(contentsOf: extra) == edit)
  } else {
    #expect(!exists(target))
  }
  try await place()
  #expect(try Data(contentsOf: program) != edit)
  #expect(Catalog.installs(in: catalog.folder)["alpha"]?.version == "1.0.0")
}

@Test func catalogMutationsPreserveAnUndecodableLock() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let catalog = try twoExtensionCatalog(in: root)
  try await catalog.install("alpha")
  let lock = catalog.folder.appending(path: "extensions-lock.json")
  let saved = try Data(contentsOf: lock)
  let truncated = Data("{".utf8)
  try truncated.write(to: lock)
  let failure = await #expect(throws: ExtensionFailure.self) { try await catalog.install("bravo") }
  #expect(failure?.localizedDescription.contains("extensions-lock.json") == true)
  await #expect(throws: ExtensionFailure.self) { try await catalog.install("alpha") }
  #expect(throws: ExtensionFailure.self) { try Catalog.remove("alpha", in: catalog.folder) }
  #expect(try Data(contentsOf: lock) == truncated)
  #expect(!exists(catalog.folder.appending(path: "extensions/bravo")))
  #expect(exists(catalog.folder.appending(path: "extensions/alpha/wicket.json")))
  try saved.write(to: lock)
  try Catalog.remove("alpha", in: catalog.folder)
  try await catalog.install("alpha")
}
