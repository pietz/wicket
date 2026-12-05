import Foundation
import Testing

@testable import WicketApp

/// Return, Escape and pushes as the user drives them, each pinned to a bug a review found.

/// The surface is returned so it stays alive: the navigator holds it weakly.
@MainActor private func open(_ root: URL, _ id: String = "test") async -> (LauncherModel, RecordingSurface) {
  let model = LauncherModel.testing(in: root)
  await model.extensions.reload()
  let surface = RecordingSurface()
  model.navigator.surface = surface
  model.navigator.go(Address(id: id))
  await model.navigator.settled()
  return (model, surface)
}

@MainActor @Test func aSecondReturnWhileAFormSavesDoesNotSendItAgain() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = try extensionFolder(
    root,
    script: #"""
      IFS= read -r request
      printf '%s\n' "$request" >>log.jsonl
      case "$request" in
        *'"action":"save"'*) while [ ! -e release ]; do sleep 0.01; done; echo '{"body":"Saved"}' ;;
        *) printf '%s' '{"form":{"action":"save","title":"Save"},"fields":[{"name":"name","type":"text"}]}' ;;
      esac
      """#, fields: ["fields": []])
  let (model, surface) = await open(root)
  let navigator = model.navigator
  #expect(navigator.hidesSearch && navigator.focusedPageField == "name")
  navigator.editPageText("name", to: "Weekly", turn: navigator.pageTurn)
  navigator.run()
  #expect(await eventually { navigator.command?.runningSubmission == true })
  navigator.run()
  try release(root, "test")
  await navigator.settled()
  #expect(navigator.body == "Saved")
  #expect(try requests(in: folder).filter { $0.action == "save" }.map(\.fields) == [["name": "Weekly"]])
  await model.finish()
  _ = surface
}

@MainActor @Test func anArmedPromptTakesReturnBeforeTheAgent() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = try extensionFolder(
    root,
    script: #"""
      IFS= read -r request
      printf '%s\n' "$request" >>log.jsonl
      printf '%s' '{"items":[{"id":"start","title":"Start","actions":[{"type":"run","action":"start","require":["count"]}]}]}'
      """#, fields: ["fields": [["name": "count", "type": "number", "label": "Count"]]])
  let (model, surface) = await open(root)
  let navigator = model.navigator
  model.agent.connect = { _, _, _ in FakeAgent() }
  #expect(navigator.returnAsksAgent)
  navigator.runRow(try #require(navigator.results.first { $0.row.id == "start" }))
  await navigator.settled()
  #expect(navigator.submits && !navigator.returnAsksAgent)
  navigator.setField("count", to: "3")
  navigator.run()
  await navigator.settled()
  #expect(!model.agent.active)
  let last = try #require(try requests(in: folder).last)
  #expect(last.action == "start" && last.fields["count"] == "3")
  await model.finish()
  _ = surface
}

/// `a` lists two items and focuses the first; `two` pushes `b`, which answers once released when `slow`.
private func pushingParent(_ root: URL, slow: Bool = false) throws {
  _ = try extensionFolder(
    root, name: "a",
    script: #"""
      cat >/dev/null
      printf '%s' '{"focus":"item:one","items":[{"id":"one","title":"One","actions":[{"type":"copy","text":"1"}]},{"id":"two","title":"Two","actions":[{"type":"run","extension":"b","push":true}]}]}'
      """#)
  _ = try extensionFolder(
    root, name: "b",
    script: "cat >/dev/null\n" + (slow ? "while [ ! -e release ]; do sleep 0.01; done\n" : "")
      + #"echo '{"body":"Child"}'"#)
}

@MainActor @Test func escapeFromACrossExtensionPushKeepsTheParentsSelectionOverItsFocus() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  try pushingParent(root)
  let (model, surface) = await open(root, "a")
  let navigator = model.navigator
  #expect(navigator.selected?.row.id == "one")
  let two = try #require(navigator.results.first { $0.row.id == "two" })
  navigator.runRow(two)
  await navigator.settled()
  #expect(navigator.command?.id == "extension:b" && navigator.body == "Child")
  #expect(navigator.escape())
  await navigator.settled()
  #expect(navigator.command?.id == "extension:a" && navigator.selection == two.id)
  await model.finish()
  _ = surface
}

@MainActor @Test func aPushCalledOffBeforeItShowsLeavesNoStepBack() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  try pushingParent(root, slow: true)
  let (model, surface) = await open(root, "a")
  let navigator = model.navigator
  navigator.arrivalDeadline = .seconds(60)
  navigator.runRow(try #require(navigator.results.first { $0.row.id == "two" }))
  #expect(navigator.command?.id == "extension:a")
  // The first Escape calls the push off; the second leaves the parent for the root.
  #expect(navigator.escape())
  #expect(navigator.escape())
  navigator.passDeadline()
  #expect(navigator.command == nil)
  await model.finish()
  _ = surface
}

@MainActor @Test func aBackgroundRunPromptingForABlankFieldNeverPushes() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  _ = try extensionFolder(
    root, name: "a",
    script: #"""
      cat >/dev/null
      printf '%s' '{"items":[{"id":"go","title":"Go","actions":[{"type":"run","extension":"b","action":"go","background":true,"push":true,"require":["query"]}]}]}'
      """#)
  _ = try extensionFolder(
    root, name: "b", script: "cat >/dev/null\n" + #"echo '{"body":"B"}'"#,
    fields: ["fields": [["name": "query", "type": "text", "label": "Query"]]])
  let (model, surface) = await open(root, "a")
  let navigator = model.navigator
  navigator.runRow(try #require(navigator.results.first { $0.row.id == "go" }))
  await navigator.settled()
  #expect(navigator.command?.id == "extension:b" && navigator.submits)
  #expect(navigator.escape())
  await navigator.settled()
  #expect(navigator.command?.id != "extension:a")
  await model.finish()
  _ = surface
}

@MainActor @Test func aBackgroundRunAtADisabledTargetNeverPushes() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  _ = try extensionFolder(
    root, name: "a",
    script: #"""
      cat >/dev/null
      printf '%s' '{"items":[{"id":"go","title":"Go","actions":[{"type":"run","extension":"b","action":"go","background":true,"push":true,"require":["query"]}]}]}'
      """#)
  _ = try extensionFolder(
    root, name: "b", script: "cat >/dev/null\n" + #"echo '{"body":"B"}'"#,
    fields: ["fields": [["name": "query", "type": "text", "label": "Query"]]])
  let (model, surface) = await open(root, "a")
  let navigator = model.navigator
  model.store.update { $0.providers.append(.init("extension:b", enabled: false)) }
  await navigator.settled()
  navigator.runRow(try #require(navigator.results.first { $0.row.id == "go" }))
  await navigator.settled()
  #expect(navigator.command?.id == "extension:b")
  #expect(navigator.escape())
  await navigator.settled()
  #expect(navigator.command?.id != "extension:a")
  await model.finish()
  _ = surface
}

@MainActor @Test func aSavedFormFocusesWhatItsReplacementNames() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  _ = try extensionFolder(
    root,
    script: #"""
      IFS= read -r request
      case "$request" in
        *'"action":"save"'*'"name":"Reject"'*|*'"name":"Reject"'*'"action":"save"'*)
          printf '%s' '{"body":"Use a different name.","form":{"action":"save","title":"Save"},"fields":[{"name":"note","type":"text"},{"name":"name","type":"text"}]}' ;;
        *'"name":"Crash"'*) echo 'Name taken' >&2; exit 1 ;;
        *'"action":"save"'*)
          printf '%s' '{"focus":"item:new","items":[{"id":"old","title":"Old","actions":[]},{"id":"new","title":"New","actions":[]}]}' ;;
        *) printf '%s' '{"form":{"action":"save","title":"Save"},"fields":[{"name":"note","type":"text"},{"name":"name","type":"text"}]}' ;;
      esac
      """#, fields: ["fields": []])
  let (model, surface) = await open(root)
  let navigator = model.navigator
  navigator.focusPageText("name", turn: navigator.pageTurn)
  let field = try #require(navigator.selection)
  navigator.editPageText("name", to: "Reject", turn: navigator.pageTurn)
  navigator.run()
  await navigator.settled()
  // The rejection keeps the form, and the field the user was on stays selected.
  #expect(navigator.body == "Use a different name." && navigator.selection == field)
  // A failed save keeps the form and the field too.
  navigator.editPageText("name", to: "Crash", turn: navigator.pageTurn)
  navigator.run()
  await navigator.settled()
  #expect(navigator.hidesSearch && navigator.selection == field)
  navigator.focusPageText("name", turn: navigator.pageTurn)
  navigator.editPageText("name", to: "New", turn: navigator.pageTurn)
  navigator.run()
  await navigator.settled()
  #expect(!navigator.hidesSearch && navigator.selected?.row.id == "new")
  await model.finish()
  _ = surface
}

@MainActor @Test func anActionKeyOfAnotherTypeWarns() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  _ = try extensionFolder(
    root,
    script: #"""
      cat >/dev/null
      printf '%s' '{"items":[{"id":"copy","title":"Copy","actions":[{"type":"copy","text":"x","paste":true}]}]}'
      """#)
  let recorder = RuntimeRecorder()
  let model = LauncherModel(
    history: UsageHistory(url: root.appending(path: "usage.json")), folder: root, runtime: recorder)
  await model.extensions.reload()
  let surface = RecordingSurface()
  model.navigator.surface = surface
  model.navigator.go(Address(id: "test"))
  await model.navigator.settled()
  #expect(model.navigator.results.first?.row.id == "copy")
  #expect(recorder.record.extensionWarnings?["extension:test"]?.contains { $0.contains("paste") } == true)
  await model.finish()
  _ = surface
}

/// Return at the root runs the row on screen at once, a keyword with its argument too; a pattern still
/// running never holds it, and its later rows only update the list.
@MainActor @Test func returnAtTheRootRunsTheShownRowWhileAMatchIsPending() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  _ = try extensionFolder(
    root, name: "golf", fields: ["fields": [["name": "query", "type": "text", "label": "Query"]]])
  let alpha = try extensionFolder(
    root, name: "alpha",
    script: #"""
      IFS= read -r request
      printf '%s\n' "$request" >>log.jsonl
      while [ ! -e release ]; do sleep 0.01; done
      echo '{"items":[{"id":"r","title":"Alpha","actions":[{"type":"run","action":"go"}]}]}'
      """#, fields: ["match": "^go"])
  let model = LauncherModel.testing(in: root)
  model.store.update { $0.providers = [.init("extension:golf"), .init("extension:alpha")] }
  await model.extensions.reload()
  let surface = RecordingSurface()
  model.navigator.surface = surface
  let navigator = model.navigator
  navigator.input = "go"
  #expect(await eventually { navigator.selected?.provider == "extension:golf" })
  #expect(navigator.awaitsPattern)
  navigator.run()
  #expect(await eventually { navigator.command?.id == "extension:golf" })
  try release(root, "alpha")
  await navigator.settled()
  #expect(navigator.command?.id == "extension:golf" && !model.agent.active)
  #expect(try requests(in: alpha).allSatisfy { !$0.isAction })

  try FileManager.default.removeItem(at: alpha.appending(path: "release"))
  #expect(navigator.escape())
  await navigator.settled()
  navigator.input = "golf links"
  #expect(await eventually { navigator.selected?.keywordArgument?.text == "links" })
  #expect(navigator.awaitsPattern)
  navigator.run()
  #expect(await eventually { navigator.command?.id == "extension:golf" })
  #expect(navigator.input == "links")
  try release(root, "alpha")
  await navigator.settled()
  await model.finish()
  _ = surface
}

/// With results only when typing, clearing the query hides the card at once; Return before the empty
/// query's rows arrive must not run the row that was selected for the old query.
@MainActor @Test func returnOnACompactRootJustClearedRunsNothing() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  _ = try extensionFolder(
    root, name: "golf", fields: ["fields": [["name": "query", "type": "text", "label": "Query"]]])
  // A pattern matching every input holds each list, as a slow source would.
  _ = try extensionFolder(
    root, name: "alpha",
    script: #"""
      cat >/dev/null
      while [ ! -e release ]; do sleep 0.01; done
      echo '{"items":[]}'
      """#, fields: ["match": "^$|^g"])
  let model = LauncherModel.testing(in: root)
  model.store.update { $0.resultsOnlyWhenTyping = true }
  await model.extensions.reload()
  let surface = RecordingSurface()
  model.navigator.surface = surface
  let navigator = model.navigator
  navigator.input = "golf"
  #expect(await eventually { navigator.selected?.provider == "extension:golf" })
  navigator.input = ""
  #expect(!navigator.showsCard && navigator.awaitsPattern)
  navigator.run()
  try release(root, "alpha")
  await navigator.settled()
  #expect(navigator.command == nil)
  await model.finish()
  _ = surface
}
