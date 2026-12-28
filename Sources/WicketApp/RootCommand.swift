import Foundation

typealias AppSearch = @MainActor (String) async -> SearchIndex

/// Root search: the installed apps, Spotlight files, extension items and pattern extensions, ranked into
/// one list for an input (`Ranking.compose`). Sources answer progressively; each search delivers a
/// complete list whenever its sources allow, and nothing from a search that a newer one or `cancel`
/// replaced. The panel and headless `--query` both search through it.
@MainActor final class RootCommand {
  struct Output {
    /// The input the list was composed for.
    let input: String
    let rows: [Result]
    let firstProblem: String?
    let home: [Result]
    var results: [Result] { home.isEmpty ? rows : home + rows }
    var refreshed = false
  }
  /// How long the list waits for pattern extensions whose regex matched: a few frames, more than the
  /// bundled calculator's few milliseconds and short enough that a slow pattern never delays typing.
  static let patternHold = Duration.milliseconds(30)

  /// The installed apps, the one source answered in process besides file search.
  private let apps: AppSearch?
  private let files: FilesProvider?
  private let directory: CommandDirectory
  private let store: ConfigurationStore
  private let history: UsageHistory
  private var extensions: ExtensionHost { directory.extensions }

  private var appMatches: [SearchIndex.Match] = []
  /// The previous file rows stay until the search for a new input ends.
  private var fileRows: [Row] = []
  private var fileMatches: [SearchIndex.Match] = []
  private var indexedNames: [Ranking.Names] = []
  private var activities: [String: Row] = [:]
  private var timers: [String: Task<Void, Never>] = [:]
  private var patterns: [String: Ranking.Pattern] = [:]
  /// The pattern extensions whose regex matched the input; their answers are `patterns`.
  private var matchedPatterns: Set<String> = []
  private var tasks: [Task<Void, Never>] = []
  private var generation = 0
  private var allowsAgent = true
  /// Sources whose results for this input may still arrive: running pattern extensions and file search.
  private(set) var pending: Set<String> = []
  /// From the start of a search to its first list, or until it is cancelled.
  private(set) var isSearching = false
  /// Why the last list has a strong match, or nil when nothing matches strongly.
  private(set) var strongReason: String?

  init(
    apps: AppSearch?, files: FilesProvider?, directory: CommandDirectory, store: ConfigurationStore,
    history: UsageHistory
  ) {
    self.apps = apps
    self.files = files
    self.directory = directory
    self.store = store
    self.history = history
  }

  /// The pattern extensions that matched the input and have not answered yet. What is typed was meant
  /// for them: Ask agent and fallbacks wait for them (`Ranking.compose`). The list itself waits only
  /// `patternHold`. Return on a stale pattern action waits for its own extension.
  var runningPatterns: Set<String> { matchedPatterns.filter { patterns[$0] == nil } }
  /// Searches for `input`, replacing any search before it. `speaking`: voice is writing the input, so
  /// pattern extensions wait a moment before running. `deliver` gets each list.
  func search(
    _ input: String, speaking: Bool, allowsAgent: Bool = true,
    initial: (id: String, view: ProviderView)? = nil,
    sleep: (@Sendable (Duration) async throws -> Void)? = nil, deliver: @escaping (Output) -> Void
  ) {
    cancel()
    self.allowsAgent = allowsAgent
    isSearching = true
    let current = generation
    let request = ProviderRequest(input: input, event: .match)
    let host = extensions
    let configuration = store.configuration
    appMatches = []
    activities.removeAll()
    patterns.removeAll()
    let active = configuration.sources(extensions: extensions.ids).filter(\.enabled)
    let query = SearchQuery(input)
    // Extension items and host setting names are in memory, matched once per input.
    let keyword = KeywordQuery(input)
    indexedNames = active.compactMap { extensions.commands[$0.id] }.map { command in
      let exact = keyword.map { keyword in
        { (row: Row) in
          keyword.argument(
            for: row, from: command.id,
            fieldsFor: {
              self.directory.availableFields($0, in: configuration)
            }) != nil
        }
      }
      return Ranking.Names(
        provider: command.id, kind: .item, matches: command.rootItems(query, including: exact))
    }
    indexedNames += directory.hosts.map {
      Ranking.Names(provider: $0.id, kind: .host, matches: $0.rootMatches(query))
    }
    // The previous file rows stay until the search for this input ends, so files do not vanish and
    // return on every keystroke; ranking drops those the new input no longer matches.
    let files = files.flatMap { files in
      active.contains { $0.id == files.id } && FileSearch.predicate(for: input) != nil ? files : nil
    }
    if files == nil { fileRows = [] }
    fileMatches = SearchIndex(fileRows).scored(query, forFile: true)
    let apps = active.contains { $0.id == AppsProvider.id } ? apps : nil
    var appsReady = apps == nil
    let compose = { [weak self] in
      guard let self else { return }
      isSearching = false
      deliver(rank(query))
    }
    // The list is delivered once the apps answered and, for up to `patternHold`, the pattern
    // extensions whose regex matched, so a calculation lands with the rest of the list rather than
    // after it, without an Ask agent row first. A slower pattern adds its rows when it finishes.
    // One missing a permission it declares runs nothing here and shows nothing: typing never brings up
    // Wicket's permission row, which shows when the command is entered.
    let programs = active.compactMap { entry -> (ExtensionCommand, ExtensionHost.Work)? in
      guard let command = host.commands[entry.id], command.manifest.matches(input),
        case .program(let work) = host.dispatch(command, request: request)
      else { return nil }
      // The action already answered with the state to show. Avoid a second process.
      if input.isEmpty, let initial, initial.id == command.id {
        updateActivity(command, view: initial.view, sleep: sleep, deliver: deliver)
        return nil
      }
      return (command, work)
    }
    matchedPatterns = Set(programs.map { $0.0.id })
    // Back to home must be immediate even when an activity is checking its state.
    var holding = !input.isEmpty && !programs.isEmpty
    let hold = Task { [weak self] in
      guard holding, (try? await Task.sleep(for: Self.patternHold)) != nil, let self, generation == current
      else { return }
      holding = false
      if appsReady { compose() }
    }
    tasks.append(hold)
    if let apps {
      tasks.append(
        Task { [weak self] in
          let index = await apps(input)
          guard let self, !Task.isCancelled, generation == current else { return }
          appMatches = index.scored(query)
          appsReady = true
          if !holding { compose() }
        })
    }
    for (command, work) in programs {
      let id = command.id
      pending.insert(id)
      tasks.append(
        Task { [weak self] in
          do {
            if speaking { try await Task.sleep(for: .milliseconds(350)) }
            // A match is never an action, so it always answers a view.
            let view = try await work() ?? ProviderView()
            guard let self, !Task.isCancelled, generation == current else { return }
            if input.isEmpty, view.home {
              patterns[id] = .items([])
              updateActivity(command, view: view, sleep: sleep, deliver: deliver)
            } else {
              // At the root a pattern result only contributes items; a body is entered like a detail.
              patterns[id] =
                view.pageBody(reservedFields: command.manifest.fields) == nil
                ? .items(view.items)
                : .items([
                  Row(
                    id: "detail", title: command.manifest.name, subtitle: "Show details",
                    icon: command.manifest.icon,
                    actions: [.run(Address(id: id, input: input, link: true))])
                ])
            }
          } catch {
            guard let self, !Task.isCancelled, generation == current else { return }
            patterns[id] = .failed(
              error.localizedDescription.components(separatedBy: "\n").first ?? "")
          }
          guard let self, !Task.isCancelled, generation == current else { return }
          pending.remove(id)
          if holding, pending.isDisjoint(with: matchedPatterns) {
            holding = false
            hold.cancel()
          }
          if appsReady, !holding { compose() }
        })
    }
    // Each file batch replaces the previous one. A batch can be partial (one search group, or one
    // still gathering), so the carried rows keep their places in front, keeping what Return runs, until
    // the search ends and shows what was really found. Cancelling the task stops both Spotlight queries.
    if let files {
      pending.insert(files.id)
      let carried = fileRows
      tasks.append(
        Task { [weak self] in
          var found: [Row] = []
          for await rows in files.batches(for: request.input) {
            guard let self, !Task.isCancelled, generation == current else { return }
            found = rows
            let fresh = Dictionary(rows.map { ($0.id, $0) }) { first, _ in first }
            let kept = Set(carried.map(\.id))
            fileRows = carried.map { fresh[$0.id] ?? $0 } + rows.filter { !kept.contains($0.id) }
            fileMatches = SearchIndex(fileRows).scored(query, forFile: true)
            if appsReady, !holding { compose() }
          }
          guard let self, !Task.isCancelled, generation == current else { return }
          fileRows = found
          fileMatches = SearchIndex(found).scored(query, forFile: true)
          pending.remove(files.id)
          if appsReady, !holding { compose() }
        })
    }
    if appsReady, !holding { compose() }
  }

  /// Only the visible activity polls. Never keep a CLI search open or rerun unrelated sources.
  private func updateActivity(
    _ command: ExtensionCommand, view: ProviderView?,
    sleep: (@Sendable (Duration) async throws -> Void)?, deliver: @escaping (Output) -> Void
  ) {
    let id = command.id
    activities[id] = view?.home == true ? view?.items.first : nil
    guard activities[id] != nil, let sleep, let delay = view?.refreshDelay else { return }
    let current = generation
    timers[id] = Task { [weak self] in
      guard (try? await sleep(max(delay, .seconds(1)))) != nil, !Task.isCancelled,
        let self, generation == current
      else { return }
      var next: ProviderView?
      if case .program(let work) = extensions.dispatch(
        command, request: ProviderRequest(input: "", event: .match))
      {
        next = try? await work()
      }
      guard !Task.isCancelled, generation == current else { return }
      updateActivity(command, view: next, sleep: sleep, deliver: deliver)
      if !isSearching {
        var output = rank(SearchQuery(""))
        output.refreshed = true
        deliver(output)
      }
    }
  }

  /// Stops the search: nothing it started is delivered any more.
  func cancel() {
    generation += 1
    for timer in timers.values { timer.cancel() }
    timers.removeAll()
    for task in tasks { task.cancel() }
    tasks.removeAll()
    isSearching = false
    pending.removeAll()
    matchedPatterns.removeAll()
  }

  /// Waits until the search is done, including a search started while this was waiting.
  func settled() async {
    var seen = generation
    repeat {
      seen = generation
      for task in tasks { await task.value }
    } while seen != generation
  }

  private func alias(for input: String, in configuration: Configuration) -> (String, Result)? {
    guard !configuration.aliases.isEmpty else { return nil }
    let word = String(input.prefix { $0 != " " })
    guard let address = configuration.aliases[word.lowercased()], let target = HotkeyTarget(address),
      let result = directory.aliasResult(target, in: configuration)
    else { return nil }
    return (word, result)
  }

  /// A turn ended while the user was typing. Reuse the current matches without restarting programs.
  /// If the first list is still pending, it will pick up the change when it arrives.
  func enableAgent(for input: String) -> Output? {
    guard !allowsAgent else { return nil }
    allowsAgent = true
    return isSearching ? nil : rank(SearchQuery(input))
  }

  private func rank(_ query: SearchQuery) -> Output {
    let configuration = store.configuration
    let enabled = Set(configuration.sources(extensions: extensions.ids).filter(\.enabled).map(\.id))
    let commands = extensions.commands.filter { enabled.contains($0.key) }
    let names =
      [
        Ranking.Names(provider: AppsProvider.id, kind: .app, matches: appMatches),
        Ranking.Names(provider: "files", kind: .file, matches: fileMatches),
      ] + indexedNames
    let ranked = Ranking.compose(
      query: query, names: names, patterns: patterns, running: runningPatterns,
      extensions: commands.mapValues(\.manifest),
      problems: extensions.problems.filter { enabled.contains($0.key) },
      hosts: directory.rootRows(configuration), alias: alias(for: query.input, in: configuration),
      hostFields: { directory.availableFields($0, in: configuration) },
      usage: history.store, now: Date(), agentConnected: allowsAgent && store.agentConnected)
    let home = activities.keys.sorted().compactMap { id in
      activities[id].map { Result(provider: id, row: $0, patternInput: "") }
    }
    strongReason = home.isEmpty ? ranked.strongReason : "home activity"
    return Output(input: query.input, rows: ranked.results, firstProblem: ranked.firstProblem, home: home)
  }
}
