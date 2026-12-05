import Foundation

/// Resume the old list migrations before marking catalog adoption complete.
enum ListMigration {
  private struct Pending: Decodable {
    let destination: String
    let staging: UUID
  }

  private struct State: Decodable {
    let migratedPersonalItems: [String]?
    let pendingPersonalItems: [String: Pending]?
  }

  static func run(_ fallbacks: [String: ExtensionManifest], root: URL) throws {
    let file = ConfigurationFile(url: root.deletingLastPathComponent().appending(path: "config.json"))
    let state = try JSONDecoder().decode(State.self, from: Data(contentsOf: file.url))
    let pending = state.pendingPersonalItems ?? [:]
    let (commands, _, _) = ExtensionHost.discover(root)
    let manifests = commands.mapValues(\.manifest).merging(fallbacks) { local, _ in local }
    let names = Set(manifests.keys.map { String($0.dropFirst("extension:".count)) })
      .union(pending.keys).subtracting(state.migratedPersonalItems ?? [])

    var failure: (any Error)?
    if let list = manifests["extension:window"]?.settings.first(where: { $0.name == "moves" })?.list,
      list.item?["actions"].array.first?["action"].string == "apply-placement",
      hasLegacyWindowMoves(try Configuration.load(at: file.url).extensions["window"], list: list)
    {
      do { try migrateWindowMoves(list, file: file) } catch { failure = error }
    }
    for name in names.sorted() {
      let source = root.appending(path: name).appending(path: "user.json")
      guard pending[name] != nil || FileManager.default.fileExists(atPath: source.path) else { continue }
      do {
        let prepared =
          try pending[name]
          ?? prepare(
            source, name: name, lists: manifests["extension:" + name]?.settings.compactMap(\.list) ?? [],
            root: root, occupied: Set(manifests.keys), file: file)
        if let prepared { try finish(prepared, name: name, root: root, file: file) }
      } catch { failure = error }
    }
    if let failure { throw failure }
  }

  private static func hasLegacyWindowMoves(_ settings: JSONValue?, list: SettingList) -> Bool {
    settings?["moves"].array.contains { entry in
      guard case .object(let values) = entry, values["definition"]?.string != nil else { return false }
      return !list.accepts(values.compactMapValues(\.string))
    } == true
  }

  private struct LegacyWindowMove: Decodable {
    struct Placement: Decodable {
      let display: String
      let fallback: String?
      let rect: [Double]
      let gap: Double?
    }
    let kind: String
    let placement: Placement

    var rect: CGRect? {
      func validDisplay(_ name: String) -> Bool {
        ["current", "main", "next"].contains(name) || UUID(uuidString: name) != nil
      }
      let rect = placement.rect
      guard kind == "move", validDisplay(placement.display), placement.fallback.map(validDisplay) != false,
        placement.gap.map({ (0...200).contains($0) }) != false,
        rect.count == 4, rect.allSatisfy({ (0...1).contains($0) }), rect[2] > 0, rect[3] > 0,
        rect[0] + rect[2] <= 1, rect[1] + rect[3] <= 1
      else { return nil }
      return CGRect(x: rect[0], y: rect[1], width: rect[2], height: rect[3])
    }
  }

  private static func migrateWindowMoves(_ list: SettingList, file: ConfigurationFile) throws {
    try file.edit { config in
      var changed = false
      guard var extensions = config["extensions"] as? [String: Any],
        var window = extensions["window"] as? [String: Any], let moves = window["moves"] as? [Any]
      else { return }
      window["moves"] = moves.map { original -> Any in
        guard var entry = original as? [String: String], let id = entry["id"], !id.allSatisfy(\.isWhitespace),
          !list.accepts(entry), let definition = entry["definition"],
          let legacy = try? JSONDecoder().decode(LegacyWindowMove.self, from: Data(definition.utf8)),
          let rect = legacy.rect
        else { return original }
        entry["anchor"] = WindowAnchor.nearest(to: rect).rawValue
        entry["width"] = Field.wire(max(10, (Double(rect.width) * 10_000).rounded() / 100))
        entry["height"] = Field.wire(max(10, (Double(rect.height) * 10_000).rounded() / 100))
        entry["definition"] = nil
        guard list.accepts(entry) else { return original }
        changed = true
        return entry
      }
      guard changed else { return }
      extensions["window"] = window
      config["extensions"] = extensions
    }
  }

  private static func prepare(
    _ source: URL, name: String, lists: [SettingList], root: URL,
    occupied: Set<String>, file: ConfigurationFile
  ) throws -> Pending? {
    let staging = UUID()
    let staged = stagedFolder(staging, root: root)
    var keepStage = false
    defer {
      if !keepStage, FileManager.default.fileExists(atPath: staged.path) {
        try? FileManager.default.removeItem(at: staged)
      }
    }
    var prepared: Pending?
    try file.edit { config in
      prepared = nil
      var migrated = config["migratedPersonalItems"] as? [String] ?? []
      var pending = config["pendingPersonalItems"] as? [String: [String: Any]] ?? [:]
      guard !migrated.contains(name), pending[name] == nil else { return }
      let data = try Data(contentsOf: source)
      guard let document = try JSONSerialization.jsonObject(with: data) as? [String: Any],
        let items = document["items"] as? [[String: Any]]
      else { throw ExtensionFailure("Expected an items array.") }

      let owner = "extension:" + name
      var settings = config["extensions"] as? [String: Any] ?? [:]
      var saved = settings[name] as? [String: Any] ?? [:]
      var changedSettings = false
      var raw: [[String: Any]] = []
      var ids: Set<String> = []
      for item in items {
        guard let id = item["id"] as? String, !id.isEmpty, ids.insert(id).inserted else {
          throw ExtensionFailure(Row.invalidIDs)
        }
        let legacy = try staticItem(item, owner: name)
        if name == "links-search", let (list, values) = quicklink(item, lists: lists, legacy: legacy.row) {
          guard settings[name] == nil || settings[name] is [String: Any],
            saved[list.name] == nil || saved[list.name] is [Any]
          else { throw ExtensionFailure("Repair extensions.\(name).\(list.name) in config.json first.") }
          var entries = saved[list.name] as? [Any] ?? []
          add(values, id: id, to: &entries)
          saved[list.name] = entries
          changedSettings = true
        } else {
          raw.append(legacy.object)
        }
      }
      if !raw.isEmpty {
        let reserved = occupied.union(
          pending.values.compactMap { ($0["destination"] as? String).map { "extension:" + $0 } })
        let destination = availableDestination(in: root, reserving: reserved)
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        let manifest = try JSONSerialization.data(
          withJSONObject: ["name": "My Items", "items": raw], options: [.sortedKeys, .prettyPrinted])
        try manifest.write(to: staged.appending(path: "wicket.json"), options: .atomic)
        let destinationID = "extension:" + destination
        if var providers = config["providers"] as? [[String: Any]],
          providers.first(where: { $0["id"] as? String == owner })?["enabled"] as? Bool == false,
          !providers.contains(where: { $0["id"] as? String == destinationID })
        {
          providers.append(["id": destinationID, "enabled": false])
          config["providers"] = providers
        }
        pending[name] = ["destination": destination, "staging": staging.uuidString, "count": items.count]
        config["pendingPersonalItems"] = pending
        prepared = Pending(destination: destination, staging: staging)
      } else {
        migrated.append(name)
        config["migratedPersonalItems"] = migrated
      }
      if changedSettings {
        settings[name] = saved
        config["extensions"] = settings
      }
    }
    keepStage = prepared != nil
    return prepared
  }

  private static func add(_ values: [String: String], id: String, to entries: inout [Any]) {
    let existing = Dictionary(
      entries.compactMap { entry -> (String, [String: Any])? in
        guard let entry = entry as? [String: Any], let id = entry["id"] as? String else { return nil }
        return (id, entry)
      }, uniquingKeysWith: { first, _ in first })
    var candidate = id
    var suffix = 2
    var entry = values
    while let prior = existing[candidate] {
      entry["id"] = candidate
      if prior as? [String: String] == entry { return }
      candidate = "\(id)-\(suffix)"
      suffix += 1
    }
    entry["id"] = candidate
    entries.append(entry)
  }

  private static func finish(_ pending: Pending, name: String, root: URL, file: ConfigurationFile) throws {
    guard pending.destination.wholeMatch(of: /my-items(-[0-9]+)?/) != nil else {
      throw ExtensionFailure("Invalid destination for pending item migration.")
    }
    let staged = stagedFolder(pending.staging, root: root)
    let destination = root.appending(path: pending.destination)
    let files = FileManager.default
    try file.edit { config in
      var records = config["pendingPersonalItems"] as? [String: [String: Any]] ?? [:]
      guard records[name]?["staging"] as? String == pending.staging.uuidString,
        records[name]?["destination"] as? String == pending.destination
      else { return }
      // The first config write already committed the enable switch and any list entries. Publishing now is safe
      // even if marking completion fails. The missing stage identifies a published, possibly edited copy.
      if files.fileExists(atPath: staged.path) {
        try files.moveItem(at: staged, to: destination)
      } else if !files.fileExists(atPath: destination.path) {
        throw ExtensionFailure("The staged items and their destination are both missing.")
      }
      records[name] = nil
      config["pendingPersonalItems"] = records.isEmpty ? nil : records
      var migrated = config["migratedPersonalItems"] as? [String] ?? []
      migrated.append(name)
      config["migratedPersonalItems"] = migrated
    }
  }

  private static func stagedFolder(_ id: UUID, root: URL) -> URL {
    // Discovery only reads immediate children. Keep the stage on the destination's volume for rename.
    root.appending(path: ".wicket-migration").appending(path: id.uuidString)
  }

  private static func availableDestination(in root: URL, reserving ids: Set<String>) -> String {
    var index = 1
    while true {
      let name = index == 1 ? "my-items" : "my-items-\(index)"
      index += 1
      if !ids.contains("extension:" + name),
        (try? FileManager.default.attributesOfItem(atPath: root.appending(path: name).path)) == nil
      {
        return name
      }
    }
  }

  private static func quicklink(
    _ item: [String: Any], lists: [SettingList], legacy: Row
  ) -> (SettingList, [String: String])? {
    guard Set(item.keys).isSubset(of: ["id", "title", "url", "keyword"]),
      let url = item["url"] as? String, let title = item["title"] as? String,
      let list = lists.first(where: { $0.name == (url.contains("{query}") ? "searches" : "links") })
    else { return nil }
    var values = ["url": url, "title": title]
    values["keyword"] = item["keyword"] as? String
    values["id"] = legacy.id
    guard !legacy.id.allSatisfy(\.isWhitespace), list.accepts(values), let row = list.row(values),
      row.title == legacy.title, (row.keywords ?? []) == (legacy.keywords ?? [])
    else { return nil }
    let actions = row.actions.map { action -> RowAction.Kind in
      guard case .run(var address) = action.kind, address.extensionName == nil else { return action.kind }
      address.extensionName = "links-search"
      return .run(address)
    }
    return actions == legacy.actions.map(\.kind) ? (list, values) : nil
  }

  private static func staticItem(_ item: [String: Any], owner: String) throws
    -> (object: [String: Any], row: Row)
  {
    var row = item
    if owner == "links-search", let url = row["url"] as? String, row["actions"] == nil {
      row["url"] = nil
      let keyword = row.removeValue(forKey: "keyword") as? String
      if let keyword, !keyword.isEmpty { row["keywords"] = [keyword] }
      row["actions"] =
        url.contains("{query}")
        ? [
          [
            "type": "run", "action": "open-link", "background": true, "require": ["query"],
            "fields": ["template": url],
          ]
        ]
        : [["type": "open", "url": url]]
    }
    if let actions = row["actions"] as? [[String: Any]] {
      row["actions"] = actions.map { action in
        guard action["type"] as? String == "run", action["extension"] == nil else { return action }
        var action = action
        action["extension"] = owner
        return action
      }
    }
    let decoded = try JSONDecoder().decode(Row.self, from: JSONSerialization.data(withJSONObject: row))
    return (row, decoded)
  }
}
