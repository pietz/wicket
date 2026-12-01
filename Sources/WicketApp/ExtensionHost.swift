import Darwin
import Foundation
import Observation

struct ExtensionCommand: Sendable, Equatable {
  let id: String
  let folder: URL
  let manifest: ExtensionManifest
  /// The manifest's items followed by items generated from its list settings.
  let items: [Row]
  private let itemIndex: SearchIndex
  /// At most this many of one extension's items enter the root list for an input, as with file search.
  static let rootItems = 20

  let entryProblem: String?

  init(
    id: String, folder: URL, manifest: ExtensionManifest, saved: JSONValue? = nil, quicklinksData: URL? = nil
  ) {
    self.id = id
    self.folder = folder
    self.manifest = manifest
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
    if let quicklinksData {
      for index in items.indices where items[index].icon == nil {
        items[index].icon = Self.quicklinkSite(for: items[index])?.favicon(in: quicklinksData).path
      }
    }
    self.items = items
    entryProblem = problems.isEmpty ? nil : problems.joined(separator: "\n")
    itemIndex = SearchIndex(items)
  }

  private static func quicklinkSite(for row: Row) -> QuicklinkSite? {
    switch (row.entryList, row.actions.first?.kind) {
    case ("links", .open(let url)):
      return QuicklinkSite(url)
    case ("searches", .run(let address)):
      return address.fields?["template"].flatMap { URL(string: $0) }.flatMap(QuicklinkSite.init)
    default:
      return nil
    }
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
      let row = shown(match.row, atRoot: true, subtitle: match.row.subtitle ?? manifest.name)
      return .init(row: row, quality: match.quality)
    }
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
  /// An opted-in program handles named actions and fields beyond the text used to filter the list.
  fileprivate func staticView(for request: ProviderRequest) -> ProviderView? {
    if manifest.command != nil {
      guard manifest.itemList != nil, request.rootMatch != true, request.action == nil,
        request.fields.keys.allSatisfy({ $0 == manifest.inputField?.name })
      else { return nil }
    }
    if items.isEmpty, let empty = manifest.itemList?.empty {
      return ProviderView(items: [empty])
    }
    return ProviderView(
      items: itemIndex.matches(request.input).map { shown($0, atRoot: false, subtitle: $0.subtitle) })
  }
  func listItems(_ input: String) -> [Row] {
    itemIndex.matches(input).filter { $0.entryList != nil }
      .map { shown($0, atRoot: false, subtitle: $0.subtitle) }
  }
  private func shown(_ row: Row, atRoot: Bool, subtitle: String?) -> Row {
    // Keep stock IDs inside a command unless they use a prefix reserved for displayed items.
    var id = row.id
    if let list = row.entryList {
      id = "entry:" + list + "/" + id
    } else if atRoot || id.hasPrefix("item:") || id.hasPrefix("entry:") {
      id = "item:" + id
    }
    var shown = Row(
      id: id, title: row.title, subtitle: subtitle, icon: row.icon, actions: row.actions,
      keywords: row.keywords, prominent: row.prominent, detail: row.detail)
    shown.entryList = row.entryList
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
    var version: ExtensionManifest.Version? = nil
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
  var onCatalogChange: ((Set<String>) -> Void)?
  let folder: URL
  private let runner: ExtensionRunner
  private static let quicklinksID = "extension:links-search"
  private(set) var iconRevision = 0 {
    didSet { onIconChange?() }
  }
  var onIconChange: (() -> Void)?
  private let runtime: RuntimeRecorder?
  /// What macOS grants Wicket, checked before a program that declares permissions runs; tests replace it.
  var permissions = Permissions.system
  /// Moves an item to the Trash, so it can be put back; tests replace it.
  var moveToTrash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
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
      saved: settings[command.folder.lastPathComponent],
      quicklinksData: command.id == Self.quicklinksID ? runner.dataDirectory(for: command.id) : nil)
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
  private var running: [UUID: Task<ProviderView, any Error>] = [:]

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

  /// Bookmarks keep their native open action. The submitted cache request runs only if it succeeds.
  /// Copies from before versions predate `cache-icon` and would start a process on every open.
  func cacheBookmarkIcon(_ url: URL, from result: Result?) {
    guard result?.provider == Self.quicklinksID, result?.row.entryList == "links" else { return }
    cacheQuicklinkIcon(url)
  }
  /// Also when an entry is saved, so a new bookmark or site search shows its icon before its first use.
  func cacheQuicklinkIcon(_ url: URL) {
    guard let command = commands[Self.quicklinksID], command.manifest.version != nil,
      let site = QuicklinkSite(url)
    else { return }
    Task {
      let file = site.favicon(in: runner.dataDirectory(for: command.id))
      let exists = await Task.detached { FileManager.default.fileExists(atPath: file.path) }.value
      guard !exists else { return }
      let request = ProviderRequest(
        input: "", fields: ["url": url.absoluteString], action: "cache-icon", submitted: true)
      if case .program(let work) = dispatch(command, request: request, hidden: true, trigger: .item) {
        _ = try? await work()
      }
    }
  }

  func start() {
    watchRoots = watchRoots ?? []
    rescan()
  }
  func reload() async {
    rescan()
    await scan?.value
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
        if self.locations != locations { self.locations = locations }
        discoveryProblems = problems
        let changed = install(commands.mapValues(configured))
        if !changed.isEmpty { onCatalogChange?(changed) }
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
    let decoder = JSONDecoder()
    func readManifest<T: Decodable>(_ folder: URL, as type: T.Type) throws -> T {
      try decoder.decode(type, from: Data(contentsOf: folder.appending(path: "wicket.json")))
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
        let manifest = try readManifest(folder, as: ExtensionManifest.self)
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

  typealias Work = @MainActor () async throws -> ProviderView
  enum Dispatch {
    case view(ProviderView)
    case gate(ProviderView)
    case program(Work)
  }
  func dispatch(
    _ command: ExtensionCommand, request: ProviderRequest, rootMatch: Bool = false,
    hidden: Bool = false, trigger: RuntimeRecord.Trigger = .command,
    permissionStatus: ((Permission) -> Permission.Status)? = nil
  ) -> Dispatch {
    var request = request
    if let field = command.manifest.inputField {
      var fields = request.fields
      let input = fields[field.name] ?? request.input
      fields[field.name] = input.isEmpty ? nil : input
      request = ProviderRequest(
        input: input, fields: fields, action: request.action, submitted: request.submitted,
        locale: request.locale)
    }
    if rootMatch { request.rootMatch = true }
    if let view = command.staticView(for: request) { return .view(view) }
    let status = permissionStatus ?? permissions.status
    let rows = command.manifest.permissions.filter { status($0) != .granted }
      .map { $0.settingsRow(neededBy: command.manifest.name) }
    if !rows.isEmpty { return .gate(ProviderView(items: rows)) }
    return .program { try await self.run(command, request: request, trigger: trigger, silentSuccess: hidden) }
  }

  /// Runs the request selected by dispatch. Cancelling, or `shutdown`, stops the process.
  private func run(
    _ command: ExtensionCommand, request: ProviderRequest, trigger: RuntimeRecord.Trigger, silentSuccess: Bool
  ) async throws -> ProviderView {
    var request = request
    request.settings = command.settings(settings[command.folder.lastPathComponent])
    let rootMatch = request.rootMatch == true
    let id = UUID()
    let task = Task { [runner, request] in try await runner.run(command, request: request) }
    running[id] = task
    defer {
      running[id] = nil
      if command.id == Self.quicklinksID, request.submitted,
        request.action == "open-link" || request.action == "cache-icon"
      {
        iconRevision += 1
      }
    }
    return try await withTaskCancellationHandler {
      do {
        var view = try await task.value
        if view.pageBody(reservedFields: command.manifest.fields) == nil, request.action == nil, !rootMatch,
          !request.submitted || view.saveAction(reservedFields: command.manifest.fields) == nil,
          command.manifest.settings.contains(where: { $0.list?.item != nil }),
          request.fields.keys.allSatisfy({ $0 == command.manifest.inputField?.name })
        {
          let ids = Set(view.items.map(\.id))
          view.items += command.listItems(request.input).filter { !ids.contains($0.id) }
        }
        return view
      } catch {
        let trigger = rootMatch ? .rootPattern : trigger
        if !Task.isCancelled, !(error is CancellationError),
          !(silentSuccess && (error as? ExtensionFailure)?.nothingShown == true)
        {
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
      try moveToTrash(location.folder)
      $0.installs[location.folder.lastPathComponent] = nil
    }
  }

  static func installFiles(in folder: URL) throws {
    let files = FileManager.default
    let extensions = folder.appending(path: "extensions")
    try files.createDirectory(at: extensions, withIntermediateDirectories: true)
    // Refresh Wicket's authoring references together so agents use examples for the current contract.
    try Data(contentsOf: Bundle.wicket.url(forResource: "extension-contract", withExtension: "md")!)
      .write(to: folder.appending(path: "extension-contract.md"), options: .atomic)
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
    // Each example is a manifest, program, and any assets beside them.
    for name in ["agenda", "canvas-controls"] {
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
