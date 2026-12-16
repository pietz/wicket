import Foundation
import Testing

@testable import WicketApp

extension Configuration {
  func save(at url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(self).write(to: url, options: .atomic)
  }
}

extension ConfigurationStore {
  /// Tests set configuration the way anything else does: by writing the file.
  func update(_ edit: (inout Configuration) -> Void) {
    var value = configuration
    edit(&value)
    try? value.save(at: url)
    load()
  }
}

extension LauncherModel {
  /// Return as the model sees it, without the panel's effects on the system: the selected row's
  /// action, or the follow-up of a conversation. False for an effect the panel would run.
  @discardableResult func activateReturn() -> Bool {
    navigator.pick().map { navigator.activate($0.action, from: $0.from) } ?? false
  }
  /// A model with no built-in providers that keeps its settings and usage in `folder`, holding every
  /// permission without asking macOS. `official` links the official extensions into its `extensions`.
  static func testing(in folder: URL, official: Bool = false) -> LauncherModel {
    if official { linkOfficialExtensions(into: folder) }
    let model = LauncherModel(
      history: UsageHistory(url: folder.appending(path: "usage.json")), folder: folder)
    model.store.agentInstalled = { _ in true }
    model.store.checkSignIn = { _ in .unknown }
    model.extensions.permissions = Permissions(status: { _ in .granted }, request: { _ in })
    return model
  }
}

/// What a fake hotkey registration returns: any object stands for a registered shortcut.
final class Handle {}

/// The requests a test extension logged, one JSON line each, to `log.jsonl` in its folder.
func requests(in folder: URL) throws -> [ProviderRequest] {
  let log = (try? String(contentsOf: folder.appending(path: "log.jsonl"), encoding: .utf8)) ?? ""
  return try log.split(separator: "\n").map {
    try JSONDecoder().decode(ProviderRequest.self, from: Data($0.utf8))
  }
}

/// A turn asked as the user would, from the screen shown, and answered.
@MainActor @discardableResult
func finishTurn(
  _ model: LauncherModel, _ question: String, _ answer: String, elapsed: TimeInterval = 0
) async throws -> FakeAgent {
  let fake = FakeAgent()
  model.agent.connect = { _, _, _ in fake }
  let turnNow = model.agent.turnNow
  var now = turnNow()
  model.agent.turnNow = { now }
  defer { model.agent.turnNow = turnNow }
  model.navigator.send(question)
  #expect(await eventually { fake.running })
  fake.text(answer)
  now += elapsed
  fake.end()
  #expect(await eventually { !model.agent.busy && fake.stopped })
  return fake
}
/// Finishes one question through the real session and a fake agent, whose process ends with the turn.
@MainActor @discardableResult
func finishTurn(_ session: AgentSession, _ question: String, _ answer: String) async throws -> FakeAgent {
  let fake = FakeAgent()
  session.connect = { _, _, _ in fake }
  session.ask(question, settings: .init())
  #expect(await eventually { fake.running })
  fake.text(answer)
  fake.end()
  #expect(await eventually { !session.busy && fake.stopped })
  return fake
}

/// A model and its panel with a fake microphone. The panel routes keys and never shows.
@MainActor func voicedPanel(
  in folder: URL, panel: PalettePanel = RoutingPanel(), transcriber: @escaping () -> any Transcriber
) -> (LauncherModel, PaletteController) {
  let model = LauncherModel.testing(in: folder)
  return (model, PaletteController(model: model, panel: panel, transcriber: transcriber))
}

/// Stands in for the panel the screens show in, or stands before it (`next`), which still draws,
/// records what leaves the screens and lets a test see each drawing.
@MainActor final class RecordingSurface: PaletteSurface {
  let next: (any PaletteSurface)?
  var effects: [PaletteEffect] = []
  var onEffect: (PaletteEffect) -> Void = { _ in }
  var effectSucceeds = true
  /// Each drawing of what the screens show, once the panel drew it.
  var onDraw: () -> Void = {}
  /// Every change drawn, in order.
  var changes: [PaletteChange] = []
  private(set) var presentation = PalettePresentation()
  init(wrapping next: (any PaletteSurface)? = nil) { self.next = next }
  func present(_ change: PaletteChange, _ presentation: PalettePresentation) {
    next?.present(change, presentation)
    self.presentation = presentation
    changes.append(change)
    if change != .selection { onDraw() }
  }
  /// Up unless a test says otherwise; hiding and showing it change it.
  var shown = true
  var isShown: Bool { next?.isShown ?? shown }
  let tileGrids = PageTileGrids()
  func tileGrid(containing target: String, turn: String) -> PageTileGrid? {
    next?.tileGrid(containing: target, turn: turn) ?? tileGrids[target]
  }
  /// How often the panel was shown.
  var shows = 0
  /// Shows the wrapped panel in place of `show`, such as without ordering it front.
  var showing: ((@escaping () -> Void) -> Void)?
  func show(arriving: @escaping () -> Void) {
    shown = true
    shows += 1
    if let showing {
      showing(arriving)
    } else if let next {
      next.show(arriving: arriving)
    } else {
      arriving()
    }
  }
  @discardableResult func perform(_ effect: PaletteEffect) -> Bool {
    if effect == .hide { shown = false }
    effects.append(effect)
    onEffect(effect)
    return next?.perform(effect) ?? effectSucceeds
  }
  func count(_ effect: PaletteEffect) -> Int { effects.filter { $0 == effect }.count }
}

/// Starts a loopback HTTP fixture whose first stdout line is its assigned port.
func serveHTTPFixture(in folder: URL, source: String) async throws -> (Process, String) {
  let server = Process()
  server.executableURL = URL(filePath: "/usr/bin/python3")
  server.currentDirectoryURL = folder
  server.arguments = ["-u", "-c", source]
  let output = Pipe()
  server.standardOutput = output
  try server.run()
  let portLine = await withCheckedContinuation { continuation in
    DispatchQueue.global().async {
      continuation.resume(returning: output.fileHandleForReading.availableData)
    }
  }
  let port = String(decoding: portLine, as: UTF8.self)
    .trimmingCharacters(in: .whitespacesAndNewlines)
  guard UInt16(port) != nil else {
    if server.isRunning { server.terminate() }
    throw ExtensionFailure("HTTP fixture did not report a port")
  }
  return (server, "http://127.0.0.1:\(port)")
}

func document(_ body: String, streaming: Bool = false) -> Page {
  Page(body: body, streaming: streaming)
}

extension PageBlock {
  static func heading(_ level: Int, _ text: String) -> PageBlock {
    .heading(level, PageInline(runs: [.text(AttributedString(text))]))
  }

  static func paragraph(_ text: String) -> PageBlock {
    .paragraph(PageInline(runs: [.text(AttributedString(text))]))
  }

  var isTimeline: Bool {
    if case .timeline = self { true } else { false }
  }

  var rows: [PageItem] {
    switch self {
    case .rows(let items), .properties(let items): items
    default: children.flatMap(\.rows)
    }
  }

  var children: [PageBlock] {
    switch self {
    case .list(_, _, let items): items.flatMap { $0 }
    case .quote(let blocks), .card(_, let blocks), .columns(let blocks): blocks
    default: []
    }
  }

  var renderedText: String {
    switch self {
    case .heading(_, let text), .paragraph(let text): text.plain
    case .code(let code, _): code
    case .table(let table):
      ([table.header] + table.rows).map { $0.map(\.plain).joined(separator: " ") }
        .joined(separator: "\n")
    case .rows(let items), .properties(let items), .progresses(let items), .badges(let items):
      items.map(\.renderedText).joined(separator: "\n")
    case .tile(let item): item.renderedText
    default: children.map(\.renderedText).joined(separator: "\n")
    }
  }

  var inlineLinks: [URL] {
    let text: [PageInline]
    switch self {
    case .heading(_, let inline), .paragraph(let inline): text = [inline]
    case .table(let table): text = table.header + table.rows.flatMap { $0 }
    default: return children.flatMap(\.inlineLinks)
    }
    return text.flatMap { inline in
      inline.runs.flatMap { run -> [URL] in
        guard case .text(let attributed) = run else { return [] }
        return attributed.runs.compactMap(\.link)
      }
    }
  }
}

extension PageItem {
  fileprivate var renderedText: String {
    [label, title, subtitle, value].compactMap { $0 }.joined(separator: " ")
  }
}

extension ProviderRequest {
  var searchText: String { fields["query"] ?? input }
}
