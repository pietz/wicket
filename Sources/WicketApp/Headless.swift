import Foundation

/// A thin entry point over the same configuration, discovery, root search and runner as the panel.
@MainActor
public enum Headless {
  public static var requested: Bool {
    CommandLine.arguments.dropFirst().first.map { $0.hasPrefix("--") } ?? false
  }
  static func extensionReply(_ command: ExtensionCommand, request: ProviderRequest, host: ExtensionHost)
    async throws -> (Int32, any Encodable)
  {
    for warning in command.manifest.warnings {
      FileHandle.standardError.write(Data((warning + "\n").utf8))
    }
    if let action = request.action {
      let fields = request.fields.merging(
        command.manifest.inputField.map { [$0.name: request.input] } ?? [:],
        uniquingKeysWith: { first, _ in first })
      let candidates = command.items.flatMap(\.actions).compactMap { row -> Address? in
        guard case .run(let address) = row.kind, address.action == action,
          address.targetID == nil || address.targetID == command.id,
          address.fields?.allSatisfy({ fields[$0.key] == $0.value }) != false
        else { return nil }
        return address
      }
      if let first = candidates.first {
        let missing = first.missingFields(in: fields).filter { name in
          candidates.allSatisfy { $0.require.contains(name) }
        }
        if !missing.isEmpty {
          return (
            1,
            [
              "error": JSONValue.string("Missing required fields"),
              "fields": .array(missing.map(JSONValue.string)),
            ]
          )
        }
      }
    }
    switch host.dispatch(command, request: request) {
    case .view(let view): return (0, view)
    case .gate(let view):
      let missing = view.items.compactMap(\.permission)
      let names = missing.map(\.title).joined(separator: " and ")
      let error = "\(command.manifest.name) needs \(names) for Wicket: open it in the panel to allow it"
      let reply: [String: JSONValue] = [
        "error": .string(error), "permissions": .array(missing.map { .string($0.rawValue) }),
      ]
      return (1, reply)
    case .program(let work):
      let view = try await work()
      for warning in view.warnings {
        FileHandle.standardError.write(Data((warning + "\n").utf8))
      }
      return (0, view)
    }
  }
  public static func run() async -> Int32 {
    // Resolved here so a headless run of a bundle proves its resources are found; the panel needs them at launch.
    _ = Bundle.wicket
    var options: [String: String] = [:]
    func value(_ key: String) -> String? { options[key] }
    let folder = Edition.current.configDirectory()
    let args = Array(CommandLine.arguments.dropFirst())
    if args == ["--settings"] {
      do {
        try printJSON(await effectiveSettings(in: folder))
        return 0
      } catch {
        try? printJSON(["error": "Config: " + decodingMessage(error)])
        return 1
      }
    }
    if args == ["--catalog"]
      || (args.count == 2 && ["--install", "--restore-original", "--remove"].contains(args[0]))
    {
      do {
        try printJSON(try await catalog(args, in: folder))
        return 0
      } catch {
        try? printJSON(["error": error.localizedDescription])
        return 1
      }
    }
    if args.first == "--diagnose" {
      do {
        var section: Diagnostics.Section?
        if args.count > 1 {
          let valid = Diagnostics.Section.allCases.map(\.rawValue).joined(separator: ", ")
          guard args.count == 2 else {
            try printJSON(["error": "Usage: Wicket --diagnose [SECTION]. Valid sections: \(valid)"])
            return 1
          }
          guard let selected = Diagnostics.Section(rawValue: args[1]) else {
            try printJSON(["error": "Unknown diagnostics section “\(args[1])”. Valid sections: \(valid)"])
            return 1
          }
          section = selected
        }
        FileHandle.standardOutput.write(
          try await Diagnostics.report(folder: folder, section: section) + Data([10]))
        return 0
      } catch {
        FileHandle.standardError.write(Data("Could not encode Wicket diagnostics.\n".utf8))
        return 1
      }
    }
    let history = UsageHistory(url: folder.appending(path: "usage.json"))
    let apps = AppsProvider()
    let model = LauncherModel(
      apps: { _ in apps.index }, files: FilesProvider(), history: history, folder: folder,
      extensionDataDirectory: Edition.current.extensionDataDirectory())
    let host = model.extensions
    host.onCatalogChange = nil
    do {
      var i = 0
      while i < args.count {
        let key = args[i]
        if key == "--help" {
          options[key] = ""
          i += 1
          continue
        }
        guard ["--query", "--extension", "--input", "--fields", "--action"].contains(key), i + 1 < args.count
        else {
          throw ExtensionFailure("Unknown or incomplete option: " + key)
        }
        options[key] = args[i + 1]
        i += 2
      }
      if value("--help") != nil {
        try printJSON([
          "usage":
            "Wicket --diagnose [SECTION] | --settings | --catalog | --install ID | --restore-original ID | --remove ID | --query TEXT | --extension ID [--input TEXT] [--fields JSON_OBJECT] [--action NAME]; WICKET_CONFIG_DIR selects the folder."
        ])
        await model.finish()
        return 0
      }
      guard (value("--query") != nil) != (value("--extension") != nil) else {
        throw ExtensionFailure("Choose exactly one of --query or --extension")
      }
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      // The same store as the panel, read once, with no watchers or UI.
      model.store.start(watching: false)
      if let problem = model.store.problem { throw ExtensionFailure(problem) }
      await host.reload()
      if let id = value("--extension") {
        // Naming an extension runs it, even when it is switched off for the launcher.
        let id = id.hasPrefix("extension:") ? id : "extension:" + id
        guard let command = host.commands[id] else {
          throw ExtensionFailure(host.problems[id]?.detail ?? "No extension found: \(id)")
        }
        let fields: [String: String] =
          try value("--fields").map {
            do {
              return try JSONDecoder().decode([String: String].self, from: Data($0.utf8))
            } catch {
              throw ExtensionFailure("--fields: " + decodingMessage(error))
            }
          } ?? [:]
        let action = value("--action")
        if let action, action.allSatisfy(\.isWhitespace) {
          throw ExtensionFailure("--action needs a nonempty name")
        }
        let (status, reply) = try await extensionReply(
          command,
          request: ProviderRequest(
            input: value("--input") ?? "", fields: fields, action: action),
          host: host)
        try printJSON(reply)
        await model.finish()
        return status
      } else if let input = value("--query") {
        await apps.start(watch: false)
        // The panel's root search, without the panel.
        var results: [Result] = []
        model.root.search(input, speaking: false) { results = $0.results }
        await model.root.settled()
        struct Output: Encodable {
          struct Entry: Encodable {
            let provider: String
            let row: Row
          }
          struct Ask: Encodable {
            let shown: Bool
            let reason: String
          }
          let input: String
          let items: [Entry]
          let askAgent: Ask
        }
        try printJSON(
          Output(
            input: input, items: results.map { .init(provider: $0.provider, row: $0.row) },
            askAgent: .init(
              shown: results.first?.provider == "agent", reason: model.root.strongReason ?? "no strong match")
          ))
      }
      await model.finish()
      return 0
    } catch {
      try? printJSON(["error": error.localizedDescription])
      await model.finish()
      return 1
    }
  }

  /// The catalog's entries with their install state, or the one entry an operation changed.
  private static func catalog(_ args: [String], in folder: URL) async throws -> any Encodable {
    struct Listing: Encodable {
      let id: String
      let name: String
      let description: String?
      let icon: String?
      let version: String?
      let contract: Int
      let permissions: [Permission]
      let installed: String?
      let changed: Bool
      let updateAvailable: Bool
    }
    let catalog = try Catalog(folder: folder)
    let id = args.count == 2 ? String(args[1].trimmingPrefix("extension:")) : nil
    switch args[0] {
    case "--install": try await catalog.install(id!)
    case "--restore-original": try await catalog.restoreOriginal(id!)
    case "--remove": try Catalog.remove(id!, in: folder)
    default: break
    }
    let installs = Catalog.installs(in: folder)
    let listings = catalog.entries.filter { id == nil || $0.id == id }.map { entry in
      let install = installs[entry.id]
      return Listing(
        id: entry.id, name: entry.manifest.name, description: entry.manifest.description,
        icon: entry.manifest.icon, version: entry.manifest.version?.rawValue,
        contract: entry.manifest.contract,
        permissions: entry.manifest.permissions, installed: install?.version,
        changed: install.map { Catalog.changed(folder.appending(path: "extensions/" + entry.id), from: $0) }
          ?? false,
        updateAvailable: install.map(entry.hasUpdate) ?? false)
    }
    // A removed extension may have left the catalog.
    return id == nil ? listings : listings.first.map { $0 as any Encodable } ?? ["id": id]
  }

  private static func printJSON<T: Encodable>(_ value: T) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    FileHandle.standardOutput.write(try encoder.encode(value) + Data([10]))
  }

  private static func effectiveSettings(in folder: URL) async throws -> Configuration {
    let file = ConfigurationFile(url: folder.appending(path: "config.json"))
    var config = Configuration()
    do {
      config = try Configuration.load(at: file.url)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      guard try file.isMissing() else { throw error }
      config.agent.agent = ConfigurationStore.initialAgent()
    }
    let models = AgentDiscovery.load(config.agent.agent, in: folder)?.models ?? []
    config.agent.model = AgentOptions.resolved(config.agent, key: "model", models: models)
    config.agent.effort = AgentOptions.resolved(config.agent, key: "effort", models: models)
    config.agent.mode = config.agent.permissionMode
    config.agent.speed = AgentOptions.resolved(config.agent, key: "speed", models: models)
    let host = ExtensionHost(folder: folder)
    await host.reload()
    config.providers = config.sources(extensions: host.ids)
    let saved = config.extensions
    config.extensions = [:]
    for command in host.commands.values {
      let name = command.folder.lastPathComponent
      let effective = command.settings(saved[name])
      if !effective.isEmpty { config.extensions[name] = .object(effective) }
    }
    return config
  }
}
