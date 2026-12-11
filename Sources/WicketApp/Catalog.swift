import CryptoKit
import Foundation

/// The official extensions Wicket can install. An install updates when the catalog has a newer
/// manifest version. The SHA-256 pins verify downloads. Installs go to `extensions/<id>` and
/// `extensions-lock.json` stays beside them when the working folder is copied or synced.
struct Catalog: Sendable {
  struct Entry: Decodable, Sendable {
    let id: String
    let url: URL
    let sha256: String
    let order: Int?
    /// The extension's own `wicket.json`, for what a catalog page shows before download.
    let manifest: ExtensionManifest

    func hasUpdate(for install: Install) -> Bool {
      guard let version = manifest.version else { return false }
      return install.version.flatMap(ExtensionVersion.init)?.precedes(version) ?? true
    }
  }
  /// What an install wrote, so an update can tell an untouched copy from a changed one.
  struct Install: Codable, Sendable, Equatable {
    let version: String?
    /// Each file's SHA-256 by path inside the extension folder.
    let files: [String: String]
  }

  /// Launch and panel shows share one retry window. Downloads and file work stay off the main actor.
  @MainActor final class Maintenance {
    private var catalog: Catalog
    let existing: Bool
    private let onRefresh: (Catalog) -> Void
    private var nextAttempt: ContinuousClock.Instant?
    private var running = false

    init(catalog: Catalog, existing: Bool, onRefresh: @escaping (Catalog) -> Void = { _ in }) {
      self.catalog = catalog
      self.existing = existing
      self.onRefresh = onRefresh
    }

    @discardableResult
    func request(now: ContinuousClock.Instant = .now) -> Task<Void, Never>? {
      guard catalog.feed != nil || !catalog.entries.isEmpty,
        !running, nextAttempt.map({ now >= $0 }) ?? true
      else { return nil }
      nextAttempt = now + .seconds(3600)
      running = true
      return Task {
        if let updated = await Task.detached(priority: .utility, operation: catalog.refresh).value {
          catalog = updated
          onRefresh(updated)
        }
        await Task.detached(priority: .utility) { [catalog, existing] in
          await catalog.adoptBundled(existing: existing)
          await catalog.update()
        }.value
        running = false
      }
    }
  }

  let folder: URL
  var entries: [Entry] { selected.index.entries }
  private var selected: CatalogIndex
  private let feed: CatalogIndex.Feed?
  private var extensions: URL { folder.appending(path: "extensions") }

  /// `Contents/Resources` in the app.
  static let index = Bundle.main.resourceURL?.appending(path: "extensions.json")

  init(
    folder: URL, index: URL? = Self.index, feed: CatalogIndex.Feed? = .official,
    appVersion: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
  ) throws {
    self.folder = folder
    let appVersion = appVersion.flatMap(ExtensionVersion.init)
    var feed = feed
    feed?.appVersion = appVersion
    self.feed = feed
    if let feed {
      let bundled = index.flatMap(feed.bundled(at:)) ?? .empty
      selected = feed.cached(in: folder).map { bundled.newest($0) } ?? bundled
    } else if let index, FileManager.default.fileExists(atPath: index.path) {
      selected = try CatalogIndex(data: Data(contentsOf: index), appVersion: appVersion)
    } else {
      selected = .empty
    }
  }

  func refresh() async -> Catalog? {
    guard let feed else { return nil }
    let remote = await feed.download()
    let latest = feed.save(selected, remote: remote, in: folder)
    guard latest.index.serial > selected.index.serial else { return nil }
    var catalog = self
    catalog.selected = latest
    return catalog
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
    let lock = try Self.lock(in: folder)
    let target = extensions.appending(path: id)
    if try lock.installs[id] == nil || !Self.hasManifest(in: target) {
      _ = try Self.installPaths(id, at: target, adopting: false)
      try await place(entry, as: .install())
    }
    let config = ConfigurationFile(url: folder.appending(path: "config.json"))
    // Without a config.json every extension is on.
    if try !config.isMissing() { try config.setProvider("extension:" + id, enabled: true) }
  }

  /// Restores the recorded files to the current catalog version while keeping the extension's settings.
  func restoreOriginal(_ id: String) async throws {
    let entry = try entry(id)
    let target = extensions.appending(path: id)
    guard let install = try Self.lock(in: folder).installs[id], try Self.isExtensionDirectory(at: target)
    else { throw ExtensionFailure("“\(id)” is not installed from the catalog") }
    try await place(entry, as: .replace(install, restoring: true))
  }

  static func moveToTrash(_ url: URL) throws {
    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
  }

  enum Removal: String, Encodable { case removedFiles, trashedFolder }

  /// Settings confirms file removal separately from moving the whole folder to Trash.
  @discardableResult
  static func remove(_ id: String, in folder: URL, trashEdits: ((URL) throws -> Void)? = nil) throws
    -> Removal
  {
    var removal = Removal.removedFiles
    try mutate(in: folder) { lock in
      guard !id.isEmpty, id != ".", id != "..", !id.contains("/"), let install = lock.installs[id] else {
        throw ExtensionFailure("“\(id)” is not installed from the catalog")
      }
      let target = folder.appending(path: "extensions/" + id)
      if try kind(at: target) != nil, changed(target, from: install) {
        guard let trashEdits else {
          throw ExtensionFailure("“\(id)” has edits. Use Move to Trash to preserve them.")
        }
        try lock.trash(target, in: folder, using: trashEdits)
        removal = .trashedFolder
        return
      }
      // Off first, so an unfinished adoption of the formerly bundled extensions doesn't bring it back
      // and an unreadable config leaves the removal to retry. Install turns it on again.
      let config = ConfigurationFile(url: folder.appending(path: "config.json"))
      if try !config.isMissing() { try config.setProvider("extension:" + id, enabled: false) }
      try removeFiles(install.files.keys, from: target)
      try prune(target)
      lock.installs[id] = nil
    }
    return removal
  }

  private static let bundledIn011 = [
    "calculator", "units", "weather", "window", "shell", "links-search", "caffeinate", "calendar",
  ]

  private static func stillEnabled(_ id: String, in file: ConfigurationFile) throws -> Bool {
    let provider = "extension:" + id
    return try Configuration.load(at: file.url).isEnabled(provider, extensions: [provider])
  }

  /// Once per working folder, this installs each formerly bundled extension
  /// an `existing` user had on, preserving personal files and local manifests. A new user gets none,
  /// since Setup offers the choice. The mark keeps removals removed.
  func adoptBundled(existing: Bool) async {
    guard !entries.isEmpty, let lock = try? Self.lock(in: folder), lock.unbundled != true else { return }
    if existing {
      guard let configuration = try? Configuration.load(at: folder.appending(path: "config.json"))
      else { return }
      let ids = Self.bundledIn011.map { "extension:" + $0 }
      var failed = false
      for id in Self.bundledIn011
      where configuration.isEnabled("extension:" + id, extensions: ids) && lock.installs[id] == nil {
        do {
          if try Self.filesToReplace(at: extensions.appending(path: id), adopting: true) != nil {
            try await place(entry(id), as: .install(adopting: true))
          }
        } catch { failed = true }
      }
      guard !failed else { return }
    }
    try? Self.mutate(in: folder) { lock in
      guard lock.unbundled != true else { return }
      if existing {
        // A switched-off extension may still have saved items to convert, even without a local manifest.
        let fallbacks = Self.bundledIn011.compactMap { id -> (String, ExtensionManifest)? in
          guard let entry = try? entry(id),
            (try? Self.filesToReplace(at: extensions.appending(path: id), adopting: true)) != nil
          else { return nil }
          return ("extension:" + id, entry.manifest)
        }
        try ListMigration.run(Dictionary(uniqueKeysWithValues: fallbacks), root: extensions)
      }
      lock.unbundled = true
    }
  }

  /// Replaces each unmodified install the index has a newer version of and keeps changed ones.
  func update() async {
    guard let lock = try? Self.lock(in: folder) else { return }
    for (id, install) in lock.installs {
      guard let entry = entries.first(where: { $0.id == id }), entry.hasUpdate(for: install),
        !Self.changed(extensions.appending(path: id), from: install)
      else { continue }
      try? await place(entry, as: .replace(install))
    }
  }

  private enum Placement {
    case install(adopting: Bool = false)
    case replace(Install, restoring: Bool = false)
  }

  /// Checks the destination again after the download so automatic updates keep edits made meanwhile.
  private func place(_ entry: Entry, as placement: Placement) async throws {
    let name = entry.manifest.name
    let (data, response): (Data, URLResponse)
    do {
      (data, response) = try await URLSession.shared.data(from: entry.url)
    } catch {
      throw ExtensionFailure("Could not download \(name): \(error.localizedDescription)")
    }
    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
      throw ExtensionFailure("Could not download \(name): HTTP \(http.statusCode)")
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
    try Self.mutate(in: folder) { lock, undo in
      let replacing: [String]
      switch placement {
      case .replace(let old, let restoring):
        guard lock.installs[entry.id] == old,
          try restoring ? Self.isExtensionDirectory(at: target) : !Self.changed(target, from: old)
        else {
          throw ExtensionFailure("\(name) changed while downloading, so it was kept")
        }
        replacing = Array(old.files.keys)
      case .install(let adopting):
        if adopting {
          // A removal during the download takes precedence over the original configuration.
          let config = ConfigurationFile(url: folder.appending(path: "config.json"))
          guard lock.unbundled != true, try Self.stillEnabled(entry.id, in: config) else { return }
        }
        if lock.installs[entry.id] != nil, try Self.hasManifest(in: target) { return }
        replacing = try Self.installPaths(entry.id, at: target, adopting: adopting)
      }
      if try Self.kind(at: target) == nil {
        try files.moveItem(at: unpacked, to: target)
        undo = { try files.moveItem(at: target, to: unpacked) }
      } else {
        // Merge off to the side so a collision leaves every original file in place.
        let merged = staging.appending(path: "merged")
        try files.copyItem(at: target, to: merged)
        try Self.removeFiles(replacing, from: merged)
        try Self.addFiles(from: unpacked, to: merged)
        // Keep the original in same-volume staging until the record is safely written.
        func swap() throws {
          guard renamex_np(merged.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
          }
        }
        try swap()
        undo = swap
      }
      lock.installs[entry.id] = install
    }
  }

  private static func installPaths(_ id: String, at target: URL, adopting: Bool) throws -> [String] {
    guard let paths = try filesToReplace(at: target, adopting: adopting) else {
      throw ExtensionFailure(
        "extensions/\(id) already has a manifest: move it away to install the catalog copy")
    }
    return paths
  }

  private static func filesToReplace(at target: URL, adopting: Bool) throws -> [String]? {
    guard let kind = try Self.kind(at: target) else { return [] }
    if try Self.kind(at: target.appending(path: "wicket.json")) != nil {
      return adopting && kind == S_IFDIR ? retiredFiles(in: target) : nil
    }
    guard kind == S_IFDIR else { throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: target]) }
    return []
  }

  private static func kind(at item: URL) throws -> mode_t? {
    var info = stat()
    if lstat(item.path, &info) == 0 { return info.st_mode & S_IFMT }
    if errno == ENOENT || errno == ENOTDIR { return nil }
    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }

  private static func removeFiles(_ paths: some Sequence<String>, from target: URL) throws {
    func remove(_ parts: ArraySlice<Substring>, from folder: URL) throws {
      guard let name = parts.first, try kind(at: folder) == S_IFDIR else { return }
      let item = folder.appending(path: String(name))
      if parts.count == 1 {
        if let kind = try kind(at: item), kind != S_IFDIR {
          try FileManager.default.removeItem(at: item)
        }
      } else {
        try remove(parts.dropFirst(), from: item)
        try prune(item)
      }
    }
    for path in paths {
      let parts = path.split(separator: "/", omittingEmptySubsequences: false)
      guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { continue }
      try remove(parts[...], from: target)
    }
  }

  private static func prune(_ folder: URL) throws {
    if rmdir(folder.path) != 0, errno != ENOTEMPTY, errno != ENOENT, errno != ENOTDIR {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }

  private static func addFiles(from source: URL, to destination: URL) throws {
    let files = FileManager.default
    for item in try files.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isDirectoryKey]) {
      let target = destination.appending(path: item.lastPathComponent)
      if try kind(at: target) == S_IFDIR,
        try item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
      {
        try addFiles(from: item, to: target)
      } else {
        try files.copyItem(at: item, to: target)
      }
    }
  }

  /// `extensions-lock.json`.
  struct Lock: Codable {
    var installs: [String: Install]
    /// Set once `adoptBundled` is done.
    var unbundled: Bool?

    mutating func trash(_ target: URL, in folder: URL, using move: (URL) throws -> Void) throws {
      let id = target.lastPathComponent
      let config = ConfigurationFile(url: folder.appending(path: "config.json"))
      // Check the migration's config before moving anything. A failed move leaves it untouched.
      let disable =
        try unbundled != true && Catalog.bundledIn011.contains(id)
        && !config.isMissing() && Catalog.stillEnabled(id, in: config)
      try move(target)
      if disable { try config.setProvider("extension:" + id, enabled: false) }
      installs[id] = nil
    }
  }

  /// Changes the folders and their record while other Wicket processes wait, so two at once cannot each
  /// save only their own record. The lock is on the `extensions` folder, which the record never replaces.
  static func mutate(in folder: URL, _ change: (inout Lock) throws -> Void) throws {
    try mutate(in: folder) { lock, _ in try change(&lock) }
  }

  private static func mutate(
    in folder: URL, _ change: (inout Lock, inout () throws -> Void) throws -> Void
  ) throws {
    let extensions = folder.appending(path: "extensions")
    try FileManager.default.createDirectory(at: extensions, withIntermediateDirectories: true)
    let descriptor = open(extensions.path, O_RDONLY)
    guard descriptor >= 0 else {
      throw CocoaError(.fileReadNoPermission, userInfo: [NSURLErrorKey: extensions])
    }
    defer { close(descriptor) }
    flock(descriptor, LOCK_EX)
    var lock = try lock(in: folder)
    var rollback: () throws -> Void = {}
    try change(&lock, &rollback)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    do {
      try encoder.encode(lock).write(to: folder.appending(path: "extensions-lock.json"), options: .atomic)
    } catch {
      try rollback()
      throw error
    }
  }

  static func lock(in folder: URL) throws -> Lock {
    let url = folder.appending(path: "extensions-lock.json")
    do {
      guard try kind(at: url) != nil else { return Lock(installs: [:]) }
      return try JSONDecoder().decode(Lock.self, from: Data(contentsOf: url))
    } catch {
      throw ExtensionFailure("Could not read extensions-lock.json: \(error.localizedDescription)")
    }
  }

  private static func hasManifest(in extensionFolder: URL) throws -> Bool {
    try kind(at: extensionFolder.appending(path: "wicket.json")) != nil
  }

  private static func isExtensionDirectory(at target: URL) throws -> Bool {
    try kind(at: target) == S_IFDIR && hasManifest(in: target)
  }

  /// A hand-deleted extension is absent from listings even while its record is still on disk.
  static func installs(in folder: URL) -> [String: Install] {
    (try? lock(in: folder).installs.filter {
      (try? hasManifest(in: folder.appending(path: "extensions/\($0.key)"))) == true
    }) ?? [:]
  }

  /// A recorded file other than the package README or license was removed or edited.
  static func changed(_ folder: URL, from install: Install) -> Bool {
    guard (try? kind(at: folder)) == S_IFDIR else { return true }
    return install.files.contains { path, hash in
      guard path != "README.md", path != "LICENSE" else { return false }
      guard let data = try? Data(contentsOf: folder.appending(path: path)) else { return true }
      return hex(data) != hash
    }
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

  // Shipped sources identify stock copies even though the binary varies with architecture and signing.
  private static let releasedCopies: [String: Set<String>] = [
    "units": [
      "2e2fc50d60375a1bbcb2b44473e3770ae54c4a6b653a1989548f8923e616a913",  // 0.1.0–0.1.2 (Python)
      "49c113315f8660efe5ae712bf6dfd0dcf4e70dfd92953242b2209bfbb3a0c1c7",  // 0.1.3–0.3.4 (Python)
      "454a37227c89194c6bb31a840e231e5f96fcdbd8ad241e0f8205e79fef46f97c",  // 0.3.5–0.3.10
      "0233260e83fd192ac1bb286c3ab664d4559345ecc283d6a9300384ab04072409",  // 0.4.0–0.5.1
      "f994d83ff2c7b75b14032c537c4ee9d0dcd0e84988dcb3639f525acd3ceb3bee",  // 0.6.0
    ],
    "window": [
      "5dc4346c7bc1b75df4acd52020530050b8c88e3edd48bcbb45603dff64a17423",  // 0.3.5–0.3.7
      "3e3cc69264bb21bcc78b04b72fb8a49850a0010754ee1d539263d9e18d22365a",  // 0.3.8–0.3.10
      "a244c611e78cb50c66dade79b38b572b1d0cf4f73cd63c485f464855dd00dbe1",  // 0.4.0
      "6818c51e8eca95ec1c3d6c7509a68f64ee9b6c88b15650b85541fb0036458b6d",  // 0.5.0–0.5.1
      "e4d81e5982661a10418626a1f84c027fd94e13f9f12c5ad1405be4e37acfad92",  // 0.6.0
    ],
  ]
  private static func retiredFiles(in folder: URL) -> [String]? {
    func isFile(_ name: String) -> Bool {
      var info = stat()
      return lstat(folder.appending(path: name).path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }
    guard let known = releasedCopies[folder.lastPathComponent], isFile("wicket.json"),
      let manifest = try? Data(contentsOf: folder.appending(path: "wicket.json")),
      let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
    else { return nil }
    var hash = SHA256()
    hash.update(data: manifest)
    let sources = files.filter { $0.hasSuffix(".swift") }.sorted()
    let program = sources.isEmpty ? ["main.py"] : sources
    for name in program {
      guard isFile(name), let source = try? Data(contentsOf: folder.appending(path: name)) else { return nil }
      if !sources.isEmpty { hash.update(data: Data((name + "\0").utf8)) }
      hash.update(data: source)
    }
    guard known.contains(hash.finalize().map { String(format: "%02x", $0) }.joined()) else { return nil }
    return ["wicket.json"] + program + (isFile("main") && !sources.isEmpty ? ["main"] : [])
  }
}
