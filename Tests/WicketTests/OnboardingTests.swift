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
  #expect(surface.presentation.returnLabel == "Next")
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
  #expect(nav.viewTitle == "Your agent")
  #expect(nav.selectedTarget == nil)
  nav.dismiss()
  model.reopen()
  #expect(nav.viewTitle == "Your agent")
  // The welcome hero names the screen, so it has no title of its own.
  #expect(nav.escape() && nav.visibleCommand?.id == "onboarding" && nav.viewTitle == nil)
  #expect(nav.selectedTarget == nil)
  nav.run()
  nav.move(1)
  #expect(nav.selectedTarget == "#row:claude")
  nav.run()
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

@MainActor @Test(arguments: [(false, false), (true, true), (true, false)])
func onboardingInstallsOnlyWhenAdvancingAndChecksPermissions(chooseWindows: Bool, granted: Bool) async throws
{
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = root.appending(path: "config")
  let index = root.appending(path: "extensions.json")
  let calculator = try extensionFolder(root, name: "calculator")
  let windows = try extensionFolder(root, name: "window", fields: ["permissions": ["accessibility"]])
  try writeCatalog([calculator, windows], to: index)
  let model = setupModel(in: folder)
  let surface = RecordingSurface()
  let nav = model.navigator
  nav.surface = surface
  let allowed = OSAllocatedUnfairLock(initialState: granted)
  model.extensions.permissions = Permissions(
    status: { _ in allowed.withLock { $0 } ? .granted : .denied }, request: { _ in })
  model.settingsCommand.catalog = try Catalog(folder: folder, index: index)

  model.reopen()
  nav.run()
  #expect(nav.viewTitle == "Your agent")
  nav.move(1)
  nav.move(1)
  #expect(nav.selectedTarget == "#row:codex")
  nav.run()
  #expect(model.configuration.agent.agent == .codex)
  #expect(nav.results.contains { $0.row.title == "brew install --cask codex" })
  nav.run()
  #expect(nav.viewTitle == "Extensions")
  #expect(nav.selectedTarget == nil)
  #expect(surface.presentation.footerSteps?.current == 3)
  #expect(surface.presentation.footerSteps?.total == 3)
  #expect(surface.presentation.returnLabel == "Done")
  #expect(nav.page?.fields["setting-calculator"]?.value == "true")
  #expect(nav.page?.fields["setting-window"]?.value == "false")
  #expect(Catalog.installs(in: folder).isEmpty)
  if chooseWindows {
    nav.move(1)
    nav.move(1)
    #expect(nav.selectedTarget == "#field:setting-window")
    nav.run()
    #expect(nav.page?.fields["setting-window"]?.value == "true")
    #expect(surface.presentation.footerSteps?.total == (granted ? 3 : 4))
    #expect(surface.presentation.footerSteps?.next.label == (granted ? "Done" : "Next"))
    nav.move(-1)
    nav.move(-1)
  }
  #expect(Catalog.installs(in: folder).isEmpty)
  #expect(nav.selectedTarget == nil)
  nav.run()
  if granted || !chooseWindows {
    #expect(nav.visibleCommand == nil)
    #expect(!model.configuration.voice.listenOnOpen)
  } else {
    #expect(nav.viewTitle == "Permissions")
    #expect(surface.presentation.footerSteps?.current == 4)
    #expect(surface.presentation.footerSteps?.total == 4)
    #expect(nav.results.first { $0.row.title == "Accessibility" }?.row.subtitle == "window needs this.")
    #expect(nav.selectedTarget == nil)
    let access = try #require(nav.results.first { $0.row.title == "Accessibility" })
    nav.runRow(access)
    #expect(
      surface.effects.last
        == .run(.open(Permission.accessibility.pane, title: "Open Privacy & Security"), from: access))
    nav.dismiss()
    allowed.withLock { $0 = true }
    model.reopen()
    nav.refresh()
    #expect(nav.viewTitle == "Permissions")
    #expect(nav.results.first { $0.row.id == access.row.id }?.row.actions.isEmpty == true)
    #expect(nav.page?.fields["voice"]?.value == "false")
    nav.runRow(try #require(nav.results.first { $0.row.id == "#field:voice" }))
    #expect(!model.configuration.voice.listenOnOpen)
    nav.run(try #require(surface.presentation.footerSteps?.next), fromView: true)
    #expect(nav.visibleCommand == nil)
    #expect(model.configuration.voice.listenOnOpen)
  }
  let expected: Set<String> = chooseWindows ? ["calculator", "window"] : ["calculator"]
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
  let surface = RecordingSurface()
  let nav = model.navigator
  nav.surface = surface
  model.reopen()
  nav.run()
  #expect(nav.viewTitle == "Your agent")
  #expect(surface.presentation.footerSteps?.current == 2)
  #expect(surface.presentation.footerSteps?.total == 2)
  #expect(surface.presentation.returnLabel == "Done")
  #expect(
    nav.page?.blocks.contains {
      if case .paragraph(let text) = $0 { text.plain.contains("Get Extensions") } else { false }
    } == true)
  nav.run()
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
