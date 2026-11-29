import AppKit
import SwiftUI

/// A setup visit keeps its choices until Continue. The config keeps only completed choices.
@MainActor final class OnboardingCommand: HostCommand {
  nonisolated static let title = "Setup"
  nonisolated static let start = Address(id: "onboarding", link: true)
  nonisolated static let row = Result(
    provider: "onboarding", row: Row(id: "open", title: title, actions: [.run(start)]))
  nonisolated static let descriptor = CommandDescriptor(
    name: title, fields: [], submits: false, hidesSearch: true, resumesAfterDismissal: true,
    stopsAutomaticDictation: true, resumesAfterExternalAction: true, keepsRunningAnswer: true,
    asksAbout: false)

  let id = "onboarding"
  private let settings: SettingsCommand
  private var store: ConfigurationStore { settings.store }
  private var permissions: Permissions { settings.extensions.permissions }
  var online = true
  var appIcon: URL? = (Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String)
    .flatMap { Bundle.main.url(forResource: $0, withExtension: "icns") }
  private var writing = false
  private static let defaults: Set<String> = ["calculator", "units", "links-search", "caffeinate"]
  private var choices = defaults
  /// Turned on by an earlier Continue in this visit, so going back and switching one off undoes it.
  private var started: Set<String> = []
  private var asked: [Permission] = []
  private var voice: Bool?

  private enum Step: Int {
    case welcome = 1
    case agent, extensions, permissions

    init(_ fields: [String: String]?) {
      self = fields?["step"].flatMap(Int.init).flatMap(Self.init(rawValue:)) ?? .welcome
    }

    func address(action: String? = nil) -> Address {
      Address(
        id: "onboarding", fields: ["step": String(rawValue)], action: action,
        focus: "row:continue", link: action == nil)
    }
  }

  init(settings: SettingsCommand) { self.settings = settings }
  nonisolated static func isAvailable(in configuration: Configuration, extensions: [String]) -> Bool { true }
  func refreshesAfterDataChange() -> Bool { !writing }

  func route(_ address: Address, from origin: String?) -> Address {
    guard address.fields?["step"] == nil else { return address }
    choices = Self.defaults
    asked = []
    started = []
    voice = nil
    store.refreshSignIn()
    return Step.welcome.address()
  }

  private var entries: [Catalog.Entry] { settings.catalog?.entries ?? [] }
  private var offersExtensions: Bool { !entries.isEmpty && (online || entries.allSatisfy(\.url.isFileURL)) }
  private var chosen: [Catalog.Entry] { entries.filter { choices.contains($0.id) } }
  private var pendingPermissions: [Permission] {
    Permission.allCases.filter { permission in
      permissions.status(permission) != .granted
        && chosen.contains { $0.manifest.permissions.contains(permission) }
    }
  }

  func work(for request: CommandScreenRequest) -> CommandWork {
    let step = Step(request.fields)
    // The user may have signed in in Terminal while the panel was closed.
    if step == .agent, request.cause == .rerun { store.refreshSignIn() }
    if request.cause == .submission, let action = request.action {
      writing = true
      defer { writing = false }
      var done = false
      switch action {
      case "choose-agent":
        if let agent = request.fields["agent"].flatMap(AgentConfiguration.Agent.init(rawValue:)),
          agent != store.configuration.agent.agent
        {
          guard store.change({ try $0.selectAgent(agent.rawValue) }), agentCommand(agent) == nil else {
            return .immediate(.view(page(for: step)))
          }
        }
        if offersExtensions { return .immediate(.navigate(Step.extensions.address())) }
        done = true
      case "install":
        if offersExtensions {
          asked = pendingPermissions
          for entry in entries where choices.contains(entry.id) || started.contains(entry.id) {
            settings.toggleCatalogEntry(entry.id, enabled: choices.contains(entry.id))
          }
          started = choices
          if !asked.isEmpty { return .immediate(.navigate(Step.permissions.address())) }
        }
        done = true
      case "done": done = true
      case "voice": voice = request.fields[action].flatMap(Bool.init)
      default:
        if let entry = entries.first(where: { SettingsCommand.settingID($0.id) == action }),
          let enabled = request.fields[action].flatMap(Bool.init)
        {
          if enabled { choices.insert(entry.id) } else { choices.remove(entry.id) }
        }
      }
      if done {
        let fresh = store.configuration.onboarded == false
        if fresh || (step == .permissions && voice != nil) {
          guard
            store.change({ file in
              try file.edit { object in
                if fresh { object["onboarded"] = true }
                if step == .permissions, let voice {
                  var settings = object["voice"] as? [String: Any] ?? [:]
                  settings["enabled"] = voice
                  object["voice"] = settings
                }
              }
            })
          else { return .immediate(.view(page(for: step))) }
        }
        return .immediate(.navigate(Address(id: "")))
      }
    }
    return .immediate(.view(page(for: step)))
  }

  func view(for request: ProviderRequest) -> ProviderView { page(for: Step(request.fields)) }

  private func page(for step: Step) -> ProviderView {
    let title =
      switch step {
      case .welcome: ""
      case .agent: "Your agent"
      case .extensions: "Extensions"
      case .permissions: "Permissions"
      }
    var page = CommandPage(title: title, owner: id)
    let next: Address
    let label: String
    var keep: String?
    switch step {
    case .welcome:
      let hotkey = store.configuration.hotkey
      page.page.blocks.append(.welcome(hotkey, icon: appIcon))
      keep = "Keep " + hotkey.symbols
      next = Step.agent.address()
      label = "Continue"
    case .agent:
      next = offersExtensions ? Step.extensions.address() : Step.agent.address(action: "done")
      label = "Continue"
      let agent = store.configuration.agent.agent
      let tiles = AgentConfiguration.Agent.allCases.map { option in
        var address = Step.agent.address(action: "choose-agent")
        address.fields?["agent"] = option.rawValue
        return page.tile(
          option.product, id: option.rawValue, subtitle: status(option),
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
      next = step.address(action: "install")
      label = "Continue"
    case .permissions:
      let rows = asked.map { permission in
        let status = permissions.status(permission)
        let names = chosen.filter { $0.manifest.permissions.contains(permission) }.map(\.manifest.name)
          .joined(separator: ", ")
        let request = permission.requestRow(status, neededBy: names, rerun: step.address())
        return page.row(
          permission.title, id: permission.rawValue, subtitle: request.map { _ in "\(names) needs this." },
          value: status == .granted ? "Allowed" : "Not allowed", icon: request?.icon ?? "checkmark.circle",
          action: request?.actions.first)
      }
      page.card(rows)
      page.card(
        page.field(
          settings.toggle(
            "voice", "Voice: listen when Wicket opens", voice ?? store.configuration.voice.listenOnOpen)))
      next = step.address(action: "done")
      label = "Done"
    }

    if step == .welcome {
      let recording = settings.recording
      page.card(
        page.row(keep ?? label, id: "continue", action: .run(next, title: label)),
        page.row(
          "Record another shortcut…", id: "shortcut",
          subtitle: store.rejection?.problem ?? store.hotkeyProblem,
          value: recording.map { $0.rejected ? "Use ⌘, ⌃, ⌥ or an F-key" : "Press a shortcut" },
          action: .init(.hotkey(nil, record: true), title: "Record")))
    } else {
      page.card(page.row(label, id: "continue", action: .run(next, title: label)))
    }
    var view = page.view
    view.keepsTurnOnRefresh = true
    let steps =
      if step == .permissions || offersExtensions && !pendingPermissions.isEmpty {
        4
      } else if offersExtensions || step == .extensions { 3 } else { 2 }
    view.footerTitle = "Step \(step.rawValue) of \(steps)"
    view.escapeLabel = step == .welcome ? "Close" : "Back"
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
  let shortcut: Shortcut
  let icon: URL?
  @Environment(\.page) private var context

  var body: some View {
    VStack(spacing: context.size(8)) {
      Group {
        if let icon, let image = NSImage(contentsOf: icon) {
          Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
        } else {
          Image(systemName: "rectangle.topthird.inset.filled").resizable().aspectRatio(contentMode: .fit)
            .padding(12).foregroundStyle(.white)
            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 16))
        }
      }
      .frame(width: 64, height: 64).accessibilityHidden(true)
      Text("Welcome to Wicket").font(.system(size: context.size(25), weight: .semibold))
      Text("Your launcher, with your own agent built in.").foregroundStyle(Ink.secondary)
      HStack(spacing: 5) {
        ForEach(shortcut.keycaps, id: \.self) { key in
          Text(key).font(.system(size: context.size(19), weight: .medium))
            .padding(.horizontal, 12).frame(height: context.size(34))
            .background(Ink.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
        }
      }
      .padding(.top, 4)
    }
    .frame(maxWidth: .infinity).padding(.bottom, 12)
  }
}
