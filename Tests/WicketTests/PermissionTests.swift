import AppKit
import Foundation
import Synchronization
import Testing

@testable import WicketApp

// Manifest `contract` and `permissions`, and Wicket's permission gate, with the system's permission state
// faked: no test touches TCC.

/// Stands in for macOS: Calendar can be asked for until granted, Accessibility only granted by hand.
@MainActor private final class FakePermissions {
  nonisolated private let grants = Mutex<Set<Permission>>([])
  var granted: Set<Permission> {
    get { grants.withLock { $0 } }
    set { grants.withLock { $0 = newValue } }
  }
  var asked: [Permission] = []
  var permissions: Permissions {
    Permissions(
      status: { [self] permission in
        grants.withLock { $0.contains(permission) } ? .granted : permission == .calendar ? .askable : .denied
      },
      request: { [self] in
        asked.append($0)
        if $0 == .calendar { granted.insert($0) }
      })
  }
}

/// An extension that declares `permissions` and logs each request it gets to `requests`. Window-style move items are
/// background runs, as the window commands are.
@MainActor private func gated(
  _ root: URL, _ permissions: [String], fields: [String: Any] = [:]
) async throws -> (LauncherModel, FakePermissions, RecordingSurface) {
  var manifest: [String: Any] = [
    "name": "Gated", "permissions": permissions,
    "items": [
      [
        "id": "left", "title": "Left",
        "actions": [["type": "run", "action": "left", "background": true]],
      ]
    ],
  ]
  manifest.merge(fields) { _, value in value }
  _ = try extensionFolder(
    root, name: "gated",
    script: """
      line=$(cat); echo "$line" >> "\(root.path)/requests"
      case "$line" in *'"action"'*) exit;; esac
      echo '{"items":[{"id":"ran","title":"Ran","actions":[]}]}'
      """,
    fields: manifest)
  let model = LauncherModel.testing(in: root)
  let fake = FakePermissions()
  model.extensions.permissions = fake.permissions
  model.store.start(watching: false)
  await model.extensions.reload()
  let surface = RecordingSurface()
  model.navigator.surface = surface
  return (model, fake, surface)
}
private func requests(_ root: URL) -> [ProviderRequest] {
  let log = (try? String(contentsOf: root.appending(path: "requests"), encoding: .utf8)) ?? ""
  return log.split(separator: "\n").compactMap {
    try? JSONDecoder().decode(ProviderRequest.self, from: Data($0.utf8))
  }
}

@MainActor @Test(arguments: [false, true])
func missingGrantsStayOffTheEmptyRoot(compact: Bool) async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let (model, fake, surface) = try await gated(root, ["accessibility", "calendar"], fields: ["match": "^$"])
  model.store.update {
    $0.onboarded = true
    $0.resultsOnlyWhenTyping = compact
  }
  model.reopen()
  model.navigator.refresh()
  await model.navigator.settled()

  #expect(surface.presentation.showsCard != compact)
  #expect(
    !surface.presentation.rows.isEmpty && !surface.presentation.rows.contains { $0.row.permission != nil })
  #expect(requests(root).isEmpty && fake.asked.isEmpty)
  await model.finish()
}

@MainActor @Test(arguments: [false, true], [false, true])
func anUnresolvedHotkeyShowsItsOwnProblem(compact: Bool, hasRepair: Bool) async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  if hasRepair {
    _ = try extensionFolder(root, name: "calendar", fields: ["contract": 0])
  }
  let (model, fake, surface) = try await gated(root, ["accessibility"])
  model.store.update {
    $0.onboarded = true
    $0.resultsOnlyWhenTyping = compact
  }
  model.navigator.refresh()
  await model.navigator.settled()
  surface.shown = false
  surface.showing = { arriving in
    model.reopen()
    arriving()
  }

  model.press(HotkeyTarget(target: "extension:calendar"))
  await model.navigator.settled()
  #expect(surface.shows == 1)
  #expect(surface.presentation.footerMessage == "No extension named calendar")
  #expect(surface.presentation.showsCard == (!compact || hasRepair))
  if hasRepair {
    let repair = try #require(surface.presentation.selected)
    #expect(repair.provider == "extension:calendar" && repair.row.id == "discovery-error")
  } else if compact {
    #expect(surface.presentation.pillStatus == "No extension named calendar")
  }
  #expect(!surface.presentation.rows.contains { $0.row.id.hasPrefix("permission:") })
  #expect(requests(root).isEmpty && fake.asked.isEmpty)
  await model.finish()
}

@Test func aNewerContractNeedsANewerWicketInsteadOfARepair() throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  // Keys this Wicket does not know are the newer contract's, not misspellings.
  _ = try extensionFolder(root, name: "future", fields: ["contract": 4, "widgets": ["clock"]])
  _ = try extensionFolder(root, name: "current", fields: ["contract": 3, "permissions": ["calendar"]])
  _ = try extensionFolder(root, name: "zero", fields: ["contract": 0])
  _ = try extensionFolder(root, name: "camera", fields: ["permissions": ["camera"]])
  _ = try extensionFolder(root, name: "twice", fields: ["permissions": ["calendar", "calendar"]])
  _ = try extensionFolder(
    root, name: "listonly",
    fields: ["command": NSNull(), "items": [], "permissions": ["calendar"]])
  let (commands, problems, _) = ExtensionHost.discover(root.appending(path: "extensions"))
  #expect(commands["extension:current"]?.manifest.permissions == [.calendar])
  let future = try #require(problems["extension:future"])
  #expect(
    future.detail.contains("needs a newer Wicket") && future.detail.contains("contract 3")
      && !future.detail.contains("Invalid"))
  for broken in ["zero", "camera", "twice", "listonly"] {
    #expect(problems["extension:" + broken]?.detail.contains("Invalid wicket.json") == true, "\(broken)")
  }
  #expect(problems["extension:camera"]?.detail.contains("accessibility, calendar") == true)
  // At the root it says so, and leads to Settings, where Wicket updates, rather than to the agent.
  let rows = Ranking.compose(
    query: SearchQuery(""), names: [], patterns: [:], extensions: [:],
    problems: ["extension:future": future, "extension:zero": problems["extension:zero"]!],
    usage: UsageStore()
  ).results
  let newer = try #require(rows.first { $0.provider == "extension:future" })
  #expect(newer.row.title == "extension:future needs a newer Wicket")
  #expect(newer.row.actions.map(\.kind) == [.run(Address(extensionName: "settings"))])
  #expect(rows.first { $0.provider == "extension:zero" }?.row.title == "extension:zero needs repair")
}

enum CalendarEntry: Sendable { case row, hotkey, url }

@MainActor @Test(arguments: [Permission.Status.askable, .denied, .granted])
func settingsPromptsOnlyWhenALocalExtensionTurnsOn(status: Permission.Status) async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let (model, fake, _) = try await gated(root, ["calendar"])
  let id = "extension:gated"
  let nav = model.navigator
  model.extensions.permissions.status = { _ in status }
  model.extensions.permissions.request = { fake.asked.append($0) }
  nav.go(SettingsCommand.extensionAddress(id))

  func setEnabled(_ enabled: Bool) {
    nav.changeField(.init(name: "enabled", value: String(enabled), phase: .commit), turn: nav.pageTurn)
    #expect(nav.page?.fields["enabled"]?.value == String(enabled))
    #expect(model.configuration.isEnabled(id, extensions: model.extensions.ids) == enabled)
  }

  setEnabled(false)
  await nav.settled()
  #expect(fake.asked.isEmpty)
  setEnabled(true)
  await nav.settled()
  let expected: [Permission] = status == .askable ? [.calendar] : []
  #expect(fake.asked == expected)
  setEnabled(false)
  await nav.settled()
  #expect(fake.asked == expected)

  nav.go(SettingsCommand.address("extensions"))
  let row = try #require(nav.results.first { $0.row.id == id })
  let turnOn = try #require(row.row.actions.first { $0.label == "Turn On" })
  nav.runRow(row, action: turnOn)
  await nav.settled()
  #expect(model.configuration.isEnabled(id, extensions: model.extensions.ids))
  #expect(fake.asked == expected + expected)
  nav.run(turnOn)
  await nav.settled()
  #expect(fake.asked == expected + expected)
  await model.finish()
}

@MainActor @Test func enablingCalendarGuardsFocusAndSharesTheRequestWithFirstUse() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let (model, fake, _) = try await gated(root, ["calendar"])
  let id = "extension:gated"
  try #require(model.store.change { try $0.setProvider(id, enabled: false) })
  let nav = model.navigator
  let controller = PaletteController(model: model, drawsGlass: false, panel: FrontRecordingPanel())
  let request = model.extensions.permissions.request
  let lostFocus = Notification(name: NSWindow.didResignKeyNotification)
  model.extensions.permissions.request = { [weak controller] permission in
    #expect(nav.requestingPermission && nav.page?.fields["enabled"]?.value == "true")
    controller?.windowDidResignKey(lostFocus)
    #expect(controller?.isShown == true)
    nav.go(Address(id: id))
    await Task.yield()
    #expect(nav.requestingPermission && nav.visibleCommand?.showsPermissionGate == true)
    #expect(requests(root).isEmpty)
    await request(permission)
  }
  controller.show(orderFront: false, listen: false) { nav.go(SettingsCommand.extensionAddress(id)) }
  nav.changeField(.init(name: "enabled", value: "true", phase: .commit), turn: nav.pageTurn)
  await nav.settled()

  #expect(!nav.requestingPermission && controller.isShown)
  #expect(fake.asked == [.calendar] && requests(root).map(\.event) == [.view])
  controller.windowDidResignKey(lostFocus)
  #expect(!controller.isShown)
  await model.finish()
}

@MainActor @Test(arguments: [CalendarEntry.row, .hotkey, .url])
func openingCalendarAsksAfterThePanelIsFronted(entry: CalendarEntry) async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let (model, fake, _) = try await gated(root, ["calendar"])
  let panel = FrontRecordingPanel()
  let controller = PaletteController(model: model, drawsGlass: false, panel: panel)
  let surface = RecordingSurface(wrapping: controller)
  model.navigator.surface = surface
  var fronted = false
  panel.onFront = { fronted = true }
  let requestPermission = model.extensions.permissions.request
  model.extensions.permissions.request = { [weak controller] permission in
    #expect(fronted && requests(root).isEmpty)
    #expect(controller?.presentation.command == "extension:gated")
    #expect(controller?.presentation.showsCard == true)
    #expect(controller?.presentation.rows.map(\.row.title) == ["Waiting for Calendar Access"])
    #expect(controller?.presentation.rows.first?.row.actions.isEmpty == true)
    controller?.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
    #expect(controller?.isShown == true)
    await requestPermission(permission)
  }
  model.store.update { $0.resultsOnlyWhenTyping = true }
  await model.navigator.settled()
  switch entry {
  case .row:
    controller.show(listen: false)
    model.navigator.go(Address(extensionName: "gated", input: "today"), submitted: true)
  case .hotkey: model.press(HotkeyTarget(target: "extension:gated"))
  case .url: controller.open(URL(string: "wicket://gated?input=today")!)
  }
  let visit = try #require(model.navigator.command?.visit)
  #expect(fronted)
  #expect(requests(root).isEmpty && fake.asked.isEmpty)
  await model.navigator.settled()
  #expect(controller.isShown && surface.effects == [.restoreFocus])
  #expect(fake.asked == [.calendar])
  let request = try #require(requests(root).first)
  #expect(requests(root).count == 1 && request.fields["query"] == (entry == .hotkey ? nil : "today"))
  #expect(request.event == .view)
  #expect(model.navigator.command?.visit == visit && model.navigator.results.first?.row.id == "ran")
  await model.finish()
}

@MainActor @Test func anAccessibilityHandoffReopensTheCommandWithoutSubmittingItsAction() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let (model, fake, _) = try await gated(root, ["accessibility"], fields: ["mode": "submit"])
  var prepared = 0
  var opened = 0
  model.extensions.permissions.prepareAccessibility = { prepared += 1 }
  let controller = PaletteController(
    model: model, drawsGlass: false, panel: FrontRecordingPanel(),
    openURL: { url in
      opened += 1
      #expect(url == Permission.accessibility.pane)
      #expect(prepared == opened)
      return true
    })
  let navigator = model.navigator
  controller.show(orderFront: false, listen: false) {
    navigator.go(Address(extensionName: "gated", input: "today", action: "left"), submitted: true)
  }
  await navigator.settled()
  let gate = try #require(navigator.selected)
  controller.run()
  #expect(!controller.isShown && requests(root).isEmpty)
  controller.show(orderFront: false, listen: false)
  #expect(navigator.selected?.id == gate.id && requests(root).isEmpty)

  controller.run()
  fake.granted.insert(.accessibility)
  controller.applicationBecameActive()
  await navigator.settled()
  #expect(controller.isShown && navigator.command?.id == "extension:gated")
  #expect(navigator.results.first?.row.id == "ran")
  let request = try #require(requests(root).first)
  #expect(requests(root).count == 1 && request.fields["query"] == "today" && !request.isAction)
  #expect(request.action == nil && fake.asked.isEmpty)
  #expect(prepared == 2 && opened == 2)
  await model.finish()
}

/// Refused once, Calendar can no longer be asked for inline: the row opens its pane instead.
@MainActor @Test func aRefusedCalendarOpensItsPane() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let (model, fake, _) = try await gated(root, ["calendar"])
  model.extensions.permissions.status = { _ in .denied }
  var opened: [URL] = []
  let controller = PaletteController(
    model: model, drawsGlass: false, panel: CapturePanel(),
    openURL: {
      opened.append($0)
      return true
    })
  controller.show(orderFront: false, listen: false) {
    model.navigator.go(Address(extensionName: "gated"), submitted: true)
  }
  await model.navigator.settled()
  controller.run()
  #expect(!controller.isShown && opened == [Permission.calendar.pane])
  #expect(requests(root).isEmpty && fake.asked.isEmpty)
  await model.finish()
}

/// Typing at the root never asks for a permission and never runs a program that lacks one: its pattern
/// shows nothing until the permission is there.
@MainActor @Test func aPatternMissingAPermissionRunsNothingAtTheRoot() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let (model, fake, _) = try await gated(root, ["calendar"], fields: ["match": "^agenda", "mode": "items"])
  model.navigator.editInput("agenda")
  await model.navigator.settled()
  #expect(requests(root).isEmpty && fake.asked.isEmpty)
  #expect(!model.navigator.results.contains { $0.provider == "extension:gated" && $0.row.id == "ran" })
  fake.granted = [.calendar]
  model.navigator.editInput("agenda ")
  await model.navigator.settled()
  #expect(requests(root).count == 1 && fake.asked.isEmpty)
  #expect(model.navigator.results.contains { $0.provider == "extension:gated" && $0.row.id == "ran" })
  await model.finish()
}

/// A background run from a hotkey with the panel hidden, as a window command's: without the permission it does
/// not run, and the panel opens on Wicket's row instead of nothing happening.
@MainActor @Test func aHiddenRunMissingAPermissionShowsThePanelOnWicketsRow() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let (model, _, surface) = try await gated(root, ["accessibility"])
  model.store.update { $0.resultsOnlyWhenTyping = true }
  await model.navigator.settled()
  surface.shown = false
  model.press(HotkeyTarget(target: "extension:gated", item: "left"))
  await model.navigator.settled()
  #expect(requests(root).isEmpty && surface.shows == 1 && !surface.effects.contains(.hide))
  #expect(model.navigator.command?.id == "extension:gated")
  let gate = try #require(model.navigator.results.first)
  #expect(gate.row.title == "Allow Accessibility for Wicket")
  #expect(surface.presentation.showsCard && surface.presentation.selected?.id == gate.id)
  #expect(gate.row.actions.map(\.kind) == [.open(Permission.accessibility.pane)])
  await model.finish()
}

@MainActor @Test(arguments: [false, true])
func aHiddenHotkeyShowsAnActionablePermissionOverAConversation(kept: Bool) async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let (model, _, surface) = try await gated(root, ["accessibility"])
  try await finishTurn(model, "Why?", "Because.")
  let navigator = model.navigator
  let draft = "One more question"
  navigator.editInput(draft)
  surface.showing = { arriving in
    model.reopen()
    arriving()
    model.agent.seen()
  }
  if kept {
    navigator.dismiss()
    surface.shown = false
  }

  let hotkey = HotkeyTarget(target: "extension:gated", item: "left")
  model.press(hotkey)
  await navigator.settled()
  let gate = try #require(surface.presentation.selected)
  #expect(gate.row.title == "Allow Accessibility for Wicket")
  #expect(surface.presentation.actionsTitle == "Gated" && surface.presentation.rows == [gate])
  #expect(surface.presentation.agent?.question == "Why?" && navigator.input == draft)
  #expect(surface.shows == (kept ? 1 : 0) && surface.effects.isEmpty && requests(root).isEmpty)

  #expect(navigator.escape())
  #expect(surface.presentation.actionsTitle == nil && surface.presentation.agent?.question == "Why?")
  #expect(navigator.page?.blocks.contains(.paragraph("Because.")) == true && navigator.input == draft)

  model.press(hotkey)
  navigator.run()
  await navigator.settled()
  let action = try #require(gate.row.actions.first)
  #expect(action.kind == .open(Permission.accessibility.pane))
  #expect(surface.effects == [.run(action, from: nil)] && requests(root).isEmpty)
  #expect(surface.presentation.actionsTitle == nil && surface.presentation.agent?.question == "Why?")
  #expect(navigator.input == draft)
  await model.finish()
}

@MainActor @Test func aHiddenRunAsksBeforeRunningHidden() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let (model, fake, surface) = try await gated(root, ["calendar"])
  surface.shown = false
  model.press(HotkeyTarget(target: "extension:gated", item: "left"))
  #expect(surface.isShown && surface.presentation.command == "extension:gated")
  #expect(surface.presentation.rows.first?.row.title == "Waiting for Calendar Access")
  await model.navigator.settled()
  let request = try #require(requests(root).first)
  #expect(requests(root).count == 1 && !request.isAction && request.action == nil)
  #expect(fake.asked == [.calendar] && surface.effects == [.restoreFocus])
  await model.finish()
}

@MainActor @Test(arguments: [false, true])
func aLateCalendarAnswerDoesNotReopenOrReplay(reopen: Bool) async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let (model, fake, surface) = try await gated(root, ["calendar"], fields: ["mode": "submit"])
  let nav = model.navigator
  var reopened: UUID?
  model.extensions.permissions.request = { permission in
    fake.asked.append(permission)
    let first = nav.command?.visit
    surface.shown = false
    nav.dismiss()
    if reopen {
      model.press(HotkeyTarget(target: "extension:gated", input: "later"))
      reopened = nav.command?.visit
      #expect(reopened != nil && reopened != first)
      #expect(surface.presentation.rows.map(\.row.id) == ["permission:calendar"])
    }
    fake.granted.insert(.calendar)
  }
  nav.go(Address(extensionName: "gated", input: "today", action: "left"), submitted: true)
  await nav.settled()
  #expect(surface.isShown == reopen && nav.command?.visit == reopened)
  let sent = requests(root)
  #expect(sent.map(\.searchText) == (reopen ? ["later"] : []))
  #expect(sent.allSatisfy { !$0.isAction && $0.action == nil })
  if reopen { #expect(surface.presentation.rows.map(\.row.id) == ["ran"]) }
  #expect(fake.asked == [.calendar] && surface.effects.isEmpty)
  await model.finish()
}

@MainActor @Test func submittingWithAnUndecidedGrantAsksOncePerVisit() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let (model, fake, surface) = try await gated(root, ["calendar"], fields: ["mode": "submit"])
  fake.granted = [.calendar]
  model.navigator.go(Address(extensionName: "gated"))
  await model.navigator.settled()
  fake.granted = []
  model.extensions.permissions.request = { fake.asked.append($0) }
  model.navigator.editInput("today")
  #expect(model.navigator.selected?.row.id == "submit")
  #expect(fake.asked.isEmpty)
  #expect(model.activateReturn())
  await model.navigator.settled()
  #expect(requests(root).map(\.input) == [""] && fake.asked == [.calendar])
  #expect(model.navigator.selected?.row.actions.map(\.kind) == [.open(Permission.calendar.pane)])
  model.navigator.go(Address(extensionName: "gated", input: "tomorrow"), submitted: true)
  await model.navigator.settled()
  #expect(fake.asked == [.calendar] && requests(root).map(\.input) == [""])
  #expect(surface.presentation.selected?.row.id == "permission:calendar")
  await model.finish()
}

@MainActor @Test func aPermissionPrefixedItemWaitsForSelectionInASubmitCommand() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let local = try extensionFolder(
    root, name: "submit",
    script: """
      cat > request.json
      echo '{"items":[{"id":"permission:calendar","title":"Copy result","actions":[{"type":"copy","text":"result"}]}]}'
      """,
    fields: ["mode": "submit"])
  let model = LauncherModel.testing(in: root)
  let surface = RecordingSurface()
  model.navigator.surface = surface
  await model.extensions.reload()
  model.navigator.go(Address(extensionName: "submit", input: "today"))
  await model.navigator.settled()
  #expect(model.navigator.results.first?.row.id == "permission:calendar")
  #expect(model.navigator.selected?.row.id == "submit")
  #expect(model.activateReturn())
  await model.navigator.settled()
  let request = try JSONDecoder().decode(
    ProviderRequest.self, from: Data(contentsOf: local.appending(path: "request.json")))
  #expect(request.isAction && request.fields["query"] == "today")
  #expect(surface.effects.isEmpty)
  await model.finish()
}

@MainActor @Test func grantingAccessKeepsTheItemPreparedByTab() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let (model, fake, surface) = try await gated(root, ["calendar"])
  let nav = model.navigator
  nav.editInput("left")
  await nav.settled()
  #expect(nav.selected?.row.id == "item:left" && nav.moveFocus(1))
  await nav.settled()
  #expect(fake.asked == [.calendar] && requests(root).map(\.isAction) == [false])
  nav.editInput("today")
  nav.run()
  await nav.settled()
  let sent = requests(root)
  #expect(sent.map(\.isAction) == [false, true] && sent.last?.action == "left")
  #expect(sent.last?.fields["query"] == "today" && surface.effects == [.restoreFocus, .hide])
  await model.finish()
}

/// Headless cannot ask macOS: a run held back by a missing permission is an error naming it, not the
/// gate's rows printed as if the program had answered.
@MainActor @Test func headlessRefusesARunMissingAPermission() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let (model, fake, _) = try await gated(root, ["calendar", "accessibility"])
  let host = model.extensions
  let command = try #require(host.commands["extension:gated"])
  let request = ProviderRequest(input: "")
  let directory = CommandDirectory(extensions: host, hosts: [], store: model.store)
  #expect(directory.resolveHotkey(.init(target: command.id)).resolution == .missingPermission)
  let (status, refusal) = try await Headless.extensionReply(command, request: request, host: host)
  #expect(status == 1 && requests(root).isEmpty && fake.asked.isEmpty)
  let json = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(refusal))
  #expect(json["permissions"] == .array([.string("calendar"), .string("accessibility")]))
  #expect(
    json["error"].string
      == "Gated needs Calendar and Accessibility for Wicket: open it in the panel to allow it")
  fake.granted = [.calendar, .accessibility]
  let (allowed, _) = try await Headless.extensionReply(command, request: request, host: host)
  #expect(allowed == 0 && requests(root).count == 1)
  await model.finish()
}

@MainActor @Test func panelAndHeadlessOpenStaticItemsWithDeniedProgramPermissions() async throws {
  let root = try scratch()
  defer { removeHeadlessScratch(root) }
  let (model, fake, _) = try await gated(root, ["accessibility"], fields: ["mode": "items"])
  model.navigator.go(Address(extensionName: "gated"))
  await model.navigator.settled()
  #expect(model.navigator.results.map(\.row.id) == ["left"])

  let host = model.extensions
  let command = try #require(host.commands["extension:gated"])
  let (status, reply) = try await Headless.extensionReply(command, request: .init(input: ""), host: host)
  let json = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(reply))
  #expect(status == 0 && json["items"].array.first?["id"].string == "left")
  let (cliStatus, cliReply) = try await cli(root, ["--extension", "gated"])
  #expect(cliStatus == 0 && cliReply == json)
  let directory = CommandDirectory(extensions: host, hosts: [], store: model.store)
  #expect(directory.resolveHotkey(.init(target: command.id)).resolution == .ok)
  #expect(directory.resolveHotkey(.init(target: command.id, item: "left")).resolution == .missingPermission)
  #expect(requests(root).isEmpty && fake.asked.isEmpty)
  await model.finish()
}

@MainActor @Test func anAgentDraftTakesReturnBeforeAnUnselectedPermissionGate() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let (model, permissions, _) = try await gated(root, ["calendar"], fields: ["fields": []])
  model.extensions.permissions.status = { _ in .denied }
  let agent = FakeAgent()
  model.agent.connect = { _, _, _ in agent }
  model.navigator.go(Address(id: "gated"))
  await model.navigator.settled()
  #expect(model.navigator.selected?.row.id == "permission:calendar")
  #expect(model.navigator.presentation.commandPlaceholder == "Ask about Gated…")
  let question = "Why do you need access?"
  model.navigator.editInput(question)
  #expect(model.navigator.selection == nil && model.navigator.presentation.returnAsksAgent)

  model.navigator.move(1)
  #expect(model.navigator.selected?.row.id == "permission:calendar")
  #expect(model.navigator.returnAction?.label == "Open Privacy & Security")
  model.navigator.move(-1)
  #expect(model.navigator.selection == nil && model.activateReturn())
  #expect(await eventually { agent.running })
  #expect(agent.prompts.last?.text.contains(question) == true)
  #expect(permissions.asked.isEmpty && requests(root).isEmpty)
  await model.finish()
}

@MainActor @Test func theCalendarGrantOpensAViewWithTheOriginalFields() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let (model, fake, surface) = try await gated(
    root, ["calendar"],
    fields: [
      "mode": "submit",
      "fields": [
        ["name": "query", "type": "text", "description": "Search query"],
        ["name": "days", "type": "number", "description": "Number of days"],
      ],
    ])
  model.navigator.go(
    Address(extensionName: "gated", fields: ["query": "today", "days": "7"]), submitted: true)
  await model.navigator.settled()

  #expect(fake.asked == [.calendar])
  #expect(surface.effects == [.restoreFocus])
  let request = try #require(requests(root).first)
  #expect(requests(root).count == 1 && !request.isAction)
  #expect(request.fields == ["query": "today", "days": "7"])
  await model.finish()
}
