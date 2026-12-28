import Foundation
import Synchronization
import Testing

@testable import WicketApp

/// Automatic refresh (`refreshAfterMs`), driven through the navigator with a clock the test advances.

/// Sleeps end only when the test moves the time forward or the sleeping task is cancelled.
private final class ManualClock: Sendable {
  private struct State {
    var now = Duration.zero
    var sleepers: [UUID: (until: Duration, wake: CheckedContinuation<Void, any Error>)] = [:]
    var delays: [Duration] = []
  }
  private let state = Mutex(State())
  var sleeping: Int { state.withLock { $0.sleepers.count } }
  /// Every delay asked for, in order.
  var delays: [Duration] { state.withLock { $0.delays } }

  func sleep(_ delay: Duration) async throws {
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { wake in
        let cancelled = state.withLock { state in
          // Checked under the lock that `onCancel` takes, so a cancellation is never missed.
          if Task.isCancelled { return true }
          state.delays.append(delay)
          state.sleepers[id] = (state.now + delay, wake)
          return false
        }
        if cancelled { wake.resume(throwing: CancellationError()) }
      }
    } onCancel: {
      state.withLock { $0.sleepers.removeValue(forKey: id) }?.wake.resume(throwing: CancellationError())
    }
  }
  func advance(_ delay: Duration) {
    let due = state.withLock { state in
      state.now += delay
      let due = state.sleepers.filter { $0.value.until <= state.now }
      for id in due.keys { state.sleepers[id] = nil }
      return due.values.map(\.wake)
    }
    for wake in due { wake.resume() }
  }
}

/// An open extension that logs each request, then prints `view.json` with COUNT as the request's number.
/// While `hold` exists it waits before printing, and it fails while `fail` exists.
@MainActor private final class Monitor {
  let root: URL
  let folder: URL
  let model: LauncherModel
  let surface = RecordingSurface()
  let clock = ManualClock()
  var navigator: Navigator { model.navigator }

  init(_ view: String, manifest: [String: Any] = ["fields": []]) async throws {
    root = try scratch()
    folder = try extensionFolder(
      root, name: "monitor",
      script: #"""
        IFS= read -r request
        printf '%s\n' "$request" >>log.jsonl
        count=$(($(wc -l <log.jsonl)))
        while [ -e hold ]; do sleep 0.01; done
        if [ -e fail ]; then echo 'No reading' >&2; exit 1; fi
        case "$request" in
          *'"event":"action"'*) if [ -e action.json ]; then sed "s/COUNT/$count/g" action.json; exit; fi ;;
        esac
        sed "s/COUNT/$count/g" view.json
        """#, fields: manifest)
    model = LauncherModel.testing(in: root)
    try answer(view)
    await model.extensions.reload()
    model.navigator.surface = surface
    model.navigator.readSleep = { [clock] in try await clock.sleep($0) }
  }
  func open() async {
    navigator.go(Address(id: "monitor"))
    await navigator.settled()
  }
  func answer(_ view: String, to event: String = "view") throws {
    try Data(view.utf8).write(to: folder.appending(path: event + ".json"), options: .atomic)
  }
  func set(_ marker: String, _ on: Bool) throws {
    let file = folder.appending(path: marker)
    if on { try Data().write(to: file) } else { try FileManager.default.removeItem(at: file) }
  }
  var log: [ProviderRequest] { (try? requests(in: folder)) ?? [] }
  var actions: Int { log.count(where: \.isAction) }
  /// The view's timer is running.
  func armed() async -> Bool { await eventually { self.clock.sleeping == 1 } }
  /// `count` requests were made and the last one was answered.
  func answered(_ count: Int) async -> Bool {
    await eventually(within: .seconds(5)) { self.log.count == count && self.navigator.command?.busy != true }
  }
  /// Lets everything already queued on the main actor run.
  func drain() async {
    for _ in 0..<50 { await Task.yield() }
  }
  func finish() async {
    await model.finish()
    try? FileManager.default.removeItem(at: root)
  }
}

/// With a text field the first item is selected on arrival. Without one the bar drafts a question.
private var searchable: [String: Any] { ["fields": [["name": "query", "type": "text", "label": "Query"]]] }
private let page = #"{"body":"Reading COUNT","refreshAfterMs":1000}"#
private func list(_ ids: String..., refresh: Bool = true) -> String {
  let items = ids.map {
    #"{"id":"\#($0)","title":"\#($0) COUNT","actions":[{"type":"copy","text":"\#($0)"}]}"#
  }
  return #"{"items":[\#(items.joined(separator: ","))]\#(refresh ? #","refreshAfterMs":1000"# : "")}"#
}

@Test func refreshDelaysAreBoundedAndAWrongOneKeepsTheView() throws {
  func view(_ value: String, form: Bool = false) throws -> (ProviderView, [String]) {
    let warnings = ExtensionWarnings()
    let decoder = JSONDecoder()
    decoder.userInfo[ExtensionWarnings.key] = warnings
    let controls = form ? #","form":{"action":"save"},"fields":[{"name":"a","type":"text"}]"# : ""
    let json = #"{"body":"A","refreshAfterMs":\#(value)\#(controls)}"#
    return (try decoder.decode(ProviderView.self, from: Data(json.utf8)), warnings.messages)
  }
  for (value, delay) in [
    ("1", Duration.milliseconds(100)), ("99", .milliseconds(100)), ("100", .milliseconds(100)),
    ("101", .milliseconds(101)), ("1000", .seconds(1)), ("2500", .milliseconds(2500)),
    ("\(Int.max)", .seconds(86_400)),
  ] {
    let (view, warnings) = try view(value)
    #expect(view.refreshDelay == delay && warnings.isEmpty)
    #expect(try JSONDecoder().decode(ProviderView.self, from: JSONEncoder().encode(view)) == view)
  }
  for value in ["0", "-5", "1.5", #""1000""#, "true"] {
    let (view, warnings) = try view(value)
    #expect(view.body == "A" && view.refreshDelay == nil && warnings.count == 1, "\(value)")
  }
  let (absent, warnings) = try view("null")
  #expect(absent.refreshDelay == nil && warnings.isEmpty)
  #expect(try view("1000", form: true).0.refreshDelay == nil)
}

@MainActor @Test func aViewIsReadAgainUntilItStopsAsking() async throws {
  let monitor = try await Monitor(#"{"body":"Reading COUNT","refreshAfterMs":10}"#)
  await monitor.open()
  let navigator = monitor.navigator
  let turn = navigator.pageTurn
  for count in 2...4 {
    #expect(await monitor.armed())
    monitor.clock.advance(.milliseconds(99))
    await monitor.drain()
    #expect(monitor.log.count == count - 1)
    monitor.clock.advance(.milliseconds(1))
    #expect(await monitor.answered(count))
    // The page keeps its turn, and with it the scroll position.
    #expect(navigator.body == "Reading \(count)" && navigator.pageTurn == turn)
  }
  #expect(monitor.clock.delays.allSatisfy { $0 == .milliseconds(100) })
  try monitor.answer(#"{"body":"Finished"}"#)
  #expect(await monitor.armed())
  monitor.clock.advance(.seconds(1))
  #expect(await monitor.answered(5))
  #expect(navigator.body == "Finished" && monitor.clock.sleeping == 0)
  #expect(monitor.log.allSatisfy { $0.event == .view && $0.action == nil })
  await monitor.finish()
}

@MainActor @Test func aRefreshAfterAnActionReadsWithTheCurrentFieldsAndNeverRepeatsIt() async throws {
  let monitor = try await Monitor(
    #"""
    {"body":"Speed COUNT","refreshAfterMs":1000,"actions":[{"type":"run","action":"start"}],
     "fields":[{"name":"unit","type":"choice","options":["a","b"],"value":"b"}]}
    """#,
    manifest: [
      "fields": [
        ["name": "query", "type": "text", "label": "Query"],
        ["name": "size", "type": "number", "label": "Size"],
      ]
    ])
  monitor.navigator.go(Address(id: "monitor", fields: ["query": "home", "size": "3"]))
  await monitor.navigator.settled()
  monitor.navigator.run(monitor.navigator.viewActions.first, fromView: true)
  await monitor.navigator.settled()
  #expect(monitor.log.count == 2 && monitor.actions == 1)
  for count in 3...5 {
    #expect(await monitor.armed())
    monitor.clock.advance(.seconds(1))
    #expect(await monitor.answered(count))
    #expect(monitor.log.last?.event == .view)
    #expect(monitor.log.last?.fields == ["query": "home", "size": "3", "unit": "b"])
  }
  #expect(monitor.actions == 1)
  await monitor.finish()
}

@MainActor @Test func aSlowRefreshNeitherOverlapsNorShowsAsBusy() async throws {
  let monitor = try await Monitor(page)
  await monitor.open()
  let navigator = monitor.navigator
  navigator.busyDelay = .zero
  #expect(await monitor.armed())
  try monitor.set("hold", true)
  monitor.clock.advance(.seconds(1))
  #expect(await eventually { monitor.log.count == 2 })
  let drawings = monitor.surface.changes.count
  monitor.clock.advance(.seconds(60))
  await monitor.drain()
  #expect(monitor.log.count == 2 && monitor.clock.sleeping == 0 && navigator.command?.refreshing == true)
  #expect(!navigator.showsBusy && !navigator.presentation.waitingForRows)
  #expect(monitor.surface.changes.count == drawings && navigator.body == "Reading 1")
  try monitor.set("hold", false)
  #expect(await monitor.answered(2))
  // The next delay starts from this response.
  #expect(await monitor.armed())
  #expect(navigator.body == "Reading 2" && monitor.clock.delays.count == 2)
  await monitor.finish()
}

@MainActor @Test func aRefreshedListKeepsTheSelectedRowAndNeverMovesReturnToANeighbor() async throws {
  let monitor = try await Monitor(list("a", "b", "c"), manifest: searchable)
  await monitor.open()
  let navigator = monitor.navigator
  let turn = navigator.pageTurn
  func refresh(_ view: String, _ count: Int) async throws {
    try monitor.answer(view)
    #expect(await monitor.armed())
    monitor.clock.advance(.seconds(1))
    #expect(await monitor.answered(count))
    #expect(navigator.pageTurn == turn && navigator.presentation.refreshed)
  }
  // Nobody chose the first row, yet Return keeps it once shown.
  #expect(navigator.selected?.row.id == "a")
  try await refresh(list("b", "a", "c"), 2)
  #expect(navigator.selected?.row.title == "a 2")
  navigator.move(1)
  #expect(navigator.selected?.row.id == "c")
  try await refresh(list("c", "a", "b"), 3)
  #expect(navigator.selected?.row.id == "c")
  try await refresh(list("a", "b"), 4)
  #expect(navigator.selection == nil && navigator.selected == nil)
  // It stays off a returning row too, until the user picks one.
  try await refresh(list("c", "a"), 5)
  #expect(navigator.selection == nil)
  navigator.move(1)
  #expect(navigator.selected?.row.id == "c")
  await monitor.finish()
}

@MainActor @Test func aRefreshedPageKeepsItsTargetAndAnotherKindOfViewStartsOver() async throws {
  let monitor = try await Monitor(
    #"{"body":"COUNT","items":[{"id":"a","title":"A"},{"id":"b","title":"B"}],"refreshAfterMs":1000}"#,
    manifest: searchable)
  await monitor.open()
  let navigator = monitor.navigator
  let turn = navigator.pageTurn
  navigator.move(1)
  navigator.move(1)
  #expect(navigator.selectedTarget == "b")
  #expect(await monitor.armed())
  monitor.clock.advance(.seconds(1))
  #expect(await monitor.answered(2))
  #expect(navigator.selectedTarget == "b" && navigator.pageTurn == turn)
  try monitor.answer(list("x", "y", refresh: false))
  #expect(await monitor.armed())
  monitor.clock.advance(.seconds(1))
  #expect(await monitor.answered(3))
  #expect(navigator.page == nil && navigator.pageTurn != turn && navigator.selection == nil)
  await monitor.finish()
}

/// What a refresh does to the action Return had.
struct Rebinding: Sendable, CustomTestStringConvertible {
  let testDescription: String
  let before: String
  let after: String
  /// How often ↓ is pressed before the refresh.
  var moves = 0
  /// What Return copies after the refresh; nil when it waits for a new choice.
  var copies: String?
  /// What Return copies once the user pressed ↓ after such a refresh.
  var chosen: String?
  var submits = false

  private static func view(_ content: String) -> String { #"{\#(content),"refreshAfterMs":1000}"# }
  private static func copy(_ text: String) -> String { #""actions":[{"type":"copy","text":"\#(text)"}]"# }
  private static func item(_ id: String, _ text: String) -> String {
    #"{"id":"\#(id)","title":"\#(id) COUNT",\#(copy(text))}"#
  }
  private static func rows(_ rows: String...) -> String {
    #""body":"\#(rows.map { #"<row title=\"\#($0) COUNT\" copy=\"\#($0)\"/>"# }.joined(separator: #"\n\n"#))""#
  }
  static let all: [Self] = [
    .init(
      testDescription: "an unchanged anonymous row stays bound", before: view(rows("a", "b")),
      after: view(rows("a", "b")), moves: 2, copies: "b"),
    .init(
      testDescription: "an anonymous row replaced at its position", before: view(rows("a", "b")),
      after: view(rows("new", "a", "b")), moves: 1, chosen: "a"),
    .init(
      testDescription: "a removed row does not fall through to the header",
      before: view(#""body":"COUNT","items":[\#(item("a", "a"))],\#(copy("header"))"#),
      after: view(#""body":"COUNT",\#(copy("header"))"#), moves: 1, chosen: "header"),
    .init(
      testDescription: "a removed row does not fall through to a submission",
      before: view(#""items":[\#(item("a", "a"))]"#),
      after: view(#""items":[\#(item("b", "b"))]"#), moves: 1, chosen: "b", submits: true),
    .init(
      testDescription: "an unchanged header stays bound", before: view(#""body":"COUNT",\#(copy("header"))"#),
      after: view(#""body":"COUNT",\#(copy("header"))"#), copies: "header"),
    .init(
      testDescription: "a changed header", before: view(#""body":"COUNT",\#(copy("old"))"#),
      after: view(#""body":"COUNT",\#(copy("new"))"#), chosen: "new"),
    .init(
      testDescription: "an item with another action", before: view(#""items":[\#(item("a", "old"))]"#),
      after: view(#""items":[\#(item("a", "new"))]"#), chosen: "new"),
    .init(
      testDescription: "a page item with another action",
      before: view(#""body":"COUNT","items":[\#(item("a", "old"))],\#(copy("header"))"#),
      after: view(#""body":"COUNT","items":[\#(item("a", "new"))],\#(copy("header"))"#), moves: 1,
      chosen: "new"),
    .init(
      testDescription: "a page's header gives way to a list",
      before: view(#""body":"COUNT",\#(copy("header"))"#),
      after: view(#""items":[\#(item("a", "a"))]"#), chosen: "a"),
    .init(
      testDescription: "a list's item gives way to a page",
      before: view(#""items":[\#(item("a", "a"))]"#),
      after: view(#""body":"COUNT",\#(copy("header"))"#), chosen: "header"),
    .init(
      testDescription: "an item keeps its action from a list to a page",
      before: view(#""items":[\#(item("a", "a"))]"#),
      after: view(#""body":"COUNT","items":[\#(item("a", "a"))],\#(copy("header"))"#), copies: "a"),
    .init(
      testDescription: "a list's item gives way to a form", before: view(#""items":[\#(item("a", "a"))]"#),
      after: #"{"form":{"action":"save"},"fields":[{"name":"note","type":"text","value":"x"}]}"#),
  ]
}

@MainActor @Test(arguments: Rebinding.all)
func returnStaysBoundThroughARefreshOnlyToTheSameTargetAndAction(_ rebinding: Rebinding) async throws {
  var manifest = searchable
  if rebinding.submits { manifest["mode"] = "submit" }
  let monitor = try await Monitor(rebinding.before, manifest: manifest)
  await monitor.open()
  let navigator = monitor.navigator
  func copied() -> String? {
    guard case .run(let action, _)? = monitor.surface.effects.last, case .copy(let text, _) = action.kind
    else { return nil }
    return text
  }
  for _ in 0..<rebinding.moves { navigator.move(1) }
  #expect(await monitor.armed() && navigator.presentation.returnLabel != nil)
  try monitor.answer(rebinding.after)
  monitor.clock.advance(.seconds(1))
  #expect(await monitor.answered(2))

  #expect((navigator.presentation.returnLabel != nil) == (rebinding.copies != nil))
  navigator.run()
  await navigator.settled()
  #expect(copied() == rebinding.copies && monitor.actions == 0 && !navigator.inDetail)
  if let chosen = rebinding.chosen {
    navigator.move(1)
    #expect(monitor.surface.presentation.returnLabel != nil)
    navigator.run()
    #expect(copied() == chosen)
  }
  await monitor.finish()
}

@MainActor @Test func aHeldReturnStaysHeldThroughRefreshesUntilTheUserActs() async throws {
  func header(_ text: String?) -> String {
    let actions = text.map { #","actions":[{"type":"copy","text":"\#($0)"}]"# } ?? ""
    return #"{"body":"COUNT","refreshAfterMs":1000\#(actions)}"#
  }
  let monitor = try await Monitor(header("a"), manifest: searchable)
  await monitor.open()
  let navigator = monitor.navigator
  // The action goes away and another one, then the first one, appears in its place.
  for (index, text) in [nil, "b", "a"].enumerated() {
    try monitor.answer(header(text))
    #expect(await monitor.armed())
    monitor.clock.advance(.seconds(1))
    #expect(await monitor.answered(index + 2))
    #expect(navigator.returnPlan() == .refuse && navigator.presentation.returnLabel == nil)
    navigator.run()
    #expect(monitor.surface.effects.isEmpty)
  }
  // Typing starts over, and so does the view it brings.
  navigator.editInput("x")
  await navigator.settled()
  #expect(navigator.returnPlan() == .run && navigator.returnAction == .copy("a"))
  await monitor.finish()
}

@MainActor @Test func liveContentKeepsANamedRowsDetailBoundButNotAnAnonymousOnes() async throws {
  for (name, bound) in [(#" id=\"cpu\""#, true), ("", false)] {
    let monitor = try await Monitor(
      #"{"body":"<row\#(name) title=\"CPU\">Load COUNT</row>","refreshAfterMs":1000}"#, manifest: searchable)
    await monitor.open()
    let navigator = monitor.navigator
    navigator.move(1)
    #expect(navigator.selected?.row.title == "CPU")
    #expect(await monitor.armed())
    monitor.clock.advance(.seconds(1))
    #expect(await monitor.answered(2))
    navigator.run()
    #expect(navigator.inDetail == bound)
    await monitor.finish()
  }
}

@MainActor @Test func aFormThatReplacesARefreshedViewIsSentOnlyAfterTheUserActsInIt() async throws {
  let monitor = try await Monitor(list("a"), manifest: searchable)
  await monitor.open()
  let navigator = monitor.navigator
  #expect(await monitor.armed())
  try monitor.answer(#"{"form":{"action":"save"},"fields":[{"name":"note","type":"text","value":"x"}]}"#)
  monitor.clock.advance(.seconds(1))
  #expect(await monitor.answered(2))
  #expect(navigator.focusedPageField == "note" && navigator.presentation.returnLabel == nil)
  navigator.run()
  await navigator.settled()
  #expect(monitor.actions == 0 && navigator.focusedPageField == "note")
  navigator.editPageText("note", to: "y", turn: navigator.pageTurn)
  #expect(monitor.surface.presentation.returnLabel != nil)
  navigator.run()
  await navigator.settled()
  #expect(monitor.actions == 1 && monitor.log.last?.fields["note"] == "y")
  await monitor.finish()
}

@MainActor @Test func aFailedRefreshDoesNotLeaveReturnOnTheSubmission() async throws {
  var manifest = searchable
  manifest["mode"] = "submit"
  let monitor = try await Monitor(list("a"), manifest: manifest)
  await monitor.open()
  let navigator = monitor.navigator
  navigator.move(1)
  #expect(navigator.selected?.row.id == "a")
  #expect(await monitor.armed())
  try monitor.set("fail", true)
  monitor.clock.advance(.seconds(1))
  #expect(await monitor.answered(2))
  navigator.run()
  await navigator.settled()
  #expect(monitor.actions == 0 && navigator.presentation.returnLabel == nil)
  try monitor.set("fail", false)
  navigator.move(1)
  navigator.run()
  await navigator.settled()
  #expect(monitor.actions == 1 && navigator.command?.problem == nil)
  await monitor.finish()
}

enum Cover: CaseIterable { case actions, detail, question, draft, field, submit, hidden }

@MainActor @Test(arguments: Cover.allCases)
func aCoveredOrEditedViewWaitsAndReadsOnceWhenFree(cover: Cover) async throws {
  let monitor = try await Monitor(
    #"""
    {"body":"COUNT","refreshAfterMs":1000,"actions":[{"type":"run","action":"start"},{"type":"copy","text":"x"}],
     "items":[{"id":"a","title":"A","detail":"More"}],
     "fields":[{"name":"note","type":"text","value":"old"}]}
    """#,
    manifest: cover == .submit
      ? ["mode": "submit", "fields": [["name": "query", "type": "text", "label": "Query"]]] : ["fields": []])
  await monitor.open()
  let navigator = monitor.navigator
  func begin() {
    switch cover {
    case .actions: navigator.toggleActions()
    case .detail: navigator.openDetail("More", action: nil, from: nil)
    case .question, .hidden: navigator.askAgent()
    case .draft, .submit: navigator.editInput("why")
    case .field: navigator.focusPageText("note", turn: navigator.pageTurn)
    }
  }
  func end() {
    switch cover {
    case .draft, .submit: navigator.editInput("")
    case .hidden:
      // The question outlives hiding the panel, and the view stays under it.
      #expect(monitor.surface.shown && navigator.escape())
    default: #expect(navigator.escape())
    }
  }
  #expect(await monitor.armed())
  begin()
  if cover == .hidden {
    monitor.surface.shown = false
    navigator.dismiss()
  }
  monitor.clock.advance(.seconds(1))
  await monitor.drain()
  #expect(monitor.log.count == 1 && navigator.command?.busy == false)
  if cover == .hidden { monitor.surface.shown = true }
  end()
  // It came due meanwhile, so it needs no further delay.
  #expect(await monitor.answered(2))

  // Covered while a read runs, its answer is not applied and the read is repeated afterwards.
  #expect(await monitor.armed())
  try monitor.set("hold", true)
  monitor.clock.advance(.seconds(1))
  #expect(await eventually { monitor.log.count == 3 })
  begin()
  try monitor.set("hold", false)
  #expect(await monitor.answered(3))
  #expect(navigator.command?.body == "2" && monitor.clock.sleeping == 0)
  end()
  #expect(await monitor.answered(4))
  #expect(navigator.command?.body == "4" && monitor.actions == 0)
  await monitor.finish()
}

@MainActor @Test func anActionTakesOverARunningRefreshAndIsNeverCancelledByOne() async throws {
  let monitor = try await Monitor(
    #"{"body":"Reading COUNT","refreshAfterMs":1000,"actions":[{"type":"run","action":"start"}]}"#)
  try monitor.answer(#"{"body":"Started","refreshAfterMs":1000}"#, to: "action")
  await monitor.open()
  let navigator = monitor.navigator
  #expect(await monitor.armed())
  try monitor.set("hold", true)
  monitor.clock.advance(.seconds(1))
  #expect(await eventually { monitor.log.count == 2 })
  // The action does not wait for the refresh.
  navigator.run(navigator.viewActions.first, fromView: true)
  #expect(navigator.command?.runningAction == "start")
  #expect(await eventually { monitor.log.count == 3 })
  monitor.clock.advance(.seconds(60))
  await monitor.drain()
  #expect(navigator.command?.runningAction == "start" && monitor.log.count == 3)
  try monitor.set("hold", false)
  await navigator.settled()
  #expect(navigator.body == "Started" && monitor.actions == 1)
  #expect(await monitor.armed())
  monitor.clock.advance(.seconds(1))
  #expect(await monitor.answered(4))
  #expect(navigator.body == "Reading 4" && monitor.actions == 1)
  await monitor.finish()
}

@MainActor @Test func anActionChosenInTheActionPanelGoesBeforeAReadThatCameDue() async throws {
  let monitor = try await Monitor(
    #"{"body":"COUNT","refreshAfterMs":1000,"actions":[{"type":"run","action":"start"},{"type":"copy","text":"x"}]}"#
  )
  await monitor.open()
  #expect(await monitor.armed())
  monitor.navigator.toggleActions()
  monitor.clock.advance(.seconds(1))
  await monitor.drain()
  monitor.navigator.run()
  await monitor.navigator.settled()
  #expect(monitor.log.map(\.action) == [nil, "start"])
  await monitor.finish()
}

@MainActor @Test func typingReplacesARunningRefreshAndKeepsTheQuestionsContext() async throws {
  let monitor = try await Monitor(
    page, manifest: ["fields": [["name": "query", "type": "text", "label": "Query"]]])
  await monitor.open()
  let navigator = monitor.navigator
  #expect(await monitor.armed())
  try monitor.set("hold", true)
  monitor.clock.advance(.seconds(1))
  #expect(await eventually { monitor.log.count == 2 })
  navigator.editInput("ber")
  #expect(await eventually { monitor.log.count == 3 })
  try monitor.set("hold", false)
  await navigator.settled()
  #expect(navigator.body == "Reading 3")
  #expect(await monitor.armed())
  monitor.clock.advance(.seconds(1))
  #expect(await monitor.answered(4))
  #expect(monitor.log.last?.fields == ["query": "ber"] && monitor.log.last?.event == .view)
  // Refreshing what typing showed leaves the view the question is about.
  #expect(navigator.command?.context?.view.body == "Reading 1" && navigator.body == "Reading 4")
  await monitor.finish()
}

@MainActor @Test func leavingEndsTheTimerAndComingBackStartsOne() async throws {
  let monitor = try await Monitor(page)
  let navigator = monitor.navigator
  await monitor.open()
  #expect(await monitor.armed())
  #expect(navigator.escape())
  await navigator.settled()
  #expect(navigator.command == nil)
  #expect(await eventually { monitor.clock.sleeping == 0 })
  await monitor.open()
  #expect(await monitor.armed())
  monitor.surface.shown = false
  navigator.dismiss()
  #expect(await eventually { monitor.clock.sleeping == 0 })
  monitor.clock.advance(.seconds(60))
  await monitor.drain()
  await navigator.settled()
  #expect(monitor.log.count == 2)
  monitor.surface.shown = true
  await monitor.open()
  #expect(await monitor.armed())
  monitor.clock.advance(.seconds(1))
  #expect(await monitor.answered(4))
  #expect(await monitor.armed())
  navigator.finish()
  #expect(await eventually { monitor.clock.sleeping == 0 })
  await monitor.finish()
}

@MainActor @Test func hidingStopsARunningRefresh() async throws {
  let monitor = try await Monitor(page)
  await monitor.open()
  #expect(await monitor.armed())
  try monitor.set("hold", true)
  monitor.clock.advance(.seconds(1))
  #expect(await eventually { monitor.log.count == 2 })
  monitor.surface.shown = false
  monitor.navigator.dismiss()
  try monitor.set("hold", false)
  await monitor.navigator.settled()
  await monitor.drain()
  #expect(monitor.navigator.command == nil && monitor.log.count == 2 && monitor.clock.sleeping == 0)
  await monitor.finish()
}

@MainActor @Test func aPushedScreenPausesItsParentAndACalledOffPushResumesIt() async throws {
  let monitor = try await Monitor(
    #"""
    {"items":[{"id":"go","title":"Go COUNT","actions":[{"type":"run","extension":"child","push":true}]}],
     "refreshAfterMs":1000}
    """#, manifest: searchable)
  let child = try extensionFolder(
    monitor.root, name: "child",
    script: #"cat >/dev/null; while [ -e hold ]; do sleep 0.01; done; echo '{"body":"Child"}'"#)
  await monitor.model.extensions.reload()
  let navigator = monitor.navigator
  navigator.arrivalDeadline = .seconds(60)
  await monitor.open()
  // The push stops a running refresh. Called off, the parent asks again without waiting.
  #expect(await monitor.armed())
  try monitor.set("hold", true)
  monitor.clock.advance(.seconds(1))
  #expect(await eventually { monitor.log.count == 2 })
  let hold = child.appending(path: "hold")
  try Data().write(to: hold)
  navigator.run()
  #expect(navigator.command?.busy == false)
  try monitor.set("hold", false)
  await monitor.drain()
  #expect(monitor.log.count == 2)
  #expect(navigator.escape())
  #expect(await monitor.answered(3))
  // Once the child shows, nothing reads the parent until Escape brings it back.
  #expect(await monitor.armed())
  try FileManager.default.removeItem(at: hold)
  navigator.run()
  await navigator.settled()
  #expect(navigator.body == "Child")
  #expect(await eventually { monitor.clock.sleeping == 0 })
  monitor.clock.advance(.seconds(60))
  await monitor.drain()
  #expect(monitor.log.count == 3)
  #expect(navigator.escape())
  #expect(await monitor.answered(4))
  #expect(await monitor.armed())
  await monitor.finish()
}

@MainActor @Test func aFailedRefreshStops() async throws {
  let monitor = try await Monitor(page)
  await monitor.open()
  #expect(await monitor.armed())
  try monitor.set("fail", true)
  monitor.clock.advance(.seconds(1))
  #expect(await monitor.answered(2))
  #expect(monitor.navigator.command?.problem?.contains("No reading") == true)
  monitor.clock.advance(.seconds(60))
  await monitor.drain()
  #expect(monitor.log.count == 2 && monitor.clock.sleeping == 0)
  await monitor.finish()
}

@MainActor @Test func aRefreshWithoutItsPermissionShowsTheGateAndNeverPrompts() async throws {
  let monitor = try await Monitor(page, manifest: ["fields": [], "permissions": ["calendar"]])
  let granted = Mutex(true)
  let asked = Mutex(0)
  monitor.model.extensions.permissions = Permissions(
    status: { _ in granted.withLock { $0 } ? .granted : .askable },
    request: { _ in asked.withLock { $0 += 1 } })
  await monitor.open()
  #expect(await monitor.armed())
  granted.withLock { $0 = false }
  monitor.clock.advance(.seconds(1))
  #expect(await eventually { monitor.navigator.command?.showsPermissionGate == true })
  await monitor.navigator.settled()
  monitor.clock.advance(.seconds(60))
  await monitor.drain()
  #expect(monitor.log.count == 1 && monitor.clock.sleeping == 0 && asked.withLock { $0 } == 0)
  await monitor.finish()
}

@MainActor @Test func anItemsCommandRefreshesItsProgramsViewInsteadOfTheList() async throws {
  let monitor = try await Monitor(
    page,
    manifest: [
      "fields": [], "mode": "items",
      "items": [["id": "cpu", "title": "CPU", "actions": [["type": "run", "action": "cpu"]]]],
    ])
  await monitor.open()
  #expect(monitor.log.isEmpty && monitor.clock.sleeping == 0)
  monitor.navigator.run()
  await monitor.navigator.settled()
  #expect(monitor.navigator.body == "Reading 1")
  #expect(await monitor.armed())
  monitor.clock.advance(.seconds(1))
  #expect(await monitor.answered(2))
  #expect(monitor.navigator.body == "Reading 2" && monitor.log.map(\.event) == [.action, .view])
  await monitor.finish()
}

@MainActor @Test func rootMatchesAndFormsNeverRefresh() async throws {
  let monitor = try await Monitor(list("a"), manifest: ["fields": [], "match": "^load$"])
  monitor.navigator.input = "load"
  await monitor.navigator.settled()
  #expect(monitor.navigator.results.contains { $0.row.title == "a 1" })
  #expect(monitor.clock.delays.isEmpty)
  try monitor.answer(
    #"{"form":{"action":"save"},"fields":[{"name":"name","type":"text"}],"refreshAfterMs":1000}"#)
  await monitor.open()
  #expect(monitor.navigator.hidesSearch && monitor.clock.delays.isEmpty)
  await monitor.finish()
}

@MainActor @Test func aHeadlessRequestReturnsOneSnapshot() async throws {
  let monitor = try await Monitor(page)
  let command = try #require(monitor.model.extensions.commands["extension:monitor"])
  let (status, reply) = try await Headless.extensionReply(
    command, request: ProviderRequest(input: "", fields: [:]), host: monitor.model.extensions)
  let view = try #require(reply as? ProviderView)
  #expect(status == 0 && view.body == "Reading 1" && view.refreshAfterMs == 1000)
  #expect(monitor.log.count == 1 && monitor.clock.delays.isEmpty)
  await monitor.finish()
}

@MainActor @Test func theLiveProgressExampleStartsOnlyOnItsActionAndStopsWhenDone() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  try ExtensionHost.installFiles(in: root)
  let folder = root.appending(path: "examples/live-progress")
  let manifest = try JSONDecoder().decode(
    ExtensionManifest.self, from: Data(contentsOf: folder.appending(path: "wicket.json")))
  let command = ExtensionCommand(id: "extension:live-progress", folder: folder, manifest: manifest)
  let runner = ExtensionRunner(dataDirectory: root.appending(path: "data"))
  func run(_ action: String? = nil) async throws -> ProviderView {
    try #require(
      try await runner.run(command, request: ProviderRequest(input: "", fields: [:], action: action)))
  }
  let idle = try await run()
  #expect(idle.refreshAfterMs == nil && idle.actions.count == 1)
  let started = try await run("start")
  #expect(started.refreshAfterMs == 1000 && started.body?.contains("<progress") == true)
  #expect(started.warnings.isEmpty && Page(body: started.body ?? "").warnings.isEmpty)
  #expect(try await run().refreshAfterMs == 1000)
  let state = runner.dataDirectory(for: command.id).appending(path: "started")
  try Data("1".utf8).write(to: state)
  let finished = try await run()
  #expect(finished.refreshAfterMs == nil && finished.body == "# Finished")
  await #expect(throws: ExtensionFailure.self) { try await run("other") }
}

@MainActor @Test func aRefreshCannotChangeTheSelectedGridFiltersAction() async throws {
  func view(_ action: String) -> String {
    #"{"layout":"grid","refreshAfterMs":1000,"fields":[{"name":"group","type":"choice","options":["A","B"],"value":"A","action":"\#(action)"}],"items":[{"id":"a","title":"A","icon":"🔴"}]}"#
  }
  let monitor = try await Monitor(view("first"), manifest: searchable)
  await monitor.open()
  let nav = monitor.navigator
  nav.move(-1)
  try #require(nav.selected?.row.id == nav.collectionChoice?.id && nav.returnAction != nil)
  try monitor.answer(view("second"))
  #expect(await monitor.armed())
  monitor.clock.advance(.seconds(1))
  #expect(await monitor.answered(2))
  #expect(nav.returnPlan() == .refuse)
  nav.run()
  await nav.settled()
  #expect(monitor.actions == 0)
  await monitor.finish()
}

@MainActor @Test func aFilledRootCommandSubmitsOnceAndItsActivityLivesOnlyAtHome() async throws {
  let active =
    #"{"home":true,"refreshAfterMs":1000,"items":[{"id":"stop","title":"Awake COUNT","actions":[{"type":"run","action":"stop","title":"Turn Off"}]}]}"#
  let idle = #"{"home":true,"items":[]}"#
  let monitor = try await Monitor(
    active,
    manifest: [
      "match": #"\A\z"#, "submitFields": true, "keyword": "caff",
      "fields": [
        ["name": "hours", "description": "Hours", "type": "text"],
        ["name": "minutes", "description": "Minutes", "type": "number"],
        ["name": "seconds", "description": "Seconds", "type": "number"],
      ],
    ])
  let nav = monitor.navigator
  // Discovery can check the empty home before typing begins. Let that read finish first.
  await nav.settled()
  let opening = monitor.log
  #expect(opening.allSatisfy { $0.event == .match && $0.input.isEmpty })
  nav.input = "caff"
  await nav.settled()
  #expect(nav.moveFocus(1))
  nav.setField("hours", to: "1")
  #expect(monitor.log == opening)
  nav.run()
  await nav.settled()
  let submission = monitor.log.first(where: \.isAction)
  #expect(submission?.action == "submit" && submission?.fields == ["hours": "1"])
  #expect(monitor.actions == 1 && nav.command == nil && nav.input.isEmpty)
  #expect(nav.results.first?.row.id == "stop" && nav.selected?.row.id == "stop")
  #expect(await monitor.armed())
  nav.input = "ca"
  await nav.settled()
  #expect(monitor.clock.sleeping == 0 && !nav.results.contains { $0.row.id == "stop" })
  nav.input = ""
  await nav.settled()
  #expect(await monitor.armed())
  let before = nav.selected?.row.title
  monitor.clock.advance(.seconds(1))
  #expect(await eventually { nav.selected?.row.title != before && monitor.clock.sleeping == 1 })
  #expect(nav.selected?.row.id == "stop" && monitor.actions == 1)
  try monitor.answer(idle)
  nav.run()
  await nav.settled()
  #expect(monitor.log.filter(\.isAction).map(\.action) == ["submit", "stop"])
  #expect(nav.command == nil && nav.selection == nil && monitor.clock.sleeping == 0)
  try monitor.answer(active)
  nav.input = "caff"
  await nav.settled()
  nav.input = ""
  await nav.settled()
  #expect(await monitor.armed())
  try monitor.answer(idle)
  monitor.clock.advance(.seconds(1))
  #expect(await eventually { !nav.results.contains { $0.row.id == "stop" } })
  #expect(nav.selection == nil && monitor.actions == 2)
  await monitor.finish()
}
