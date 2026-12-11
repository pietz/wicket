import CryptoKit
import Foundation

/// Each use adds 1, and the score halves every week. Group picks by keyed identifier so the
/// empty input can sum their scores without keeping the original paths or queries.
struct UsageStore: Sendable {
  struct Entry: Codable, Sendable, Equatable {
    var score: Double
    var at: Date

    func decayed(at now: Date) -> Double {
      score * pow(0.5, max(0, now.timeIntervalSince(at)) / UsageStore.halfLife)
    }
  }

  static let halfLife: TimeInterval = 7 * 24 * 3600
  private var key = SymmetricKey(size: .bits256)
  private(set) var entries: [String: [String: Entry]] = [:]

  private func digest(_ text: String) -> String {
    Data(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key)).base64EncodedString()
  }

  private static func normalized(_ query: String) -> String {
    String(String.UnicodeScalarView(Fold.query(query).compactMap(Unicode.Scalar.init)))
  }

  /// A fixed-width identifier digest separates the two parts of the pair.
  func frecency(_ id: String, query: String? = nil, now: Date) -> Double {
    guard !entries.isEmpty else { return 0 }
    let item = digest(id)
    guard let picks = entries[item] else { return 0 }
    guard let query else { return picks.values.reduce(0) { $0 + $1.decayed(at: now) } }
    return picks[digest(item + Self.normalized(query))]?.decayed(at: now) ?? 0
  }

  mutating func record(_ id: String, query: String = "", now: Date) {
    let item = digest(id)
    let pair = digest(item + Self.normalized(query))
    let score = entries[item]?[pair]?.decayed(at: now) ?? 0
    entries[item, default: [:]][pair] = Entry(score: score + 1, at: now)
  }

  mutating func prune(now: Date) {
    entries = entries.compactMapValues { picks in
      let remaining = picks.filter { $0.value.decayed(at: now) >= 0.01 }
      return remaining.isEmpty ? nil : remaining
    }
  }

  static func load(from url: URL, legacy: URL? = nil, migrate: Bool = true) -> UsageStore {
    var store = UsageStore()
    let secret = url.deletingPathExtension().appendingPathExtension("key")
    if FileManager.default.fileExists(atPath: secret.path) {
      guard (try? preparePrivateDirectory(url.deletingLastPathComponent())) != nil,
        let data = regularFile(secret), data.count == 32
      else { return store }
      store.key = SymmetricKey(data: data)
      if let data = regularFile(url) {
        guard let entries = try? JSONDecoder().decode([String: [String: Entry]].self, from: data)
        else { return store }
        store.entries = entries
        store.prune(now: Date())
      }
    }
    if let legacy, let data = regularFile(legacy), store.importPicks(data) {
      store.prune(now: Date())
      if migrate, (try? store.save(to: url)) != nil, regularFile(legacy) == data {
        try? FileManager.default.removeItem(at: legacy)
      }
    }
    return store
  }

  private static func regularFile(_ url: URL) -> Data? {
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
      attributes[.type] as? FileAttributeType == .typeRegular
    else { return nil }
    return try? Data(contentsOf: url)
  }

  /// 0.0.x used the same values but raw IDs as keys. Require the entire newer pair format
  /// before removing anything. Old extension picks can't distinguish patterns or arguments.
  private mutating func importPicks(_ data: Data) -> Bool {
    let decoder = JSONDecoder()
    guard let old = try? decoder.decode([String: Entry].self, from: data), !old.isEmpty,
      let objects = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]],
      objects.values.allSatisfy({ $0.count == 2 })
    else { return false }
    var imported = entries
    for (name, entry) in old {
      guard let pair = try? decoder.decode([String].self, from: Data(name.utf8)), pair.count == 2,
        Self.normalized(pair[1]) == pair[1], entry.score > 0
      else { return false }
      guard let colon = pair[0].firstIndex(of: ":") else { return false }
      let provider = String(pair[0][..<colon])
      guard provider == "apps" || provider == "files" else {
        guard
          CommandDirectory.registered.contains(where: { $0.row.provider == provider })
            || (Int(provider) != nil && pair[0][colon...].hasPrefix(":extension:"))
        else { return false }
        continue
      }
      let item = digest(pair[0])
      let pick = digest(item + pair[1])
      if imported[item]?[pick] == nil { imported[item, default: [:]][pick] = entry }
    }
    entries = imported
    return true
  }

  func save(to url: URL) throws {
    try preparePrivateDirectory(url.deletingLastPathComponent())
    let secret = url.deletingPathExtension().appendingPathExtension("key")
    let bytes = key.withUnsafeBytes { Data($0) }
    if !FileManager.default.fileExists(atPath: secret.path) {
      try bytes.write(to: secret, options: .withoutOverwriting)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: secret.path)
    }
    guard Self.regularFile(secret) == bytes else { throw CocoaError(.fileWriteUnknown) }
    try JSONEncoder().encode(entries).write(to: url, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
  }
}
