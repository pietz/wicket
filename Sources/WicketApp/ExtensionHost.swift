import Darwin
import Foundation
import Observation

struct ExtensionCommand: Sendable, Equatable {
  let id: String
  let folder: URL
  let manifest: ExtensionManifest
  let iconColor: UInt32

  /// FNV-1a keeps the palette choice stable across launches, unlike Swift's randomized Hasher.
  static func automaticColor(for id: String) -> UInt32 {
    let palette: [UInt32] = [0x2563EB, 0x7C3AED, 0xBE185D, 0xC2410C, 0x047857, 0x0E7490, 0x4F46E5, 0xB91C1C]
    let hash = id.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
    return palette[Int(hash) % palette.count]
  }

  /// Keep white symbols where they have at least 3:1 contrast against the base tile.
  let usesDarkSymbol: Bool

  private static func needsDarkSymbol(_ iconColor: UInt32) -> Bool {
    func linear(_ byte: UInt32) -> Double {
      let value = Double(byte & 255) / 255
      return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(iconColor >> 16) + 0.7152 * linear(iconColor >> 8) + 0.0722 * linear(iconColor)
      > 0.3
  }
  /// The manifest's items followed by items generated from its list settings.
  let items: [Row]
  private let itemIndex: SearchIndex
  /// At most this many of one extension's items enter the root list for an input, as with file search.
  static let rootItems = 20

  let entryProblem: String?

  init(id: String, folder: URL, manifest: ExtensionManifest, saved: JSONValue? = nil) {
    self.id = id
    self.folder = folder
    self.manifest = manifest
    iconColor = manifest.color ?? Self.automaticColor(for: id)
    usesDarkSymbol = Self.needsDarkSymbol(iconColor)
    var items = manifest.items ?? []
    var problems: [String] = []
    let values: [String: JSONValue]
    if case .object(let configured)? = saved {
      values = configured
    } else {
      values = [:]
      if saved != nil { problems.append("Extension settings must be an object") }
    }
    for setting in manifest.settings {
      guard let list = setting.list, let value = values[list.name] else { continue }
      let read = list.read(value)
      problems += read.problems
      if list.item != nil {
        let rows = read.entries.compactMap(list.row)
        if rows.count != read.entries.count {
          problems.append("\(list.name) has an entry that cannot make an item")
        }
        items += rows
      }
    }
    self.items = items
    entryProblem = problems.isEmpty ? nil : problems.joined(separator: "\n")
    itemIndex = SearchIndex(items)
  }

  // The index follows the items.
  static func == (a: Self, b: Self) -> Bool {
    a.id == b.id && a.folder == b.folder && a.manifest == b.manifest && a.items == b.items
      && a.entryProblem == b.entryProblem
  }

  func item(for target: HotkeyTarget) -> Row? {
    items.first { $0.id == target.item && $0.entryList == target.entryList }
  }
  /// What a failed run shows: where the extension is, what it was asked, and why it failed.
  func report(_ request: ProviderRequest, error: any Error) -> String {
    "Extension: \(folder.path)\nCommand: \(manifest.command ?? [])\nRequest: \(String(decoding: (try? JSONEncoder().encode(request)) ?? Data(), as: UTF8.self))\n\n\(error.localizedDescription)"
  }
  /// The items that are name matches at the root for this input. They take the extension's name
  /// where they have no subtitle, and their ids never meet the command row's.
  func rootItems(_ query: SearchQuery, including exact: ((Row) -> Bool)? = nil) -> [SearchIndex.Match] {
    itemIndex.best(query, limit: Self.rootItems, including: exact).map { match in
      .init(row: rootItem(match.row), quality: match.quality)
    }
  }
  func rootItem(_ row: Row) -> Row {
    shown(row, atRoot: true, subtitle: row.subtitle ?? manifest.name)
  }
  /// The manifest's settings: the saved value, else the default; one with neither is left out.
  func settings(_ saved: JSONValue?) -> [String: JSONValue] {
    manifest.settings.reduce(into: [:]) { values, setting in
      switch setting {
      case .field(let field):
        let scalar =
          field.savedSettingText(saved?[field.name]).flatMap { field.canonical($0) != nil ? $0 : nil }
          ?? field.default
        values[field.name] = scalar.map(JSONValue.string)
      case .entries(let list):
        let entries = list.read(saved?[list.name] ?? .null).entries
        values[list.name] = .array(entries.map { .object($0.mapValues(JSONValue.string)) })
      }
    }
  }
  fileprivate func staticView(for request: ProviderRequest) -> ProviderView? {
    guard request.event == .view, manifest.mode == .items else { return nil }
    if items.isEmpty, request.input.isEmpty {
      let add = manifest.settings.compactMap { setting -> Row? in
        guard let list = setting.list, list.addable else { return nil }
        return Row(
          id: "add:" + list.name, title: "Add \(list.entryName)…", icon: "plus",
          actions: [RowAction(.save(setting: list.name, values: [:]), title: "Add…")])
      }
      return ProviderView(items: add)
    }
    return ProviderView(
      items: itemIndex.matches(request.input).map { shown($0, atRoot: false, subtitle: $0.subtitle) })
  }
  private func shown(_ row: Row, atRoot: Bool, subtitle: String?) -> Row {
    // Keep stock IDs inside a command unless they use a prefix reserved for displayed items.
    var id = row.id
    if let list = row.entryList {
      id = "entry:" + list + "/" + id
    } else if atRoot || id.hasPrefix("item:") || id.hasPrefix("entry:") {
      id = "item:" + id
    }
    var shown = row
    shown.id = id
    shown.subtitle = subtitle
    shown.indexedItemID = row.id
    return shown
  }
}

/// Discovery and invocation ownership. An extension runs from its own folder when its source is on.
@MainActor @Observable
final class ExtensionHost {
  struct Problem: Equatable, Sendable {
    var manifest: String? = nil
    var settings: String? = nil
    var name: String? = nil
    var contract: Int? = nil
    var detail: String { [manifest, settings].compactMap { $0 }.joined(separator: "\n") }
  }

  enum Source: String, Encodable, Sendable {
    case local
    case installed = "installed from catalog"
  }
  /// Each folder with a manifest, valid or not.
  struct Location: Equatable, Sendable {
    var source = Source.local
    let folder: URL
    var version: ExtensionVersion? = nil
    /// The catalog's record of this folder, and whether its files differ from what it installed.
    var install: Catalog.Install? = nil
    var changed = false
  }

  private(set) var commands: [String: ExtensionCommand] = [:]
  private(set) var problems: [String: Problem] = [:]
  private(set) var locations: [String: Location] = [:]
  /// Every discovered extension ID, including ones with invalid manifests.
  var ids: [String] { Array(commands.keys) + problems.keys.filter { commands[$0] == nil } }
  /// Called with the IDs whose command or problem changed, appeared or went away.
  /// With no changed commands, only install metadata changed.
  var onCatalogChange: ((Set<String>) -> Void)?
  let folder: URL
  private let runner: ExtensionRunner
  private(set) var iconRevision = 0 {
    didSet { onIconChange?() }
  }
  var onIconChange: (() -> Void)?
  let runtime: RuntimeRecorder?
  /// What macOS grants Wicket, checked before a program that declares permissions runs; tests replace it.
  var permissions = Permissions.system
  /// Moves an item to the Trash, so it can be put back; tests replace it.
  var moveToTrash: (URL) throws -> Void = Catalog.moveToTrash
  /// The `extensions` of config.json: each folder's saved settings.
  private var settings: [String: JSONValue] = [:]
  private var discoveryProblems: [String: Problem] = [:]

  func applySettings(_ saved: [String: JSONValue]) -> Set<String> {
    guard saved != settings else { return [] }
    let previous = settings
    settings = saved
    var updated = commands
    for (id, command) in commands {
      let name = command.folder.lastPathComponent
      guard saved[name] != previous[name] else { continue }
      updated[id] = configured(command)
    }
    return install(updated)
  }
  private func configured(_ command: ExtensionCommand) -> ExtensionCommand {
    ExtensionCommand(
      id: command.id, folder: command.folder, manifest: command.manifest,
      saved: settings[command.folder.lastPathComponent])
  }

  private func install(_ commands: [String: ExtensionCommand]) -> Set<String> {
    var problems = discoveryProblems
    for (id, command) in commands {
      if let detail = command.entryProblem {
        let prior = problems[id]?.settings
        problems[id, default: Problem()].settings = [prior, detail].compactMap { $0 }.joined(separator: "\n")
      }
    }
    let changed = Set(commands.keys).union(self.commands.keys).filter { commands[$0] != self.commands[$0] }
      .union(Set(problems.keys).union(self.problems.keys).filter { problems[$0] != self.problems[$0] })
    if !changed.isEmpty {
      self.commands = commands
      self.problems = problems
    }
    return changed
  }
  private var watcher: FileWatcher?
  /// Nil when watching is off, empty before the first subscription.
  private(set) var watchRoots: Set<String>?
  private var scan: Task<Void, Never>?
  /// The catalog was read at least once. Until then an unknown name may still be on its way.
  private(set) var scanned = false

  /// A pattern result can link to its own details or retry its own request.
  func unopenableLinkTarget(_ address: Address, from origin: String?) -> ExtensionCommand? {
    guard address.link, let id = address.targetID, id != origin, let command = commands[id],
      !command.manifest.hasCommandPage
    else { return nil }
    return command
  }

  private var scanWaiters: [CheckedContinuation<Void, Never>] = []
  /// Returns once the catalog was read at least once.
  func firstScan() async {
    guard !scanned else { return }
    await withCheckedContinuation { scanWaiters.append($0) }
  }
  private var running: [UUID: Task<ProviderView?, any Error>] = [:]

  init(folder: URL, dataDirectory: URL? = nil, runtime: RuntimeRecorder? = nil) {
    self.folder = folder
    self.runtime = runtime
    // A fixture host can keep its data in the same scratch folder as its manifests.
    runner = ExtensionRunner(dataDirectory: dataDirectory ?? folder.appending(path: "extension-data"))
  }
  func iconScope(for command: ExtensionCommand) -> ExtensionIcons.Scope {
    .init(
      folder: command.folder, data: runner.dataDirectory(for: command.id), manifest: command.manifest.icon)
  }

  func refreshIcon(afterOpening url: URL, from result: Result) {
    guard let action = result.row.iconRefreshAction, let list = result.row.entryList,
      result.row.actions.first?.kind == .open(url),
      let command = commands[result.provider], command.manifest.command != nil
    else { return }
    let request = ProviderRequest(
      input: "",
      fields: ["url": url.absoluteString, "list": list, "id": result.row.indexedItemID ?? result.row.id],
      action: action)
    if case .program(let work) = dispatch(command, request: request, trigger: .item) {
      Task { _ = try? await work() }
    }
  }

  func start() {
    watchRoots = watchRoots ?? []
    rescan()
  }
  func reload() async {
    rescan()
    // A watcher or a second install can replace this scan while an install waits for discovery.
    while let scan, !Task.isCancelled {
      await scan.value
      if !scan.isCancelled { return }
    }
  }
  func rescan() {
    let root = folder.appending(path: "extensions")
    let watching = watchRoots != nil
    scan?.cancel()
    scan = Task { [weak self] in
      while !Task.isCancelled {
        let (paths, (commands, problems, locations)) = await Task.detached {
          let paths = watching ? Self.watchPaths(in: root) : nil
          return (paths, Self.discover(root))
        }.value
        guard let self, !Task.isCancelled else { return }
        if let paths, paths != watchRoots {
          watcher = FileWatcher(paths: paths.sorted(), latency: 0.2) { [weak self] _ in self?.rescan() }
          watchRoots = paths
          // Read again after subscribing, in case a change arrived before the stream started.
          continue
        }
        defer {
          scanned = true
          for waiter in scanWaiters { waiter.resume() }
          scanWaiters = []
        }
        // FSEvents report cache and log writes too. Only a changed catalog can restart launcher work.
        let installsChanged = self.locations != locations
        if installsChanged { self.locations = locations }
        discoveryProblems = problems
        let changed = install(commands.mapValues(configured))
        if installsChanged || !changed.isEmpty { onCatalogChange?(changed) }
        iconRevision += 1
        return
      }
    }
  }

  nonisolated private static func watchPaths(in root: URL) -> Set<String> {
    let files = FileManager.default
    let root = root.resolvingSymlinksInPath()
    let keys: Set<URLResourceKey> = [.isSymbolicLinkKey]
    let children = (try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys))) ?? []
    var paths: Set<String> = []
    for child in children where (try? child.resourceValues(forKeys: keys).isSymbolicLink) == true {
      paths.formUnion(watchPaths(for: child))
    }
    let resolved = paths.lazy.map { URL(filePath: $0).resolvingSymlinksInPath().path }
    return Set(resolved.filter { $0 != "/" && !$0.hasPrefix(root.path + "/") }).union([root.path])
  }

  nonisolated private static func watchPaths(for link: URL) -> Set<String> {
    let files = FileManager.default
    let root = URL(filePath: "/", directoryHint: .isDirectory)
    var directory = root
    var remaining = link.path.split(separator: "/")[...]
    var linksLeft = MAXSYMLINKS
    var paths: Set<String> = []
    // Walk components so a change to any link in the chain can trigger discovery.
    while let component = remaining.popFirst() {
      if component == "." { continue }
      if component == ".." {
        directory = directory.deletingLastPathComponent()
        continue
      }
      let entry = directory.appending(path: String(component), directoryHint: .isDirectory)
      var info = stat()
      guard lstat(entry.path, &info) == 0 else {
        // The last directory reached will see the missing subtree return. Skip the volume mount directory.
        if directory.path != "/Volumes" { paths.insert(directory.path) }
        return paths
      }
      switch info.st_mode & S_IFMT {
      case S_IFDIR:
        directory = entry
      case S_IFLNK:
        paths.insert(directory.path)
        guard linksLeft > 0, let destination = try? files.destinationOfSymbolicLink(atPath: entry.path)
        else { return paths }
        linksLeft -= 1
        if destination.hasPrefix("/") { directory = root }
        remaining = (destination.split(separator: "/") + remaining)[...]
      default:
        return paths
      }
    }
    paths.insert(directory.path)
    return paths
  }
  nonisolated static func discover(_ root: URL) -> (
    [String: ExtensionCommand], [String: Problem], [String: Location]
  ) {
    var commands: [String: ExtensionCommand] = [:]
    var problems: [String: Problem] = [:]
    var locations: [String: Location] = [:]
    // Listing does not follow a linked root itself.
    let entries =
      (try? FileManager.default.contentsOfDirectory(
        at: root.resolvingSymlinksInPath(), includingPropertiesForKeys: nil)) ?? []
    let installs = Catalog.installs(in: root.deletingLastPathComponent())
    func readManifest<T: Decodable>(
      _ folder: URL, as type: T.Type, warnings: ExtensionWarnings? = nil
    ) throws -> T {
      let decoder = JSONDecoder()
      decoder.userInfo[ExtensionWarnings.key] = warnings
      return try decoder.decode(type, from: Data(contentsOf: folder.appending(path: "wicket.json")))
    }
    for folder in entries {
      var info = stat()
      guard lstat(folder.appending(path: "wicket.json").path, &info) == 0 else { continue }
      let name = folder.lastPathComponent
      let id = "extension:" + name
      locations[id] = .init(folder: folder)
      if let install = installs[name] {
        locations[id]?.source = .installed
        locations[id]?.install = install
        locations[id]?.changed = Catalog.changed(folder, from: install)
      }
      // Addresses name these host targets, so a folder of that name could never be reached.
      if Address.reserved.contains(name.lowercased()) {
        problems[id] = Problem(manifest: "\(folder.path)\n\(name) is a reserved name. Rename the folder.")
        continue
      }
      do {
        let warnings = ExtensionWarnings()
        var manifest = try readManifest(folder, as: ExtensionManifest.self, warnings: warnings)
        manifest.warnings += warnings.messages
        locations[id]?.version = manifest.version
        commands[id] = ExtensionCommand(id: id, folder: folder, manifest: manifest)
      } catch {
        let reason = error is ExtensionManifest.ContractError ? "\(error)" : "Invalid wicket.json: \(error)"
        let header = try? readManifest(folder, as: ExtensionManifest.Header.self)
        locations[id]?.version = header?.version
        problems[id] = Problem(
          manifest: "\(folder.path)\n\(reason)", name: header?.name, contract: header?.contract)
      }
    }
    return (commands, problems, locations)
  }

  /// Answers with the program's view, or nil when an action printed nothing.
  typealias Work = @MainActor () async throws -> ProviderView?
  enum Dispatch {
    case view(ProviderView)
    case gate(ProviderView)
    case program(Work)
  }
  func dispatch(
    _ command: ExtensionCommand, request: ProviderRequest, trigger: RuntimeRecord.Trigger = .command,
    browseItems: Bool = true,
    permissionStatus: ((Permission) -> Permission.Status)? = nil
  ) -> Dispatch {
    var request = request
    if request.event != .match, let field = command.manifest.inputField {
      request.input = request.fields[field.name] ?? request.input
      if !request.input.isEmpty || request.fields[field.name] != nil {
        request.fields[field.name] = request.input
      }
    }
    if browseItems, let view = command.staticView(for: request) { return .view(view) }
    if request.event != .match, command.manifest.inputField != nil { request.omitInput() }
    let status = permissionStatus ?? permissions.status
    let rows = command.manifest.permissions.filter { status($0) != .granted }
      .map { $0.settingsRow(neededBy: command.manifest.name) }
    if !rows.isEmpty { return .gate(ProviderView(items: rows)) }
    return .program { try await self.run(command, request: request, trigger: trigger) }
  }

  /// Runs the request selected by dispatch. Cancelling, or `shutdown`, stops the process.
  private func run(
    _ command: ExtensionCommand, request: ProviderRequest, trigger: RuntimeRecord.Trigger
  ) async throws -> ProviderView? {
    var request = request
    request.settings = command.settings(settings[command.folder.lastPathComponent])
    let id = UUID()
    let task = Task { [runner, request] in try await runner.run(command, request: request) }
    running[id] = task
    defer {
      running[id] = nil
      if request.event == .action { iconRevision += 1 }
    }
    return try await withTaskCancellationHandler {
      do {
        let view = try await task.value
        try Task.checkCancellation()
        if let code = view?.diagnostic {
          runtime?.observeDiagnostic(command.id, code: code)
        }
        runtime?.extensionWarnings(command.id, view?.warnings ?? [])
        return view
      } catch {
        let trigger = request.event == .match ? .rootPattern : trigger
        if !Task.isCancelled, !(error is CancellationError) {
          runtime?.extensionFailed(command.id, trigger: trigger, action: request.action, error: error)
        }
        throw error
      }
    } onCancel: {
      task.cancel()
    }
  }
  func shutdown() async {
    watcher = nil
    watchRoots = nil
    scan?.cancel()
    scan = nil
    let tasks = Array(running.values)
    for task in tasks { task.cancel() }
    for task in tasks { _ = await task.result }
  }

  func trash(_ id: String) throws {
    guard let location = locations[id] else { throw ExtensionFailure("No extension folder for \(id)") }
    defer { rescan() }
    // A record left behind would let removing a later folder of that name delete the user's own, so the
    // record is read before the folder moves: an unreadable one keeps the folder where it is.
    try Catalog.mutate(in: folder) {
      try $0.trash(location.folder, in: folder, using: moveToTrash)
    }
  }

  static func installFiles(in folder: URL) throws {
    let files = FileManager.default
    let extensions = folder.appending(path: "extensions")
    try files.createDirectory(at: extensions, withIntermediateDirectories: true)
    // Refresh Wicket's authoring references together so agents use examples for the current contract.
    try Data(contentsOf: Bundle.wicket.url(forResource: "extension-contract", withExtension: "md")!)
      .write(to: folder.appending(path: "extension-contract.md"), options: .atomic)
    try Data(contentsOf: Bundle.wicket.url(forResource: "page-components", withExtension: "md")!)
      .write(to: folder.appending(path: "page-components.md"), options: .atomic)
    // Beside the contract, not in examples/, which a symlinked layout leaves alone.
    try Data(contentsOf: Bundle.wicket.url(forResource: "LICENSE-MIT", withExtension: "txt")!)
      .write(to: folder.appending(path: "LICENSE-MIT.txt"), options: .atomic)
    let working = folder.resolvingSymlinksInPath()
    let examples = working.appending(path: "examples")
    guard (try? files.destinationOfSymbolicLink(atPath: examples.path)) == nil,
      examples.resolvingSymlinksInPath().pathComponents.starts(with: working.pathComponents)
    else { return }
    let installedPaths = try files.contentsOfDirectory(
      at: extensions.resolvingSymlinksInPath(), includingPropertiesForKeys: nil
    ).map { $0.resolvingSymlinksInPath().pathComponents }
    // An example can be a manifest on its own or include a program and assets.
    for name in ["agenda", "canvas-controls", "live-progress", "saved-items"] {
      let target = examples.appending(path: name)
      let targetPath = target.resolvingSymlinksInPath().pathComponents
      guard !installedPaths.contains(where: { $0.starts(with: targetPath) }) else { continue }
      do { try files.removeItem(at: target) } catch let error as CocoaError
        where error.code == .fileNoSuchFile
      {
        // First launch has no previous example.
      }
      try files.createDirectory(at: target, withIntermediateDirectories: true)
      let resources =
        [(name + ".json", "wicket.json"), (name + ".py", "main.py")]
        + (name == "agenda" ? [("agenda.svg", "agenda.svg")] : [])
      for (source, destination) in resources {
        guard let url = Bundle.wicket.url(forResource: source, withExtension: nil) else { continue }
        try files.copyItem(at: url, to: target.appending(path: destination))
      }
    }
  }
}
