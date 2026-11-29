import CryptoKit
import Foundation

/// The official extensions Wicket can install, from `extensions.json`, which each build writes beside
/// the bundled extensions. The signed app vouches for the index, and each entry pins its zip by SHA-256,
/// so there is no other key. Installs go to `extensions/<id>` and are recorded in `extensions-lock.json`
/// in the working folder, beside the folders it describes, so a copied or synced working folder keeps
/// both together.
struct Catalog: Sendable {
  struct Entry: Decodable, Sendable {
    let id: String
    let url: URL
    let sha256: String
    /// The extension's own `wicket.json`, for what a catalog page shows before download.
    let manifest: ExtensionManifest
  }
  /// What an install wrote, so an update can tell an untouched copy from a changed one.
  struct Install: Codable, Sendable, Equatable {
    let version: String?
    let sha256: String
    /// Each file's SHA-256 by path inside the extension folder.
    let files: [String: String]
  }

  let folder: URL
  let entries: [Entry]
  private var extensions: URL { folder.appending(path: "extensions") }

  /// Beside the bundled extensions: `Contents/Resources` in the app. `swift run` has none, an empty catalog.
  static let index = Bundle.main.resourceURL?.appending(path: "extensions.json")

  init(folder: URL, index: URL? = Self.index) throws {
    self.folder = folder
    guard let index, FileManager.default.fileExists(atPath: index.path) else {
      entries = []
      return
    }
    entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: index))
  }

  /// The recorded installs whose folders still exist: one moved to the Trash or deleted by hand is gone.
  func installs() -> [String: Install] {
    Self.installs(in: folder).filter {
      FileManager.default.fileExists(atPath: extensions.appending(path: $0.key).path)
    }
  }

  func entry(_ id: String) throws -> Entry {
    guard let entry = entries.first(where: { $0.id == id }) else {
      throw ExtensionFailure("No extension “\(id)” in the catalog")
    }
    return entry
  }

  /// Downloads, verifies and unpacks an extension, records it, and turns it on.
  func install(_ id: String) async throws {
    let entry = try entry(id)
    if FileManager.default.fileExists(atPath: extensions.appending(path: id).path) {
      throw ExtensionFailure(
        installs()[id] != nil
          ? "\(entry.manifest.name) is already installed"
          : "extensions/\(id) already exists: move it away to install the catalog copy")
    }
    try await place(entry)
    let config = ConfigurationFile(url: folder.appending(path: "config.json"))
    // Without a config.json every extension is on.
    if try !config.isMissing() { try config.setProvider("extension:" + id, enabled: true) }
  }

  /// Deletes an install's folder and its record. Turning an extension off stays a setting.
  func remove(_ id: String) throws {
    var all = Self.installs(in: folder)
    guard all[id] != nil else { throw ExtensionFailure("“\(id)” is not installed from the catalog") }
    let target = extensions.appending(path: id)
    if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
    all[id] = nil
    try save(all)
  }

  /// Replaces each unmodified install the index has a different zip for and keeps changed ones. One that
  /// fails, such as offline, is tried again on the next launch.
  func update() async {
    for (id, install) in installs() {
      guard let entry = entries.first(where: { $0.id == id }), entry.sha256 != install.sha256,
        !Self.changed(extensions.appending(path: id), from: install)
      else { continue }
      try? await place(entry)
    }
  }

  private func place(_ entry: Entry) async throws {
    let name = entry.manifest.name
    let data: Data
    do {
      data = try await URLSession.shared.data(from: entry.url).0
    } catch {
      throw ExtensionFailure("Could not download \(name): \(error.localizedDescription)")
    }
    guard Self.hex(data) == entry.sha256 else {
      throw ExtensionFailure("The download of \(name) does not match the catalog, so nothing was installed")
    }
    let files = FileManager.default
    try files.createDirectory(at: extensions, withIntermediateDirectories: true)
    let staging = try files.url(
      for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: extensions, create: true)
    defer { try? files.removeItem(at: staging) }
    let zip = staging.appending(path: "download.zip")
    let unpacked = staging.appending(path: entry.id)
    try data.write(to: zip)
    let ditto = Process()
    ditto.executableURL = URL(filePath: "/usr/bin/ditto")
    ditto.arguments = ["-x", "-k", zip.path, unpacked.path]
    try ditto.run()
    ditto.waitUntilExit()
    guard ditto.terminationStatus == 0 else { throw ExtensionFailure("Could not unpack \(name)") }
    let install = Install(
      version: entry.manifest.version?.rawValue, sha256: entry.sha256, files: try Self.hashes(of: unpacked))
    let target = extensions.appending(path: entry.id)
    if files.fileExists(atPath: target.path) {
      _ = try files.replaceItemAt(target, withItemAt: unpacked)
    } else {
      try files.moveItem(at: unpacked, to: target)
    }
    var all = Self.installs(in: folder)
    all[entry.id] = install
    try save(all)
  }

  private func save(_ installs: [String: Install]) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try encoder.encode(installs).write(to: Self.lockFile(in: folder), options: .atomic)
  }

  static func lockFile(in folder: URL) -> URL { folder.appending(path: "extensions-lock.json") }

  /// Every record, by extension ID, including ones whose folder is gone.
  static func installs(in folder: URL) -> [String: Install] {
    (try? JSONDecoder().decode([String: Install].self, from: Data(contentsOf: lockFile(in: folder)))) ?? [:]
  }

  /// Any added, removed or edited file. Finder's `.DS_Store` is not a change.
  static func changed(_ folder: URL, from install: Install) -> Bool {
    (try? hashes(of: folder)) != install.files
  }

  private static func hashes(of folder: URL) throws -> [String: String] {
    var hashes: [String: String] = [:]
    for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path)
    where path != ".DS_Store" && !path.hasSuffix("/.DS_Store") {
      var directory: ObjCBool = false
      let url = folder.appending(path: path)
      guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), !directory.boolValue
      else { continue }
      hashes[path] = hex(try Data(contentsOf: url))
    }
    return hashes
  }

  private static func hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}
