import AppKit
import SwiftUI

/// A setup visit keeps its choices until the user advances. The config keeps only completed choices.
@MainActor final class OnboardingCommand: HostCommand {
  nonisolated static let title = "Setup"
  nonisolated static let start = Address(id: "onboarding", link: true)
  nonisolated static let row = Result(
    provider: "onboarding", row: Row(id: "open", title: title, actions: [.run(start)]))
  nonisolated static let descriptor = CommandDescriptor(
    name: title, fields: [], submits: false, hidesSearch: true, resumesAfterDismissal: true,
    stopsAutomaticDictation: true, keepsRunningAnswer: true, asksAbout: false)

  let id = "onboarding"
  private let settings: SettingsCommand
  private var store: ConfigurationStore { settings.store }
  var online = true
  var appIcon: URL? = (Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String)
    .flatMap { Bundle.main.url(forResource: $0, withExtension: "icns") }
  private var writing = false
  private static let defaults = Set(Catalog.setupDefaults)
  private var choices = defaults

  private enum Step: Int {
    case welcome = 1
    case extensions

    init(_ fields: [String: String]?) {
      self = fields?["step"].flatMap(Int.init).flatMap(Self.init(rawValue:)) ?? .welcome
    }

    func address(action: String? = nil) -> Address {
      Address(
        id: "onboarding", fields: ["step": String(rawValue)], action: action, link: action == nil)
    }
  }

  init(settings: SettingsCommand) { self.settings = settings }
  nonisolated static func isAvailable(in configuration: Configuration, extensions: [String]) -> Bool { true }
  func refreshesAfterDataChange() -> Bool { !writing }

  func route(_ address: Address, from origin: String?) -> Address {
    guard address.fields?["step"] == nil else { return address }
    // A rerun starts from what is on now; only a first run suggests the defaults.
    choices =
      store.configuration.onboarded == true
      ? Set(entries.map(\.id).filter(settings.catalogEntryEnabled)) : Self.defaults
    return Step.welcome.address()
  }

  private var entries: [Catalog.Entry] { settings.catalog?.entries ?? [] }
  private var offersExtensions: Bool { !entries.isEmpty && (online || entries.allSatisfy(\.url.isFileURL)) }

  func work(for request: CommandScreenRequest) -> CommandWork {
    let step = Step(request.fields)
    // The user may have signed in in Terminal while the panel was closed.
    if step == .welcome, request.cause != .submission { store.refreshSignIn() }
    if request.cause == .submission, let action = request.action {
      writing = true
      defer { writing = false }
      switch action {
      case "choose-agent":
        if let agent = request.fields["agent"].flatMap(AgentConfiguration.Agent.init(rawValue:)),
          agent != store.configuration.agent.agent
        {
          store.change { try $0.selectAgent(agent.rawValue) }
        }
      case "done":
        if store.configuration.onboarded == false, !store.change({ try $0.set("onboarded", to: true) }) {
          return .immediate(.view(page(for: step)))
        }
        if step == .extensions, offersExtensions {
          for entry in entries where choices.contains(entry.id) != settings.catalogEntryEnabled(entry.id) {
            settings.toggleCatalogEntry(entry.id, enabled: choices.contains(entry.id))
          }
        }
        return .immediate(.navigate(Address(id: "")))
      default:
        if let entry = entries.first(where: { SettingsCommand.settingID($0.id) == action }),
          let enabled = request.fields[action].flatMap(Bool.init)
        {
          if enabled { choices.insert(entry.id) } else { choices.remove(entry.id) }
        }
      }
    }
    return .immediate(.view(page(for: step)))
  }

  func view(for request: ProviderRequest) -> ProviderView { page(for: Step(request.fields)) }

  private func page(for step: Step) -> ProviderView {
    var page = CommandPage(title: step == .welcome ? "" : "Extensions", owner: id)
    let next: Address
    switch step {
    case .welcome:
      let recording = settings.recording
      let shortcutStatus =
        recording.map { $0.rejected ? "Use ⌘, ⌃, ⌥ or an F-key" : "Press a shortcut" }
        ?? store.rejection?.problem ?? store.hotkeyProblem
      page.page.addTarget(
        Row(
          id: OnboardingWelcome.shortcutTarget, title: "Change shortcut", subtitle: shortcutStatus,
          actions: [.init(.hotkey(nil, record: true), title: "Record")]),
        owner: .command(id))
      page.page.blocks.append(
        .welcome(store.configuration.hotkey, icon: appIcon, shortcutStatus: shortcutStatus))
      next = offersExtensions ? Step.extensions.address() : step.address(action: "done")
      let agent = store.configuration.agent.agent
      let tiles = AgentConfiguration.Agent.allCases.map { option in
        var address = step.address(action: "choose-agent")
        address.fields?["agent"] = option.rawValue
        return page.tile(
          option.product, id: option.rawValue,
          subtitle: status(option) + (option == agent ? " · Selected" : ""),
          icon: option == .claude ? "asterisk" : "sparkles",
          action: .run(address, title: "Choose " + option.product))
      }
      page.columns(tiles)
      if let command = agentCommand(agent) {
        page.card(
          page.row(
            command, id: "agent-command", value: "Copy", icon: "terminal",
            action: .copy(command, title: "Copy Command")))
      }
      if !offersExtensions { page.paragraph(Self.extensionsLater) }
    case .extensions:
      if offersExtensions {
        settings.catalogTiles(in: &page, choices: choices)
      } else {
        page.paragraph(Self.extensionsLater)
      }
      next = step.address(action: "done")
    }

    var view = page.view
    view.keepsTurnOnRefresh = true
    let steps = offersExtensions || step == .extensions ? 2 : 1
    view.footerSteps = FooterSteps(
      current: step.rawValue, total: steps, next: .run(next, title: step.rawValue == steps ? "Done" : "Next"))
    if let previous = Step(rawValue: step.rawValue - 1) { view.back = previous.address().fields }
    return view
  }

  func back(from view: ProviderView) -> Address? { view.back.map { Step($0).address() } }

  private static let extensionsLater =
    "You can add extensions later in Settings › Extensions › Get Extensions."

  private func status(_ agent: AgentConfiguration.Agent) -> String {
    guard settings.agentInstalled(agent) else { return "Not installed" }
    return switch store.signIn[agent] {
    case .signedIn: "Signed in"
    case .signedOut: "Signed out"
    case .unknown: "Couldn’t check sign-in"
    case nil: "Checking sign-in…"
    }
  }

  private func agentCommand(_ agent: AgentConfiguration.Agent) -> String? {
    if !settings.agentInstalled(agent) {
      return "brew install --cask " + (agent == .claude ? "claude-code" : "codex")
    }
    switch store.signIn[agent] {
    case .signedOut, .unknown: return agent.signIn
    case .signedIn, nil: return nil
    }
  }
}

struct OnboardingWelcome: View {
  nonisolated static let shortcutTarget = "#row:shortcut"
  let shortcut: Shortcut
  let icon: URL?
  let shortcutStatus: String?
  @Environment(\.page) private var context
  @Environment(\.pageSelection) private var selection

  var body: some View {
    VStack(spacing: context.size(4)) {
      Group {
        if let icon, let image = NSImage(contentsOf: icon) {
          Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
        } else {
          Image(systemName: "rectangle.topthird.inset.filled").resizable().aspectRatio(contentMode: .fit)
            .padding(9).foregroundStyle(.white)
            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 12))
        }
      }
      .frame(width: 56, height: 56).padding(.bottom, context.size(6)).accessibilityHidden(true)
      Text("Welcome to Wicket").font(.system(size: context.size(25), weight: .semibold))
      Text("Your launcher, with your own agent built in.").foregroundStyle(Ink.secondary)
      Button {
        context.click(Self.shortcutTarget)
      } label: {
        HStack(spacing: 5) {
          ForEach(shortcut.keycaps, id: \.self) { key in
            Text(key).font(.system(size: context.size(16), weight: .medium)).fixedSize()
              .padding(.horizontal, 8).frame(height: context.size(26))
              .background(Ink.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
          }
          Text(shortcutStatus ?? "Change shortcut").font(context.small).foregroundStyle(Ink.secondary)
            .lineLimit(1).padding(.leading, 4)
        }
        .padding(4)
        .background(
          selection == Self.shortcutTarget ? Ink.selection : .clear, in: RoundedRectangle(cornerRadius: 8))
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Change shortcut")
      .accessibilityValue(shortcut.keycaps.joined(separator: " "))
      .accessibilityHint(shortcutStatus ?? "")
      .help(shortcutStatus ?? "Change shortcut")
      .id(Self.shortcutTarget)
      .padding(.top, context.size(4))
    }
    .padding(.top, context.size(8)).padding(.bottom, context.size(10))
    .lineHeight(PageMetrics.lineHeight(PageMetrics.headline))
    .frame(maxWidth: .infinity)
  }
}
