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
    try await place(entry, as: .install)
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
  /// an `existing` user had on, preserving personal files and local manifests. Failures retry on the next
  /// launch. A new user gets none, since onboarding offers the choice. The mark keeps removals removed.
  func adoptBundled(existing: Bool) async {
    let lock = Self.lock(in: folder)
    guard !entries.isEmpty, lock.unbundled != true else { return }
    if existing {
      guard let configuration = try? Configuration.load(at: folder.appending(path: "config.json"))
      else { return }
      let ids = entries.map { "extension:" + $0.id }
      var failed = false
      for entry in entries
      where configuration.isEnabled("extension:" + entry.id, extensions: ids)
        && lock.installs[entry.id] == nil
      {
        do {
          if let adoption = try Self.adoption(at: extensions.appending(path: entry.id)) {
            try await place(entry, as: .adopt(adoption))
          }
        } catch { failed = true }
      }
      guard !failed else { return }
    }
    try? Self.mutate(in: folder) { lock in
      guard lock.unbundled != true else { return }
      if existing {
        // A switched-off extension may still have saved items to convert, even without a local manifest.
        let fallbacks = entries.compactMap { entry -> (String, ExtensionManifest)? in
          guard (try? Self.adoption(at: extensions.appending(path: entry.id))) != nil else { return nil }
          return ("extension:" + entry.id, entry.manifest)
        }
        try ListMigration.run(Dictionary(uniqueKeysWithValues: fallbacks), root: extensions)
      }
      lock.unbundled = true
    }
  }

  /// Replaces each unmodified install the index has a newer version of and keeps changed ones. One that
  /// fails, such as offline, is tried again on the next launch.
  func update() async {
    for (id, install) in Self.installs(in: folder) {
      guard let entry = entries.first(where: { $0.id == id }), let new = entry.manifest.version,
        install.version.flatMap(ExtensionManifest.Version.init)?.precedes(new) ?? true,
        !Self.changed(extensions.appending(path: id), from: install)
      else { continue }
      try? await place(entry, as: .update(install))
    }
  }

  private enum Placement {
    case install
    case update(Install)
    case adopt(Adoption)
  }

  /// Checks the destination again after the download so edits made meanwhile survive.
  private func place(_ entry: Entry, as placement: Placement) async throws {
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
      switch placement {
      case .update(let old):
        guard lock.installs[entry.id] == old, !Self.changed(target, from: old) else {
          throw ExtensionFailure("\(name) changed while downloading, so it was kept")
        }
        _ = try files.replaceItemAt(target, withItemAt: unpacked)
      case .install:
        try vacant(entry, lock.installs)
        try files.moveItem(at: unpacked, to: target)
      case .adopt(let adoption):
        guard lock.unbundled != true, lock.installs[entry.id] == nil,
          try Self.adoption(at: target) == adoption
        else { throw ExtensionFailure("\(name) changed while downloading, so it was kept") }
        switch adoption {
        case .vacant: try files.moveItem(at: unpacked, to: target)
        case .merge(let stock):
          // Merge off to the side so a collision leaves every original file in place.
          let merged = staging.appending(path: "merged")
          try files.copyItem(at: target, to: merged)
          for path in stock { try files.removeItem(at: merged.appending(path: path)) }
          try Self.addFiles(from: unpacked, to: merged)
          _ = try files.replaceItemAt(target, withItemAt: merged)
        }
      }
      lock.installs[entry.id] = install
    }
  }

  private enum Adoption: Equatable {
    case vacant
    case merge(stock: [String])
  }

  private static func adoption(at target: URL) throws -> Adoption? {
    var info = stat()
    guard lstat(target.path, &info) == 0 else {
      if errno == ENOENT { return .vacant }
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    let directory = info.st_mode & S_IFMT == S_IFDIR
    if lstat(target.appending(path: "wicket.json").path, &info) == 0 {
      guard directory, let stock = retiredFiles(in: target) else { return nil }
      return .merge(stock: stock)
    }
    guard directory else { throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: target]) }
    return .merge(stock: [])
  }

  private static func addFiles(from source: URL, to destination: URL) throws {
    let files = FileManager.default
    for item in try files.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isDirectoryKey]) {
      let target = destination.appending(path: item.lastPathComponent)
      var info = stat()
      if lstat(target.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
        try item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
      {
        try addFiles(from: item, to: target)
      } else {
        try files.copyItem(at: item, to: target)
      }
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
