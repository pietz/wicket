import AppKit
import Foundation
import Testing
import os

@testable import WicketApp

@MainActor func setupModel(in folder: URL) -> LauncherModel {
  let model = LauncherModel(
    history: UsageHistory(url: folder.appending(path: "usage.json")), folder: folder, offersSetup: true)
  model.settingsCommand.agentInstalled = { $0 == .claude }
  model.store.checkSignIn = { $0 == .claude ? .signedIn : .unknown }
  model.store.start(watching: false, installed: model.settingsCommand.agentInstalled)
  return model
}

@MainActor @Test func onboardingStartsForFreshConfigurationAndCanBeRunAgain() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  // A headless command can initialize the file before the app ever shows it.
  let file = folder.appending(path: "config.json")
  try ConfigurationFile(url: file).initializeIfNeeded { .claude }
  let model = setupModel(in: folder)
  let surface = RecordingSurface()
  let nav = model.navigator
  nav.surface = surface
  #expect(!model.configuration.voice.listenOnOpen)
  #expect(model.configuration.onboarded == false)
  model.reopen()
  #expect(surface.presentation.hidesSearch)
  #expect(surface.presentation.selectedTarget == nil)
  #expect(surface.presentation.footerSteps?.current == 1)
  #expect(surface.presentation.returnLabel == "Done")
  #expect(nav.escape() == false)
  nav.dismiss()
  model.reopen()
  #expect(nav.selectedTarget == nil)
  nav.move(1)
  #expect(nav.selectedTarget == "#row:shortcut")
  nav.run()
  #expect(
    surface.effects.last == .run(.init(.hotkey(nil, record: true), title: "Record"), from: nav.selected))
  // The footer's Next works even when Return is bound to a selected row.
  nav.run(try #require(surface.presentation.footerSteps?.next), fromView: true)
  #expect(nav.visibleCommand == nil)
  #expect(try Configuration.load(at: file).onboarded == true)
  model.reopen()
  #expect(nav.visibleCommand == nil)

  nav.go(SettingsCommand.address(""))
  nav.runRow(try #require(nav.results.first { $0.row.title == "Run Setup Again" }))
  #expect(nav.visibleCommand?.id == "onboarding" && nav.viewTitle == nil)
  await model.finish()

  try Data("{}".utf8).write(to: file)
  let existing = setupModel(in: folder)
  existing.reopen()
  #expect(existing.navigator.visibleCommand == nil)
  #expect(existing.configuration.voice.listenOnOpen)
  await existing.finish()
}

@MainActor
@Test(
  arguments: [
    (nil, nil, false),
    (.granted, .granted, false),
    (nil, .denied, false),
    (.askable, nil, true),
    (.askable, nil, false),
    (.askable, .denied, true),
  ] as [(Permission.Status?, Permission.Status?, Bool)])
func onboardingInstallsOnlyWhenAdvancingAndChecksPermissions(
  calendar: Permission.Status?, accessibility: Permission.Status?, allowDialog: Bool
) async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = root.appending(path: "config")
  let index = root.appending(path: "extensions.json")
  let calculator = try extensionFolder(root, name: "calculator")
  let events = try extensionFolder(root, name: "calendar", fields: ["permissions": ["calendar"]])
  let windows = try extensionFolder(root, name: "window", fields: ["permissions": ["accessibility"]])
  try writeCatalog([events, windows, calculator], to: index)
  let model = setupModel(in: folder)
  let nav = model.navigator
  let status = OSAllocatedUnfairLock(initialState: [
    Permission.calendar: calendar ?? .denied, .accessibility: accessibility ?? .denied,
  ])
  var requests: [Permission] = []
  var prepared = 0
  model.extensions.permissions = Permissions(
    status: { permission in status.withLock { $0[permission] ?? .denied } },
    request: { permission in
      requests.append(permission)
      status.withLock { $0[permission] = allowDialog ? .granted : .denied }
    },
    prepareAccessibility: { prepared += 1 })
  var opened: [URL] = []
  let controller = PaletteController(
    model: model, drawsGlass: false, panel: FrontRecordingPanel(),
    openURL: { url in
      if url == Permission.accessibility.pane { #expect(prepared == 1) }
      opened.append(url)
      return true
    })
  model.settingsCommand.catalog = try Catalog(folder: folder, index: index)

  controller.show(orderFront: false, listen: false)
  let notReady = try #require(nav.results.first { $0.row.id == "#row:codex" })
  nav.runRow(notReady)
  #expect(model.configuration.agent.agent == .codex)
  #expect(nav.viewTitle == nil && nav.results.contains { $0.row.title == "brew install --cask codex" })
  try #require(await eventually { model.store.signIn[.claude] == .signedIn })
  nav.runRow(try #require(nav.results.first { $0.row.id == "#row:claude" }))
  #expect(model.configuration.agent.agent == .claude && nav.viewTitle == nil)
  #expect(!nav.results.contains { $0.row.id == "#row:agent-command" })
  nav.run(try #require(controller.presentation.footerSteps?.next), fromView: true)

  #expect(nav.viewTitle == "Extensions")
  #expect(nav.selectedTarget == nil)
  #expect(controller.presentation.footerSteps?.current == 2)
  #expect(controller.presentation.footerSteps?.total == 2)
  #expect(controller.presentation.returnLabel == "Done")
  #expect(nav.results.map(\.row.title) == ["calculator", "calendar", "window"])
  #expect(nav.page?.fields["setting-calculator"]?.value == "true")
  var expected: Set<String> = ["calculator"]
  var pending: [Permission] = []
  for (permission, state, entry) in [
    (Permission.accessibility, accessibility, "window"), (.calendar, calendar, "calendar"),
  ] {
    guard let state else { continue }
    nav.runRow(try #require(nav.results.first { $0.row.id == "#field:setting-" + entry }))
    expected.insert(entry)
    if state != .granted { pending.append(permission) }
  }
  #expect(controller.presentation.footerSteps?.total == (pending.isEmpty ? 2 : 3))
  #expect(controller.presentation.footerSteps?.next.label == (pending.isEmpty ? "Done" : "Next"))
  #expect(Catalog.installs(in: folder).isEmpty)
  nav.run(try #require(controller.presentation.footerSteps?.next), fromView: true)
  #expect(requests.isEmpty && opened.isEmpty && prepared == 0)
  if !pending.isEmpty {
    #expect(nav.viewTitle == "Permissions")
    #expect(controller.presentation.footerSteps?.current == 3)
    #expect(controller.presentation.footerSteps?.total == 3)
    #expect(nav.selectedTarget == nil)
    if calendar == .askable {
      let turn = nav.pageTurn
      let row = try #require(nav.results.first { $0.row.title == "Calendar" })
      nav.runRow(row)
      nav.runRow(row)
      controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
      #expect(controller.isShown && nav.viewTitle == "Permissions")
      await nav.settled()
      #expect(requests == [.calendar] && opened.isEmpty)
      #expect(controller.isShown && nav.viewTitle == "Permissions" && nav.pageTurn == turn)
      #expect(
        nav.page?.blocks.flatMap(\.rows).first { $0.title == "Calendar" }?.value
          == (allowDialog ? "Allowed" : "Open Settings…"))
    }
    for permission in pending {
      let row = try #require(nav.results.first { $0.row.title == permission.title })
      if !(permission == .calendar && allowDialog) {
        nav.runRow(row)
        #expect(!controller.isShown && opened.last == permission.pane)
        status.withLock { $0[permission] = .granted }
        controller.applicationBecameActive()
        #expect(controller.isShown && nav.viewTitle == "Permissions")
      }
      #expect(nav.results.first { $0.row.id == row.row.id }?.row.actions.isEmpty == true)
      #expect(nav.page?.blocks.flatMap(\.rows).first { $0.title == permission.title }?.value == "Allowed")
    }
    #expect(requests == (calendar == .askable ? [.calendar] : []))
    #expect(opened == pending.filter { $0 != .calendar || !allowDialog }.map(\.pane))
    #expect(prepared == (accessibility == .denied ? 1 : 0))
    #expect(nav.page?.fields["voice"]?.value == "false")
    nav.runRow(try #require(nav.results.first { $0.row.id == "#field:voice" }))
    #expect(!model.configuration.voice.listenOnOpen && controller.input.voice == nil)
    #expect(nav.escape() && nav.viewTitle == "Extensions")
    #expect(controller.presentation.footerSteps?.next.label == "Done")
    nav.run()
  }
  #expect(nav.visibleCommand == nil)
  #expect(model.configuration.voice.listenOnOpen == !pending.isEmpty)
  #expect(controller.input.voice == nil)
  #expect(
    await eventually(within: .seconds(5)) {
      Set(Catalog.installs(in: folder).keys) == expected
        && expected.allSatisfy { model.extensions.locations["extension:" + $0]?.install != nil }
    })
  #expect(model.configuration.onboarded == true)
  await model.finish()
}

@MainActor @Test func onboardingSkipsRemoteCatalogWhileOffline() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let index = folder.appending(path: "extensions.json")
  let manifest =
    ["name": "Calculator", "items": [["id": "add", "title": "Add", "actions": []]]] as [String: Any]
  try JSONSerialization.data(withJSONObject: [
    ["id": "calculator", "url": "https://example.invalid/calculator.zip", "sha256": "", "manifest": manifest]
  ]).write(to: index)
  let model = setupModel(in: folder)
  model.settingsCommand.catalog = try Catalog(folder: folder, index: index)
  model.onboarding.online = false
  let panel = CapturePanel()
  let controller = PaletteController(model: model, drawsGlass: false, panel: panel)
  let nav = model.navigator
  controller.show(orderFront: false, listen: false)
  #expect(nav.viewTitle == nil)
  #expect(controller.presentation.footerSteps?.current == 1)
  #expect(controller.presentation.footerSteps?.total == 1)
  #expect(controller.presentation.returnLabel == "Done")
  #expect(
    nav.page?.blocks.contains {
      if case .paragraph(let text) = $0 { text.plain.contains("Get Extensions") } else { false }
    } == true)
  nav.runRow(try #require(nav.results.first { $0.row.id == "#row:codex" }))
  // The four-row Extensions screen is 463 points tall at the default text size.
  #expect(panel.frame.height <= 463)
  nav.run(try #require(controller.presentation.footerSteps?.next), fromView: true)
  #expect(nav.visibleCommand == nil)
  #expect(Catalog.installs(in: folder).isEmpty)
  await model.finish()
}

@MainActor @Test func onboardingUndoesAnExtensionSwitchedOffAfterGoingBack() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = root.appending(path: "config")
  let index = root.appending(path: "extensions.json")
  let calculator = try extensionFolder(root, name: "calculator")
  let windows = try extensionFolder(root, name: "window", fields: ["permissions": ["accessibility"]])
  try writeCatalog([calculator, windows], to: index)
  let model = setupModel(in: folder)
  let nav = model.navigator
  let surface = RecordingSurface()
  nav.surface = surface
  model.extensions.permissions = Permissions(status: { _ in .denied }, request: { _ in })
  model.settingsCommand.catalog = try Catalog(folder: folder, index: index)
  model.reopen()
  nav.run()
  #expect(nav.viewTitle == "Extensions")
  nav.runRow(try #require(nav.results.first { $0.row.id == "#field:setting-window" }))
  nav.run(try #require(surface.presentation.footerSteps?.next), fromView: true)
  #expect(nav.viewTitle == "Permissions")
  #expect(
    await eventually(within: .seconds(5)) {
      model.extensions.locations["extension:window"]?.install != nil
        && model.settingsCommand.installing.isEmpty
    })
  #expect(nav.escape() && nav.viewTitle == "Extensions")
  #expect(nav.selectedTarget == nil)
  nav.runRow(try #require(nav.results.first { $0.row.id == "#field:setting-window" }))
  nav.run(try #require(surface.presentation.footerSteps?.next), fromView: true)
  #expect(nav.visibleCommand == nil)
  #expect(!model.configuration.isEnabled("extension:window", extensions: model.extensions.ids))
  #expect(model.configuration.isEnabled("extension:calculator", extensions: model.extensions.ids))
  await model.finish()
}
