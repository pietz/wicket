/// Setup is a regular command, with a one-time invitation at the empty root.
@MainActor final class OnboardingCommand: HostCommand {
  nonisolated static let title = "Setup"
  nonisolated static let commandID = "onboarding"
  nonisolated static let start = Address(id: commandID, link: true)
  nonisolated static let row = Result(
    provider: commandID, row: Row(id: "open", title: title, icon: "gearshape", actions: [.run(start)]))
  nonisolated static let descriptor = CommandDescriptor(
    name: title, fields: [], submits: false, stopsAutomaticDictation: true,
    keepsRunningAnswer: true, asksAbout: false)

  let id = commandID
  private let settings: SettingsCommand

  init(settings: SettingsCommand) { self.settings = settings }
  nonisolated static func isAvailable(in configuration: Configuration, extensions: [String]) -> Bool { true }

  static func invitation(shortcut: Shortcut) -> Result {
    Result(
      provider: row.provider,
      row: Row(
        id: row.row.id, title: "Set up Wicket",
        subtitle: "Shortcut (\(shortcut.symbols)), appearance, agent, extensions",
        icon: row.row.icon, actions: row.row.actions))
  }

  func route(_ address: Address, from origin: String?) -> Address {
    if address.link { settings.store.refreshSignIn() }
    return address
  }

  func refreshesAfterDataChange() -> Bool { settings.refreshesAfterDataChange() }

  func view(for request: ProviderRequest) -> ProviderView {
    settings.setup(for: request)
  }

  func preview(_ change: Page.Control.Change, in request: ProviderRequest) -> ProviderView {
    settings.setup(for: request, preview: settings.appearancePreview(for: change))
  }
}
