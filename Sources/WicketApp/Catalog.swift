import CryptoKit
import Foundation

/// The official extensions Wicket can install, from `extensions.json`, which each build writes into the
/// app's resources. The signed app vouches for the index, and each entry pins its zip by SHA-256,
/// so there is no other key. An install updates when the index has a newer manifest `version`; the
/// hashes only verify downloads, since every build zips anew. Installs go to `extensions/<id>` and are
/// recorded in `extensions-lock.json` in the working folder, beside the folders it describes, so a copied
/// or synced working folder keeps both together.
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
    /// Each file's SHA-256 by path inside the extension folder.
    let files: [String: String]
  }

  let folder: URL
  let entries: [Entry]
  private var extensions: URL { folder.appending(path: "extensions") }

  /// `Contents/Resources` in the app. `swift run` has none, an empty catalog.
  static let index = Bundle.main.resourceURL?.appending(path: "extensions.json")

  init(folder: URL, index: URL? = Self.index) throws {
    self.folder = folder
    guard let index, FileManager.default.fileExists(atPath: index.path) else {
      entries = []
      return
    }
    entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: index))
  }

  /// Runs between download and placement, so a test can change the folder in between.
  var willPlace: @Sendable () -> Void = {}

  func entry(_ id: String) throws -> Entry {
    guard let entry = entries.first(where: { $0.id == id }) else {
      throw ExtensionFailure("No extension “\(id)” in the catalog")
    }
    return entry
  }

  /// Downloads, verifies and unpacks an extension, records it, and turns it on.
  func install(_ id: String) async throws {
    let entry = try entry(id)
    try vacant(entry, Self.installs(in: folder))
    try await place(entry, over: nil)
    let config = ConfigurationFile(url: folder.appending(path: "config.json"))
    // Without a config.json every extension is on.
    if try !config.isMissing() { try config.setProvider("extension:" + id, enabled: true) }
  }

  /// Deletes an install's folder and its record. Turning an extension off stays a setting.
  func remove(_ id: String) throws {
    try Self.mutate(in: folder) { lock in
      guard lock.installs[id] != nil else {
        throw ExtensionFailure("“\(id)” is not installed from the catalog")
      }
      try FileManager.default.removeItem(at: extensions.appending(path: id))
      lock.installs[id] = nil
    }
  }

  /// Wicket up to 0.11 bundled the official extensions. Once per working folder, this installs each one
  /// an `existing` user had on and has no folder for, so updating keeps them; a same-named folder of the
  /// user's own stays theirs. One that fails, such as offline, is tried again on the next launch. A new
  /// user gets none, since onboarding offers the choice. The mark means a later removal is never undone.
  func adoptBundled(existing: Bool) async {
    guard !entries.isEmpty, Self.lock(in: folder).unbundled != true else { return }
    if existing {
      guard let configuration = try? Configuration.load(at: folder.appending(path: "config.json"))
      else { return }
      let ids = entries.map { "extension:" + $0.id }
      var failed = false
      for entry in entries
      where configuration.isEnabled("extension:" + entry.id, extensions: ids)
        && !FileManager.default.fileExists(atPath: extensions.appending(path: entry.id).path)
      {
        do { try await place(entry, over: nil) } catch { failed = true }
      }
      guard !failed else { return }
    }
    try? Self.mutate(in: folder) { $0.unbundled = true }
  }

  /// Replaces each unmodified install the index has a newer version of and keeps changed ones. One that
  /// fails, such as offline, is tried again on the next launch.
  func update() async {
    for (id, install) in Self.installs(in: folder) {
      guard let entry = entries.first(where: { $0.id == id }), let new = entry.manifest.version,
        install.version.flatMap(ExtensionManifest.Version.init)?.precedes(new) ?? true,
        !Self.changed(extensions.appending(path: id), from: install)
      else { continue }
      try? await place(entry, over: install)
    }
  }

  /// Places a download where nothing is (`over: nil`) or over the unchanged copy of `over`. Both are
  /// checked again at the end, after the download, so a copy edited or removed meanwhile stays as it is.
  private func place(_ entry: Entry, over old: Install?) async throws {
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
    let install = Install(version: entry.manifest.version?.rawValue, files: try Self.hashes(of: unpacked))
    let target = extensions.appending(path: entry.id)
    willPlace()
    try Self.mutate(in: folder) { lock in
      if let old {
        guard lock.installs[entry.id] == old, !Self.changed(target, from: old) else {
          throw ExtensionFailure("\(name) changed while downloading, so it was kept")
        }
        _ = try files.replaceItemAt(target, withItemAt: unpacked)
      } else {
        try vacant(entry, lock.installs)
        try files.moveItem(at: unpacked, to: target)
      }
      lock.installs[entry.id] = install
    }
  }

  private func vacant(_ entry: Entry, _ installs: [String: Install]) throws {
    guard FileManager.default.fileExists(atPath: extensions.appending(path: entry.id).path) else { return }
    throw ExtensionFailure(
      installs[entry.id] != nil
        ? "\(entry.manifest.name) is already installed"
        : "extensions/\(entry.id) already exists: move it away to install the catalog copy")
  }

  /// `extensions-lock.json`.
  struct Lock: Codable {
    var installs: [String: Install]
    /// Set once `adoptBundled` is done.
    var unbundled: Bool?
  }

  /// Changes the folders and their record while other Wicket processes wait, so two at once cannot each
  /// save only their own record. The lock is on the `extensions` folder, which the record never replaces.
  static func mutate(in folder: URL, _ change: (inout Lock) throws -> Void) throws {
    let extensions = folder.appending(path: "extensions")
    try FileManager.default.createDirectory(at: extensions, withIntermediateDirectories: true)
    let descriptor = open(extensions.path, O_RDONLY)
    guard descriptor >= 0 else {
      throw CocoaError(.fileReadNoPermission, userInfo: [NSURLErrorKey: extensions])
    }
    defer { close(descriptor) }
    flock(descriptor, LOCK_EX)
    var lock = lock(in: folder)
    try change(&lock)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try encoder.encode(lock).write(to: folder.appending(path: "extensions-lock.json"), options: .atomic)
  }

  /// Only records whose folder still exists. One deleted by hand is not installed, and the next change
  /// drops its record.
  static func lock(in folder: URL) -> Lock {
    var lock =
      (try? JSONDecoder().decode(
        Lock.self, from: Data(contentsOf: folder.appending(path: "extensions-lock.json"))))
      ?? Lock(installs: [:])
    lock.installs = lock.installs.filter {
      FileManager.default.fileExists(atPath: folder.appending(path: "extensions/" + $0.key).path)
    }
    return lock
  }

  /// Every install by extension ID.
  static func installs(in folder: URL) -> [String: Install] { lock(in: folder).installs }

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
