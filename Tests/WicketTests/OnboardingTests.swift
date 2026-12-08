import Foundation
import Testing

@testable import WicketApp

@MainActor func setupModel(in folder: URL, apps: AppSearch? = nil) -> LauncherModel {
  let model = LauncherModel(
    apps: apps, history: UsageHistory(url: folder.appending(path: "usage.json")), folder: folder)
  model.store.agentInstalled = { $0 == .claude }
  model.store.checkSignIn = { $0 == .claude ? .signedIn : .unknown }
  model.store.start(watching: false)
  return model
}

@MainActor @Test func setupLeavesRootSearchAfterOpeningAndRemainsAccessible() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  // A headless command can initialize the file before the app ever shows it.
  let file = folder.appending(path: "config.json")
  let config = ConfigurationFile(url: file)
  try config.initializeIfNeeded { .claude }
  try config.set("resultsOnlyWhenTyping", to: true)
  let model = setupModel(in: folder) { _ in
    SearchIndex([Row(id: "app", title: "Calculator", actions: [])])
  }
  let surface = RecordingSurface()
  let nav = model.navigator
  nav.surface = surface
  model.reopen()
  #expect(!model.configuration.voice.listenOnOpen)
  #expect(model.configuration.onboarded == false)
  #expect(nav.visibleCommand == nil)
  #expect(nav.showsCard && !nav.hidesSearch)
  #expect(nav.results.first?.row.title == "Set up Wicket")
  #expect(nav.selected?.row.title == "Set up Wicket")
  #expect(nav.results.first?.row.subtitle?.contains(model.configuration.hotkey.symbols) == true)

  nav.input = "settings"
  #expect(!surface.presentation.rows.contains { $0.row.title == "Set up Wicket" })
  await nav.settled()
  #expect(nav.results.first?.row.title == "Settings")
  #expect(!nav.results.contains { $0.row.title == "Set up Wicket" })
  nav.input = "setup"
  await nav.settled()
  #expect(nav.results.first?.row.title == "Setup")
  nav.input = ""
  #expect(nav.results.first?.row.title == "Set up Wicket")
  nav.run()
  #expect(nav.viewTitle == "Setup" && !surface.presentation.hidesSearch)
  #expect(try Configuration.load(at: file).onboarded == true)
  #expect(nav.escape())
  await nav.settled()
  #expect(nav.visibleCommand == nil)
  #expect(!nav.showsCard && !nav.results.contains { $0.provider == "onboarding" })

  nav.input = "setup"
  await nav.settled()
  #expect(!nav.results.contains { $0.provider == OnboardingCommand.commandID })
  nav.dismiss()
  model.reopen()
  #expect(nav.visibleCommand == nil && !nav.results.contains { $0.provider == "onboarding" })

  nav.go(SettingsCommand.address(""))
  nav.runRow(try #require(nav.results.first { $0.row.title == "Setup" }))
  #expect(nav.viewTitle == "Setup")
  #expect(nav.escape() && nav.viewTitle == "Settings")
  nav.go(try #require(Address(url: URL(string: "wicket://onboarding")!)))
  #expect(nav.viewTitle == "Setup")
  await model.finish()

  for content in ["{\"onboarded\":true}", "{}"] {
    try Data(content.utf8).write(to: file)
    let existing = setupModel(in: folder)
    existing.reopen()
    #expect(existing.navigator.visibleCommand == nil)
    #expect(!existing.navigator.results.contains { $0.provider == "onboarding" })
    #expect(existing.configuration.voice.listenOnOpen)
    // A config from before Setup existed has no `onboarded` and counts as set up.
    existing.navigator.input = "setup"
    await existing.navigator.settled()
    #expect(!existing.navigator.results.contains { $0.provider == "onboarding" })
    await existing.finish()
  }
}

@MainActor @Test func setupUsesLiveSettingsControlsAndShowsTheSelectedAgentsStatus() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let model = setupModel(in: folder)
  model.store.agentInstalled = { _ in true }
  model.store.checkSignIn = { $0 == .claude ? .signedOut : .unknown }
  let nav = model.navigator
  let surface = RecordingSurface()
  nav.surface = surface
  #expect(nav.activate(.run(Address(id: OnboardingCommand.commandID))))
  #expect(surface.presentation.commandPlaceholder == "Ask agent…")
  let turn = nav.pageTurn
  let headings = nav.page?.blocks.compactMap {
    if case .heading(_, let text) = $0 { text.plain } else { nil }
  }
  #expect(headings == ["Shortcut", "Appearance", "Agent", "Featured Extensions"])
  let shortcut = try #require(nav.results.first { $0.row.id == "#row:launcher-hotkey" })
  nav.runRow(shortcut)
  #expect(surface.effects.last == .run(.init(.hotkey(nil, record: true), title: "Record"), from: shortcut))

  nav.changeField(.init(name: "appearance", value: "dark", phase: .commit), turn: turn)
  #expect(model.configuration.appearance == .dark)
  nav.changeField(.init(name: "opacity", value: "0.4", phase: .preview), turn: turn)
  #expect(surface.presentation.surfaceStyle?.opacity == 0.4)
  #expect(model.configuration.opacity != 0.4)
  nav.changeField(.init(name: "opacity", value: "0.4", phase: .commit), turn: turn)
  #expect(surface.presentation.surfaceStyle == nil && model.configuration.opacity == 0.4)

  #expect(nav.page?.fields["agent"]?.label == "Agent harness")
  #expect(nav.page?.fields["agent"]?.definition.description == "Checking Claude Code sign-in…")
  try #require(await eventually { model.store.signIn[.claude] == .signedOut })
  #expect(
    nav.page?.fields["agent"]?.definition.description
      == "Not signed in — run claude auth login in Terminal.")
  #expect(
    nav.page?.fields["agent"]?.definition.descriptionIcon == "exclamationmark.triangle.fill"
      && nav.page?.fields["agent"]?.definition.descriptionTone == "warning")
  // Only the selected agent is checked: another one once it is selected.
  #expect(model.store.signIn[.codex] == nil)
  nav.changeField(.init(name: "agent", value: "codex", phase: .commit), turn: turn)
  #expect(model.configuration.agent.agent == .codex)
  try #require(await eventually { model.store.signIn[.codex] == .unknown })
  #expect(nav.page?.fields["agent"]?.definition.description?.contains("Couldn’t check sign-in") == true)
  #expect(
    nav.page?.fields["agent"]?.control
      == .choice(AgentDescriptor.all.map { .init($0.id.rawValue, label: $0.title) }))
  model.store.agentInstalled = { $0 == .claude }
  nav.commandDataChanged()
  #expect(
    nav.page?.fields["agent"]?.control
      == .choice(AgentDescriptor.all.map { .init($0.id.rawValue, label: $0.title) }))
  #expect(nav.page?.fields["agent"]?.definition.description == "Not installed — install Codex (codex).")
  nav.changeField(.init(name: "agent", value: "pi", phase: .commit), turn: turn)
  #expect(nav.page?.fields["agent"]?.definition.description == "Not installed — install pi and pi-acp.")
  model.store.agentInstalled = { $0 == .pi }
  model.store.checkSignIn = { _ in .notChecked }
  nav.commandDataChanged()
  try #require(await eventually { model.store.signIn[.pi] == .notChecked })
  #expect(nav.page?.fields["agent"]?.definition.description == "pi-acp is installed.")
  #expect(
    nav.page?.fields["agent"]?.definition.descriptionIcon == "checkmark.circle.fill"
      && nav.page?.fields["agent"]?.definition.descriptionTone == "positive")
  #expect(nav.pageTurn == turn)
  await model.finish()
}

@MainActor @Test func setupInstallsAnExtensionImmediatelyAndKeepsItsChecklistSwitch() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = root.appending(path: "config")
  let index = root.appending(path: "extensions.json")
  let calculator = try extensionFolder(root, name: "calculator")
  let calendar = try extensionFolder(root, name: "calendar", fields: ["permissions": ["calendar"]])
  try writeCatalog([calendar, calculator], to: index)
  let model = setupModel(in: folder)
  let nav = model.navigator
  var asked: [Permission] = []
  model.extensions.permissions = Permissions(
    status: { _ in .askable }, request: { asked.append($0) })
  model.settingsCommand.catalog = try Catalog(folder: folder, index: index)

  nav.run()
  #expect(nav.viewTitle == "Setup")
  let rows = nav.results.filter { $0.row.id.hasPrefix("#field:setting-") }
  #expect(rows.map(\.row.title) == ["calculator", "calendar"])
  #expect(nav.page?.fields["setting-calculator"]?.value == "false")
  #expect(nav.page?.fields["setting-calendar"]?.value == "false")
  #expect(Catalog.installs(in: folder).isEmpty)
  let target = try #require(rows.last)
  nav.runRow(target)
  #expect(nav.page?.fields["setting-calendar"]?.busy == true)
  #expect(nav.results.first { $0.id == target.id }?.row.subtitle == "Installing…")
  #expect(nav.results.first { $0.id == target.id }?.row.actions.isEmpty == true)
  try #require(
    await eventually(within: .seconds(5)) {
      let field = nav.page?.fields["setting-calendar"]
      return field?.value == "true" && field?.busy == false
    })
  await nav.settled()
  #expect(asked == [.calendar])
  #expect(Catalog.installs(in: folder).keys.sorted() == ["calendar"])
  let installed = try #require(nav.results.first { $0.id == target.id })
  let settings = try #require(installed.row.actions.first { $0.label == "Settings…" })
  nav.runRow(installed, action: settings)
  #expect(nav.viewTitle == "Extensions › calendar")
  #expect(nav.escape() && nav.viewTitle == "Setup")
  #expect(nav.page?.fields["setting-calendar"]?.value == "true")
  nav.runRow(try #require(nav.results.first { $0.row.id == target.row.id }))
  #expect(nav.page?.fields["setting-calendar"]?.value == "false")
  await nav.settled()
  #expect(asked == [.calendar])
  nav.runRow(try #require(nav.results.first { $0.row.id == target.row.id }))
  #expect(nav.page?.fields["setting-calendar"]?.value == "true")
  await nav.settled()
  #expect(asked == [.calendar, .calendar])
  #expect(Catalog.installs(in: folder).keys.sorted() == ["calendar"])
  await model.finish()
}
