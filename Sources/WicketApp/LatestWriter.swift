import Foundation
import os

/// Serial writes, newest pending value only. Submission never blocks the keystroke path.
final class LatestWriter<Value: Sendable>: Sendable {
  private let task: Task<Void, Never>
  private let continuation: AsyncStream<Value>.Continuation

  init(write: @escaping @Sendable (Value) async -> Void) {
    let (values, continuation) = AsyncStream.makeStream(
      of: Value.self, bufferingPolicy: .bufferingNewest(1))
    self.continuation = continuation
    task = Task.detached(priority: .utility) {
      for await value in values { await write(value) }
    }
  }

  func submit(_ value: Value) { continuation.yield(value) }

  func finish() async {
    continuation.finish()
    await task.value
  }

  deinit {
    // What is waiting is still written; then the task ends.
    continuation.finish()
  }
}

/// Shared by providers that rank searchable rows and the host that records their use.
@MainActor
final class UsageHistory {
  private(set) var store: UsageStore
  private let writer: LatestWriter<UsageStore>
  nonisolated private static let log = Logger(subsystem: "app.wicket", category: "usage")
  convenience init(environment: [String: String] = ProcessInfo.processInfo.environment, migrate: Bool = true)
  {
    let edition = Edition.current
    self.init(
      url: edition.sharedPrivateDirectory(environment: environment).appending(path: "usage.json"),
      legacy: edition.configDirectory(environment: environment).appending(path: "usage.json"),
      migrate: migrate)
  }
  init(url: URL, legacy: URL? = nil, migrate: Bool = true) {
    store = UsageStore.load(from: url, legacy: legacy, migrate: migrate)
    writer = LatestWriter { store in
      // The code alone: an error's description can name the file.
      do { try store.save(to: url) } catch {
        Self.log.error("save failed, code \((error as NSError).code, privacy: .public)")
      }
    }
  }
  func record(_ id: String, input: String) {
    store.record(id, query: input, now: Date())
    store.prune(now: Date())
    writer.submit(store)
  }
  func finish() async { await writer.finish() }
}

/// A newest-first JSON list in the private folder (`Edition.privateDirectory`), kept from the agent: the
/// clipboard and agent histories. Read once; written atomically off the main path by a latest-value
/// writer into a folder created 0700, so the file is unreachable for others whatever its mode.
enum PrivateList {
  /// A missing file is an empty list. One that exists but cannot be read or decoded is moved aside as
  /// `<name>.unreadable-<seconds>.json` before anything saves over it; nil then.
  static func read<Item: Decodable>(_ url: URL, now: Date = Date()) -> [Item]? {
    guard FileManager.default.fileExists(atPath: url.path) else { return [] }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    if let items = (try? Data(contentsOf: url)).flatMap({ try? decoder.decode([Item].self, from: $0) }) {
      return items
    }
    let aside =
      url.deletingPathExtension().lastPathComponent + ".unreadable-\(Int(now.timeIntervalSince1970)).json"
    try? FileManager.default.moveItem(at: url, to: url.deletingLastPathComponent().appending(path: aside))
    return nil
  }
  /// Whether a list `read` moved aside is among these file names, by default the folder's.
  static func hasUnreadable(_ url: URL, among names: some Sequence<String>) -> Bool {
    names.contains { isAside($0, of: url) }
  }
  static func hasUnreadable(_ url: URL) -> Bool {
    hasUnreadable(
      url,
      among: (try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path))
        ?? [])
  }
  /// Clear History: what `read` moved aside goes too.
  static func removeUnreadable(_ url: URL) {
    let folder = url.deletingLastPathComponent()
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    for name in names where isAside(name, of: url) {
      try? FileManager.default.removeItem(at: folder.appending(path: name))
    }
  }
  /// `<name>.unreadable-<seconds>.json`, as `read` names it, and no copy the user made of it.
  private static func isAside(_ name: String, of url: URL) -> Bool {
    let prefix = url.deletingPathExtension().lastPathComponent + ".unreadable-"
    return name.hasPrefix(prefix) && name.hasSuffix(".json")
      && name.dropFirst(prefix.count).dropLast(5).allSatisfy(\.isNumber)
  }
  /// A failed save logs only its error code.
  static func writer<Item: Encodable & Sendable>(_ url: URL, log: Logger) -> LatestWriter<[Item]> {
    LatestWriter { items in
      do {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(
          at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
          attributes: [.posixPermissions: 0o700])
        try encoder.encode(items).write(to: url, options: .atomic)
      } catch {
        log.error("save failed, code \((error as NSError).code, privacy: .public)")
      }
    }
  }
  /// The newest `count` items no older than `days`, or nil when nothing expired. Costs one date
  /// comparison then, since the oldest item is last.
  static func retained<Item>(
    _ items: [Item], count: Int, days: Int, date: (Item) -> Date, now: Date
  ) -> [Item]? {
    let oldest = now.addingTimeInterval(-Double(days) * 24 * 3600)
    guard items.count > count || (items.last.map { date($0) < oldest } ?? false) else { return nil }
    let kept = items.prefix(count).filter { date($0) >= oldest }
    return kept.count == items.count ? nil : Array(kept)
  }
}
