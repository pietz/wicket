import AppKit
import Foundation
import Testing

@testable import WicketApp

// What the panel hands the screens and back: launching an application, dictation when the
// screens write the input themselves, and the panel's own lifetime.

/// An application that opens only when the test says so.
@MainActor private final class HeldOpen {
  var opened: [URL] = []
  private var done: [@MainActor (Error?) -> Void] = []
  func open(_ url: URL, _ completion: @escaping @MainActor (Error?) -> Void) {
    opened.append(url)
    done.append(completion)
  }
  func finish(_ error: Error? = nil) {
    for completion in done { completion(error) }
    done.removeAll()
  }
}
/// An application bundle in `root`, so the open policy lets it open.
private func application(in root: URL) throws -> URL {
  let bundle = root.appending(path: "Slow.app")
  try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
  return bundle
}

@MainActor private struct SlowApps {
  let url: URL
  func search(_ input: String) async -> SearchIndex {
    SearchIndex([Row(id: url.path, title: "Slow", actions: [.open(url)])])
  }
}

@MainActor @Test(arguments: [true, false])
func returningOnAnAppHidesAtOnceAndShowsAnyLaunchError(succeeds: Bool) async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let url = try application(in: root)
  let history = UsageHistory(url: root.appending(path: "usage.json"))
  let model = LauncherModel(apps: SlowApps(url: url).search, history: history, folder: root)
  model.agent.connect = { _, _, _ in FakeAgent() }
  model.store.update { $0.providers = [.init("apps")] }
  let held = HeldOpen()
  let panel = RekeyingPanel()
  let controller = PaletteController(model: model, panel: panel, openApplication: held.open)
  controller.show(listen: false)
  let query = "slow"
  model.navigator.input = query
  await model.navigator.settled()
  let result = try #require(model.navigator.selected)
  #expect(result.provider == "apps" && panel.isVisible)
  let now = Date()
  #expect(history.store.frecency(result.id, query: query, now: now) == 0)

  #expect(controller.handle(.run))
  #expect(held.opened == [url] && !panel.isVisible && !controller.isShown)
  #expect(history.store.frecency(result.id, query: query, now: now) == 1)

  let message = "The application could not be opened."
  let error = NSError(domain: "OpenApplication", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
  held.finish(succeeds ? nil : error)
  #expect(panel.isVisible == !succeeds && controller.isShown == !succeeds)
  #expect(model.navigator.actionProblem == (succeeds ? nil : message))
  #expect(history.store.frecency(result.id, query: query, now: now) == 1)
  controller.hide()
  await model.finish()
}

@MainActor @Test func launchingAnAppCancelsAWaitingReturn() async throws {
  let held = HeldOpen()
  let (model, controller, root) = try await staleReturn(openApplication: held.open)
  defer { try? FileManager.default.removeItem(at: root) }
  let url = try application(in: root)
  model.navigator.input = "> B"
  controller.run()
  // A menu item chosen meanwhile opens an application and dismisses the panel.
  controller.run(.open(url))
  #expect(held.opened == [url] && !controller.isShown)
  try release(root, "echo")
  await model.navigator.settled()
  #expect(model.navigator.command == nil)
  #expect(try !requests(in: root.appending(path: "extensions/echo")).contains { $0.isAction })
  held.finish()
  await model.finish()
}

@MainActor private func listening(_ controller: PaletteController, _ fake: FakeTranscriber) async -> Bool {
  controller.input.toggle()
  fake.feeds.last?.yield(.audio(.now))
  return await eventually { controller.input.voice?.state == .listening }
}

@MainActor @Test func aPrefillStopsDictationBeforeItWritesTheInput() async throws {
  let fake = FakeTranscriber()
  let (model, controller, root) = try await staleReturn(transcriber: { fake })
  defer { try? FileManager.default.removeItem(at: root) }
  model.agent.connect = { _, _, _ in FakeAgent() }
  #expect(await listening(controller, fake))
  // A `wicket://agent?input=…` link in a page.
  let link = try #require(URL(string: "wicket://agent?input=Prefilled"))
  model.navigator.go(try #require(Address(url: link)))
  #expect(controller.input.voice?.active == false && fake.stops == 1)
  fake.feeds.last?.yield(.transcript("spoken later"))
  try await Task.sleep(for: .milliseconds(50))
  #expect(model.agent.active && model.navigator.input == "Prefilled")
  await controller.finish()
}

@MainActor @Test func aWaitingReturnStopsDictationStartedMeanwhileBeforeItRuns() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  // A live command whose rerun for `again` waits for `release` and answers the same row.
  let folder = try extensionFolder(
    root, name: "slow",
    script: #"""
      IFS= read -r request
      printf '%s\n' "$request" >>log.jsonl
      row='{"items":[{"id":"go","title":"Go","actions":[{"type":"run","action":"go"}]}]}'
      case "$request" in
        *'"action":"go"'*) echo '{"body":"Done"}' ;;
        *'"query":"again"'*) while [ ! -e release ]; do sleep 0.01; done; printf '%s' "$row" ;;
        *) printf '%s' "$row" ;;
      esac
      """#)
  let fake = FakeTranscriber()
  let model = LauncherModel.testing(in: root)
  await model.extensions.reload()
  let controller = PaletteController(model: model, panel: RoutingPanel(), transcriber: { fake })
  controller.show(orderFront: false, listen: false)
  model.navigator.go(Address(id: "slow"))
  await model.navigator.settled()
  model.navigator.editInput("again")
  controller.run()
  #expect(model.navigator.returnPlan() == .wait)
  // The mic button, before the rerun Return waits for arrives.
  #expect(await listening(controller, fake))
  try release(root, "slow")
  #expect(await eventually(within: .seconds(3)) { model.navigator.body == "Done" })
  #expect(controller.input.voice?.active == false && fake.stops == 1)
  fake.feeds.last?.yield(.transcript("spoken later"))
  try await Task.sleep(for: .milliseconds(50))
  #expect(model.navigator.input == "again")
  #expect(try requests(in: folder).filter(\.isAction).map(\.action) == ["go"])
  await controller.finish()
}

@MainActor @Test func anOffscreenPanelIsReleasedWithItsScreens() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let model = LauncherModel.testing(in: root)
  weak var released: PaletteController?
  weak var view: NSView?
  autoreleasepool {
    let controller = PaletteController(model: model, panel: RoutingPanel())
    controller.show(orderFront: false, listen: false)
    controller.panel.contentView?.layoutSubtreeIfNeeded()
    #expect(controller.panel.field != nil)
    controller.hide()
    released = controller
    view = controller.panel.contentView
  }
  #expect(await eventually { released == nil && view == nil })
  await model.finish()
}

@MainActor @Test func aPatternStillRunningHoldsAskAgentAndDropsAReturnWithNothingToRun() async throws {
  let (model, controller, root) = try await staleReturn()
  defer { try? FileManager.default.removeItem(at: root) }
  let surface = RecordingSurface(wrapping: controller)
  model.navigator.surface = surface
  var lists: [[String]] = []
  surface.onDraw = { lists.append(model.navigator.results.map(\.provider)) }
  model.navigator.input = "> B"
  // The list for what is typed comes after the hold, without Ask agent while the pattern runs.
  #expect(await eventually { !model.root.isSearching })
  #expect(!model.navigator.results.contains { $0.provider == "agent" || $0.row.id == "fallback" })
  #expect(model.navigator.awaitsPattern)
  controller.run()
  #expect(model.navigator.command == nil)
  try release(root, "echo")
  await model.navigator.settled()
  #expect(model.navigator.results.contains { $0.provider == "extension:echo" })
  #expect(model.navigator.command == nil && !model.agent.active)
  #expect(lists.allSatisfy { !$0.contains("agent") })
  controller.hide()
  await model.finish()
}

@MainActor @Test func cmdReturnAsksWhileAPatternIsStillRunning() async throws {
  let (model, controller, root) = try await staleReturn()
  defer { try? FileManager.default.removeItem(at: root) }
  model.navigator.input = "> B"
  #expect(await eventually { !model.root.isSearching })
  model.navigator.askAgent()
  #expect(model.agent.active && model.agent.question == "> B")
  try release(root, "echo")
  await model.navigator.settled()
  controller.hide()
  await model.finish()
}

@MainActor @Test func aPatternThatAnswersNothingBringsAskAgentBackForReturn() async throws {
  let (model, controller, root) = try await staleReturn()
  defer { try? FileManager.default.removeItem(at: root) }
  model.navigator.input = "> E"
  await model.navigator.settled()
  #expect(model.navigator.results.first?.provider == "agent" && !model.navigator.awaitsPattern)
  controller.run()
  #expect(model.agent.active && model.agent.question == "> E")
  controller.hide()
  await model.finish()
}

@MainActor @Test func aSelectedPatternResultRunsWhileAnotherPatternIsStillRunning() async throws {
  let (model, controller, root) = try await staleReturn()
  defer { try? FileManager.default.removeItem(at: root) }
  // A second pattern for the same input that answers only once released, after the first one's row.
  _ = try extensionFolder(
    root, name: "held",
    script: "cat >/dev/null\nwhile [ ! -e release ]; do sleep 0.01; done\necho '{\"items\":[]}'",
    fields: ["match": "^> "])
  model.store.update { $0.providers = [.init("extension:echo"), .init("extension:held")] }
  await model.extensions.reload()
  model.navigator.input = "> C"
  #expect(await eventually { model.navigator.selected?.row.title == "> C" })
  #expect(model.navigator.awaitsPattern)
  controller.run()
  #expect(await eventually { model.navigator.command?.id == "extension:echo" })
  try release(root, "held")
  await model.navigator.settled()
  controller.hide()
  await model.finish()
}

/// Two patterns for `go`: Alpha ranks first but answers only once released, Zulu answers at once.
@MainActor private func twoPatterns() async throws -> (LauncherModel, PaletteController, URL) {
  let (model, controller, root) = try await staleReturn()
  for (name, wait) in [("alpha", "while [ ! -e release ]; do sleep 0.01; done\n"), ("zulu", "")] {
    _ = try extensionFolder(
      root, name: name,
      script: "cat >/dev/null\n" + wait
        + "echo '{\"items\":[{\"id\":\"r\",\"title\":\"\(name) result\",\"actions\":[{\"type\":\"run\"}]}]}'",
      fields: ["match": "^go"])
  }
  model.store.update { $0.providers = [.init("extension:alpha"), .init("extension:zulu")] }
  await model.extensions.reload()
  return (model, controller, root)
}

@MainActor @Test func aReturnPressedBeforeTheRowsOfWhatIsTypedRunsNoRowItDidNotSee() async throws {
  let (model, controller, root) = try await twoPatterns()
  defer { try? FileManager.default.removeItem(at: root) }
  model.navigator.input = "go"
  controller.run()
  // The rows of the earlier input still showed: once Zulu's row and then Alpha's take their place, the
  // Return is dropped instead of running either.
  #expect(await eventually { model.navigator.selected?.provider == "extension:zulu" })
  try release(root, "alpha")
  await model.navigator.settled()
  #expect(model.navigator.results.first?.provider == "extension:alpha")
  #expect(model.navigator.command == nil && !model.agent.active)
  controller.hide()
  await model.finish()
}

@MainActor @Test func aReturnOnAVisiblePatternResultRunsItThoughAHigherRankedOneIsRunning() async throws {
  let (model, controller, root) = try await twoPatterns()
  defer { try? FileManager.default.removeItem(at: root) }
  model.navigator.input = "go"
  #expect(await eventually { model.navigator.selected?.provider == "extension:zulu" })
  controller.run()
  #expect(await eventually { model.navigator.command?.id == "extension:zulu" })
  try release(root, "alpha")
  await model.navigator.settled()
  controller.hide()
  await model.finish()
}

@MainActor @Test func aCommandRowOfAPatternThatAnsweredNothingWaitsForAnotherPattern() async throws {
  let (model, controller, root) = try await staleReturn()
  defer { try? FileManager.default.removeItem(at: root) }
  _ = try extensionFolder(root, name: "needle", fields: ["match": "^needle"])
  _ = try extensionFolder(
    root, name: "held",
    script: "cat >/dev/null\nwhile [ ! -e release ]; do sleep 0.01; done\necho '{\"items\":[]}'",
    fields: ["match": "^needle"])
  model.store.update { $0.providers = [.init("extension:needle"), .init("extension:held")] }
  await model.extensions.reload()
  model.navigator.input = "needle"
  // Needle answered nothing, so its row is its command's, not a result: Return waits for Held.
  #expect(await eventually { model.navigator.selected?.row.id == "command" })
  #expect(model.navigator.selected?.provider == "extension:needle" && model.navigator.awaitsPattern)
  controller.run()
  #expect(model.navigator.command == nil)
  try release(root, "held")
  #expect(await eventually(within: .seconds(3)) { model.navigator.command != nil })
  #expect(model.navigator.command?.id == "extension:needle")
  await model.navigator.settled()
  controller.hide()
  await model.finish()
}

/// Spotlight that delivers one batch only when the test sends it.
private final class HeldFiles: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: AsyncStream<[FileHit]>.Continuation?
  private let home: String
  init(home: String = "/Users/me") { self.home = home }
  var provider: FilesProvider {
    FilesProvider(
      search: { _, _, _ in
        AsyncStream { continuation in self.lock.withLock { self.continuation = continuation } }
      }, home: home, scopes: { [self.home] }, debounce: .zero)
  }
  var started: Bool { lock.withLock { continuation != nil } }
  func send(_ path: String) {
    lock.withLock { continuation }?.yield([FileHit(path: path, isFolder: false)])
  }
}

@MainActor @Test func returnAfterAFailedPatternDoesNothingAndALateFileNeverRuns() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let files = HeldFiles()
  _ = try extensionFolder(root, name: "broken", script: "exit 1", fields: ["match": "^needle"])
  let model = LauncherModel(
    files: files.provider, history: UsageHistory(url: root.appending(path: "usage.json")), folder: root)
  model.agent.connect = { _, _, _ in FakeAgent() }
  model.store.update { $0.providers = [.init("extension:broken"), .init("files")] }
  await model.extensions.reload()
  let surface = RecordingSurface()
  model.navigator.surface = surface
  model.navigator.input = "needle"
  #expect(await eventually { model.navigator.results.contains { $0.row.id == "error" } })
  #expect(model.navigator.selected?.provider == "agent" && files.started)
  // Return twice on Ask agent after the failure: neither asks nor waits for anything.
  model.navigator.run()
  model.navigator.run()
  #expect(!model.agent.active)
  // The footer offers ⌘↩ alone, not a Return that does nothing.
  #expect(model.navigator.presentation.returnLabel == nil)
  files.send("/Users/me/needle.txt")
  #expect(await eventually { model.navigator.selected?.provider == "files" })
  try await Task.sleep(for: .milliseconds(50))
  #expect(surface.effects.isEmpty && !model.agent.active)
  // A pick still runs, and ⌘↩ still asks.
  model.navigator.askAgent()
  #expect(model.agent.active && model.agent.question == "needle")
  await model.finish()
}

/// A Return pressed before the rows waits for the pattern; once the pattern fails, the file Spotlight
/// delivered, before or after the failure, is not what the Return was for: nothing runs. A fresh press on
/// the file, now seen, opens it.
@MainActor @Test(arguments: [true, false])
func anEarlyReturnHeldForAPatternThatFailsOpensNoFile(fileFirst: Bool) async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appending(path: "needle.txt")
  try Data("x".utf8).write(to: file)
  let files = HeldFiles(home: root.path)
  _ = try extensionFolder(
    root, name: "broken", script: "cat >/dev/null\nwhile [ ! -e release ]; do sleep 0.01; done\nexit 1",
    fields: ["match": "^needle"])
  let model = LauncherModel(
    files: files.provider, history: UsageHistory(url: root.appending(path: "usage.json")), folder: root)
  model.agent.connect = { _, _, _ in FakeAgent() }
  model.store.update { $0.providers = [.init("extension:broken"), .init("files")] }
  await model.extensions.reload()
  let surface = RecordingSurface()
  model.navigator.surface = surface
  model.navigator.input = "needle"
  model.navigator.run()
  #expect(await eventually { files.started })
  let fileShown = { model.navigator.results.first?.provider == "files" }
  if fileFirst {
    files.send(file.path)
    #expect(await eventually { fileShown() })
    #expect(surface.effects.isEmpty)
  }
  try release(root, "broken")
  #expect(await eventually { model.navigator.results.contains { $0.row.id == "error" } })
  if !fileFirst {
    files.send(file.path)
    #expect(await eventually { fileShown() })
  }
  try await Task.sleep(for: .milliseconds(50))
  #expect(surface.effects.isEmpty && !model.agent.active)
  model.navigator.select(model.navigator.results.first?.id)
  model.navigator.run()
  #expect(surface.effects.count == 1 && !model.agent.active)
  await model.finish()
}

/// Filling the selected command row's field picks that row: Return runs it with the draft, though a
/// pattern that would rank above it is still running.
@MainActor @Test func returnFromAFilledFieldRunsItsCommandWhileAPatternRuns() async throws {
  let (model, controller, root) = try await staleReturn()
  defer { try? FileManager.default.removeItem(at: root) }
  _ = try extensionFolder(
    root, name: "notes",
    fields: [
      "fields": [
        ["name": "topic", "type": "text", "description": "Topic"],
        ["name": "limit", "type": "number", "description": "Limit"],
      ]
    ])
  _ = try extensionFolder(
    root, name: "held",
    script: "cat >/dev/null\nwhile [ ! -e release ]; do sleep 0.01; done\n" + answering("held result"),
    fields: ["match": "^notes"])
  model.store.update { $0.providers = [.init("extension:notes"), .init("extension:held")] }
  await model.extensions.reload()
  model.navigator.input = "notes"
  #expect(await eventually { model.navigator.selected?.provider == "extension:notes" })
  #expect(model.navigator.selected?.row.id == "command" && model.navigator.awaitsPattern)
  #expect(model.navigator.moveFocus(1) && model.navigator.focusedField == "topic")
  model.navigator.setField("topic", to: "travel")
  controller.run()
  #expect(await eventually { model.navigator.command?.id == "extension:notes" })
  #expect(model.navigator.fieldValues == ["topic": "travel"])
  try release(root, "held")
  await model.navigator.settled()
  controller.hide()
  await model.finish()
}

/// A pick belongs to the row the user chose. Weather's field picks its command row while its own
/// pattern runs; the answer replaces that row, so Return no longer runs whatever took its place unpicked:
/// after a failure, Ask agent standing in for it is refused; after a success, the result the user now
/// sees runs.
@MainActor @Test(arguments: [false, true])
func aPickedCommandRowReplacedByItsOwnPatternLeavesNoPick(succeeds: Bool) async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let answer = succeeds ? answering("Sunny") : "cat >/dev/null\nexit 1"
  _ = try extensionFolder(
    root, name: "weather",
    script: "while [ ! -e release ]; do sleep 0.01; done\n" + answer,
    fields: [
      "match": "^weather$",
      "fields": [
        ["name": "units", "type": "text", "description": "Units"],
        ["name": "days", "type": "number", "description": "Days"],
      ],
    ])
  let model = LauncherModel(
    files: nil, history: UsageHistory(url: root.appending(path: "usage.json")), folder: root)
  model.agent.connect = { _, _, _ in FakeAgent() }
  // Listed for the empty input only: once it is gone, the rows are those composed for "weather".
  _ = try extensionFolder(root, name: "other")
  model.store.update { $0.providers = [.init("extension:weather"), .init("extension:other")] }
  await model.extensions.reload()
  let surface = RecordingSurface()
  model.navigator.surface = surface
  model.navigator.input = "weather"
  #expect(await eventually { model.navigator.results.map(\.row.id) == ["command"] })
  #expect(model.navigator.selected?.provider == "extension:weather" && model.navigator.awaitsPattern)
  #expect(model.navigator.moveFocus(1) && model.navigator.focusedField == "units")
  if !succeeds { model.navigator.setField("units", to: "Celsius") }
  try release(root, "weather")
  #expect(
    await eventually { !model.navigator.awaitsPattern && model.navigator.selected?.row.id != "command" })
  #expect(model.navigator.selected?.provider == (succeeds ? "extension:weather" : "agent"))
  model.navigator.run()
  if succeeds {
    #expect(await eventually { !surface.effects.isEmpty })
    #expect(!model.agent.active)
  } else {
    #expect(model.navigator.presentation.returnLabel == nil)
    try await Task.sleep(for: .milliseconds(50))
    #expect(!model.agent.active && surface.effects.isEmpty)
    // Picking the highlighted Ask agent lets Return ask, and the footer is drawn again with its hint.
    let drawn = surface.changes.count
    model.navigator.select(model.navigator.selection)
    #expect(model.navigator.presentation.returnLabel != nil && surface.changes.count == drawn + 1)
  }
  await model.finish()
}

@MainActor @Test func aSuccessfulPatternKeepsTheCommandRowBeingFilled() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  _ = try extensionFolder(
    root, name: "weather",
    script: "while [ ! -e release ]; do sleep 0.01; done\n" + answering("Sunny"),
    fields: [
      "match": "^weather$",
      "fields": [
        ["name": "units", "type": "text", "description": "Units"],
        ["name": "days", "type": "number", "description": "Days"],
      ],
    ])
  let model = LauncherModel.testing(in: root)
  let navigator = model.navigator
  let surface = RecordingSurface()
  navigator.surface = surface
  await model.extensions.reload()
  navigator.editInput("weather")
  try #require(await eventually { navigator.selected?.row.id == "command" && navigator.awaitsPattern })
  try #require(navigator.moveFocus(1))
  navigator.setField("units", to: "Celsius")
  #expect(navigator.focusedField == "units" && navigator.fieldValues == ["units": "Celsius"])
  try release(root, "weather")
  await navigator.settled()

  #expect(navigator.results.contains { $0.row.title == "Sunny" })
  #expect(navigator.selected?.row.id == "command" && navigator.focusedField == "units")
  #expect(navigator.fieldValues == ["units": "Celsius"])
  navigator.run()
  await navigator.settled()
  #expect(navigator.command?.id == "extension:weather" && navigator.fieldValues == ["units": "Celsius"])
  await model.finish()
}

@MainActor @Test(arguments: [false, true])
func aCollidingPatternItemReturnsWhenTheRootDraftEnds(byMoving: Bool) async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let answer = answering("Sunny").replacingOccurrences(of: #""id":"one""#, with: #""id":"command""#)
  _ = try extensionFolder(
    root, name: "weather",
    script: "while [ ! -e release ]; do sleep 0.01; done\n" + answer,
    fields: [
      "match": "^weather$",
      "fields": [
        ["name": "units", "type": "text", "description": "Units"],
        ["name": "days", "type": "number", "description": "Days"],
      ],
    ])
  let model = LauncherModel.testing(in: root)
  let navigator = model.navigator
  let surface = RecordingSurface()
  navigator.surface = surface
  await model.extensions.reload()
  navigator.editInput("weather")
  try #require(await eventually { navigator.selected?.row.id == "command" && navigator.awaitsPattern })
  navigator.setField("units", to: "Celsius")
  try release(root, "weather")
  await navigator.settled()
  #expect(navigator.fieldValues == ["units": "Celsius"])
  #expect(!navigator.results.contains { $0.row.title == "Sunny" })

  if byMoving {
    navigator.select(nil)
  } else {
    navigator.setField("units", to: "")
  }
  #expect(navigator.fieldValues.isEmpty)
  if let item = surface.presentation.rows.first(where: { $0.row.title == "Sunny" }) {
    navigator.select(item.id)
    navigator.run()
    #expect(surface.effects == [.run(.copy("Sunny"), from: item)])
  } else {
    Issue.record("The pattern item should return as soon as the draft ends.")
  }
  await model.finish()
}
