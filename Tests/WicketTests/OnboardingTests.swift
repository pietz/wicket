import Foundation
import Testing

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
  // The footer's Done works even when Return is bound to a selected row.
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

@MainActor @Test func onboardingInstallsTheFinalChoicesOnDone() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = root.appending(path: "config")
  let index = root.appending(path: "extensions.json")
  let calculator = try extensionFolder(root, name: "calculator")
  let units = try extensionFolder(root, name: "units")
  let events = try extensionFolder(root, name: "calendar", fields: ["permissions": ["calendar"]])
  let windows = try extensionFolder(root, name: "window", fields: ["permissions": ["accessibility"]])
  try writeCatalog([events, windows, calculator, units], to: index)
  let model = setupModel(in: folder)
  let nav = model.navigator
  let surface = RecordingSurface()
  nav.surface = surface
  model.extensions.permissions = Permissions(
    status: { $0 == .calendar ? .askable : .denied },
    request: { _ in Issue.record("Setup requested a permission") },
    prepareAccessibility: { Issue.record("Setup prepared Accessibility") })
  model.settingsCommand.catalog = try Catalog(folder: folder, index: index)

  model.reopen()
  #expect(surface.presentation.footerSteps?.total == 2)
  #expect(surface.presentation.returnLabel == "Next")
  nav.runRow(try #require(nav.results.first { $0.row.id == "#row:codex" }))
  #expect(model.configuration.agent.agent == .codex)
  #expect(nav.viewTitle == nil && nav.results.contains { $0.row.title == "brew install --cask codex" })
  let tiles = try #require(
    nav.page?.blocks.compactMap { block -> [PageBlock]? in
      if case .columns(let tiles, _) = block { return tiles }
      return nil
    }.first)
  let agents = tiles.compactMap { block -> PageItem? in
    if case .tile(let item) = block { return item }
    return nil
  }
  #expect(agents.map(\.chosen) == [false, true])
  #expect(agents.allSatisfy { $0.iconImage?.isValid == true })
  #expect(agents.last?.subtitle == "Not installed")
  try #require(await eventually { model.store.signIn[.claude] == .signedIn })
  nav.runRow(try #require(nav.results.first { $0.row.id == "#row:claude" }))
  #expect(model.configuration.agent.agent == .claude && nav.viewTitle == nil)
  #expect(!nav.results.contains { $0.row.id == "#row:agent-command" })
  nav.run(try #require(surface.presentation.footerSteps?.next), fromView: true)

  #expect(nav.viewTitle == "Extensions")
  #expect(nav.selectedTarget == nil)
  #expect(surface.presentation.footerSteps?.current == 2)
  #expect(nav.results.map(\.row.title) == ["calculator", "units", "calendar", "window"])
  #expect(nav.page?.fields["setting-calculator"]?.value == "true")
  for entry in ["calendar", "window"] {
    nav.runRow(try #require(nav.results.first { $0.row.id == "#field:setting-" + entry }))
  }
  #expect(nav.escape() && nav.viewTitle == nil)
  nav.run(try #require(surface.presentation.footerSteps?.next), fromView: true)
  #expect(nav.viewTitle == "Extensions" && nav.selectedTarget == nil)
  #expect(nav.page?.fields["setting-calendar"]?.value == "true")
  #expect(nav.page?.fields["setting-window"]?.value == "true")
  nav.runRow(try #require(nav.results.first { $0.row.id == "#field:setting-units" }))
  #expect(surface.presentation.footerSteps?.total == 2)
  #expect(surface.presentation.footerSteps?.next.label == "Done")
  #expect(Catalog.installs(in: folder).isEmpty)
  nav.run(try #require(surface.presentation.footerSteps?.next), fromView: true)
  #expect(nav.visibleCommand == nil && model.configuration.onboarded == true)
  #expect(!model.configuration.voice.listenOnOpen && surface.effects.isEmpty)

  let expected: Set<String> = ["calculator", "calendar", "window"]
  #expect(
    await eventually(within: .seconds(5)) {
      Set(Catalog.installs(in: folder).keys) == expected
        && expected.allSatisfy { model.extensions.locations["extension:" + $0]?.install != nil }
        && model.settingsCommand.installing.isEmpty
    })

  // Running setup again starts from what is on now and applies a switch turned off.
  nav.go(OnboardingCommand.start)
  nav.run()
  #expect(nav.viewTitle == "Extensions")
  #expect(nav.page?.fields["setting-units"]?.value == "false")
  #expect(nav.page?.fields["setting-calendar"]?.value == "true")
  nav.runRow(try #require(nav.results.first { $0.row.id == "#field:setting-calendar" }))
  nav.run(try #require(surface.presentation.footerSteps?.next), fromView: true)
  #expect(nav.visibleCommand == nil)
  #expect(!model.configuration.isEnabled("extension:calendar", extensions: model.extensions.ids))
  #expect(model.configuration.isEnabled("extension:calculator", extensions: model.extensions.ids))
  #expect(model.extensions.locations["extension:units"] == nil)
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
  // The tallest Welcome (offline, with the agent's command) stays a compact panel.
  #expect(panel.frame.height <= 510, "\(panel.frame.height)")
  nav.run(try #require(controller.presentation.footerSteps?.next), fromView: true)
  #expect(nav.visibleCommand == nil && model.configuration.onboarded == true)
  #expect(Catalog.installs(in: folder).isEmpty)
  await model.finish()
}
