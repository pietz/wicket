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
