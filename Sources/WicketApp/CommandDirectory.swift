import Foundation

/// A command the host answers itself, in process and at once, behind a reserved address: Clipboard,
/// Agent History and Settings. Answered like an extension's command, except that it has no process.
@MainActor protocol HostCommand: AnyObject, Sendable {
  var id: String { get }
  nonisolated static var title: String { get }
  /// Its row at the root, matched by name like an app's.
  nonisolated static var row: Result { get }
  nonisolated static var descriptor: CommandDescriptor { get }
  func view(for request: ProviderRequest) -> ProviderView
  func preview(_ change: Page.Control.Change, in request: ProviderRequest) -> ProviderView
  func route(_ address: Address, from origin: String?) -> Address
  func saveForm(_ screen: CommandScreen) -> FormProblem?
  func refreshesAfterDataChange() -> Bool
  func rootMatches(_ query: SearchQuery) -> [SearchIndex.Match]
  func rootActions(for result: Result) -> [RowAction]
  func agentContext(from shown: CommandScreen.Shown) -> AgentContext?
  /// Whether it can be opened now.
  nonisolated static func isAvailable(in configuration: Configuration, extensions: [String]) -> Bool
  /// The conversation an action request reopens instead of answering with a view (Agent History's
  /// Reopen); nil for any other request.
  func reopened(_ request: ProviderRequest) -> AgentHistory.Run?
}

extension HostCommand {
  nonisolated static var descriptor: CommandDescriptor {
    CommandDescriptor(
      name: title, fields: [.init(name: "query", type: .text, description: "Filter history")],
      submits: false, asksAbout: false)
  }
  func reopened(_ request: ProviderRequest) -> AgentHistory.Run? { nil }
  func preview(_ change: Page.Control.Change, in request: ProviderRequest) -> ProviderView {
    view(for: request)
  }
  func route(_ address: Address, from origin: String?) -> Address { address }
  func saveForm(_ screen: CommandScreen) -> FormProblem? { nil }
  func refreshesAfterDataChange() -> Bool { false }
  func rootMatches(_ query: SearchQuery) -> [SearchIndex.Match] { [] }
  func rootActions(for result: Result) -> [RowAction] { [] }
  func agentContext(from shown: CommandScreen.Shown) -> AgentContext? { nil }
}

/// Where every command address resolves: the root, the agent, or a command
/// whose behavior answers its screen's requests: an extension's (`ExtensionScreen`) or a host command's
/// (`HostScreen`).
@MainActor struct CommandDirectory {
  enum Destination {
    case root
    /// Fills the input and sends nothing.
    case agent
    case command(any CommandScreenBehavior)
  }
  let extensions: ExtensionHost
  /// Hosts available to this launcher. Registered hosts can still have rows without local instances.
  let hosts: [any HostCommand]
  /// Whether a command is switched on is the configuration's.
  let store: ConfigurationStore
  /// Every host command there is, in the order their rows are offered.
  nonisolated static let registered: [any HostCommand.Type] = [
    SettingsCommand.self, AgentHistory.self, ClipboardHistory.self, OnboardingCommand.self,
  ]

  /// Nil for a target that is no command, such as a removed extension.
  func destination(_ target: String?) -> Destination? {
    switch target {
    case nil: .root
    case "agent": .agent
    case let id?: behavior(of: id).map { .command($0) }
    }
  }
  /// What answers the requests of the command `id`'s screen. Nil when there is no such command.
  func behavior(of id: String) -> (any CommandScreenBehavior)? {
    if extensions.commands[id] != nil { return ExtensionScreen(id: id, directory: self) }
    return host(id).map { HostScreen(host: $0, directory: self) }
  }
  func host(_ id: String?) -> (any HostCommand)? { hosts.first { $0.id == id } }
  private func hostType(_ id: String) -> (any HostCommand.Type)? {
    host(id).map { type(of: $0) } ?? Self.registered.first { $0.row.provider == id }
  }
  /// Whether requests to `id` have something to answer them: an extension's command or a host command.
  func isCommand(_ id: String) -> Bool { extensions.commands[id] != nil || host(id) != nil }
  /// The command's name.
  func name(of id: String) -> String? {
    extensions.commands[id]?.manifest.name ?? hostType(id)?.title
  }
  /// Whether the command may run: an extension or Clipboard while switched on.
  func isAvailable(_ id: String, in configuration: Configuration) -> Bool {
    if let host = hostType(id) {
      return host.isAvailable(in: configuration, extensions: extensions.ids)
    }
    return extensions.commands[id] != nil && configuration.isEnabled(id, extensions: extensions.ids)
  }
  func availableFields(_ id: String, in configuration: Configuration) -> [Field] {
    guard isAvailable(id, in: configuration) else { return [] }
    return extensions.commands[id]?.manifest.fields ?? hostType(id)?.descriptor.fields ?? []
  }
  /// Why the command cannot run now, shown instead of its view; nil while it may.
  func unavailability(of id: String) -> String? {
    guard isCommand(id) else { return "This extension was removed. Press Esc to go back." }
    guard !isAvailable(id, in: store.configuration) else { return nil }
    return
      "\(name(of: id) ?? id) is switched off. Switch it on in Settings, Extensions, or press Esc to go back."
  }
  struct ResolvedHotkey {
    enum Delivery {
      case open(Address)
      case item(Result, RowAction)
      case problem(String)
    }
    var resolution: HotkeyRegistrations.Resolution = .ok
    let delivery: Delivery
  }

  func hotkeyTitle(_ target: HotkeyTarget) -> String? {
    if target.item != nil {
      return target.target.flatMap { extensions.commands[$0]?.item(for: target)?.title }
    }
    switch target.target {
    case nil: return "Open Wicket"
    case "agent": return "Ask agent"
    case let id?: return name(of: id)
    }
  }

  /// A hotkey can still show a repair, a switched-off command, or a permission gate when pressed.
  func resolveHotkey(
    _ target: HotkeyTarget, permissionStatus: ((Permission) -> Permission.Status)? = nil,
    checkingPermissions: Bool = true
  ) -> ResolvedHotkey {
    let status = permissionStatus ?? extensions.permissions.status
    func commandResolution(_ id: String, at address: Address) -> HotkeyRegistrations.Resolution {
      if id == "agent" { return .ok }
      let command = extensions.commands[id]
      guard command != nil || hostType(id) != nil else { return .missingExtension }
      guard isAvailable(id, in: store.configuration) else { return .disabled }
      guard checkingPermissions, let command else { return .ok }
      let request = ProviderRequest(
        input: address.input ?? "", fields: address.fields ?? [:],
        action: address.link ? nil : address.action)
      if case .gate = extensions.dispatch(command, request: request, permissionStatus: status) {
        return .missingPermission
      }
      return .ok
    }

    let open = ResolvedHotkey.Delivery.open(target.address)
    let id = target.target
    let owner = id.flatMap { extensions.commands[$0] }
    guard let itemID = target.item else {
      let resolution: HotkeyRegistrations.Resolution =
        if let owner, owner.commandHotkeyTarget == nil { .missingCommand } else {
          id.map { commandResolution($0, at: target.address) } ?? .ok
        }
      return .init(resolution: resolution, delivery: open)
    }
    guard let id, let owner, let item = owner.item(for: target), let action = itemAction(item, in: id)
    else {
      let name = owner?.manifest.name ?? target.address.extensionName ?? "this extension"
      return .init(
        resolution: owner == nil && id?.hasPrefix("extension:") == true ? .missingExtension : .missingItem,
        delivery: .problem("Entry “\(itemID)” is no longer available in \(name)."))
    }
    // An item may act independently of the permissions its owner's program needs.
    guard isAvailable(id, in: store.configuration) else {
      return .init(resolution: .disabled, delivery: open)
    }
    let delivery = ResolvedHotkey.Delivery.item(Result(provider: id, row: item), action)
    if let problem = OpenPolicy.refusal(action) {
      return .init(resolution: .invalidAction, delivery: .problem(problem))
    }
    switch action.kind {
    case .run(let address):
      if extensions.unopenableLinkTarget(address, from: id) != nil {
        return .init(resolution: .missingCommand, delivery: delivery)
      }
      let destination = address.extensionName == nil ? id : address.targetID
      return .init(
        resolution: destination.map { commandResolution($0, at: address) } ?? .ok, delivery: delivery)
    case .paste:
      return .init(
        resolution: checkingPermissions && status(.accessibility) != .granted ? .missingPermission : .ok,
        delivery: delivery)
    default: return .init(delivery: delivery)
    }
  }

  func hotkeyResolutions(permissionStatus: ((Permission) -> Permission.Status)? = nil)
    -> [HotkeyTarget: HotkeyRegistrations.Resolution]
  {
    let config = store.configuration
    var resolutions = HotkeyRegistrations.conflicts(config.hotkeys, launcher: config.hotkey)
    for binding in config.hotkeys where resolutions[binding.target] == nil {
      resolutions[binding.target] =
        resolveHotkey(binding.target, permissionStatus: permissionStatus).resolution
    }
    return resolutions
  }

  /// An item hotkey must do something distinct from opening its owner's command.
  private func itemAction(_ row: Row, in owner: String) -> RowAction? {
    guard let action = row.actions.first else { return nil }
    switch action.kind {
    case .copy, .paste, .open, .reveal, .save: return action
    case .run(let address):
      let otherTarget = address.extensionName != nil && address.targetID != owner
      if otherTarget || address.action != nil || address.runsInBackground || address.input?.isEmpty == false
        || address.fields?.isEmpty == false || address.focus?.isEmpty == false
      {
        return action
      }
      return nil
    default: return nil
    }
  }

  func itemHotkeyTarget(_ row: Row, in owner: String) -> HotkeyTarget? {
    guard let action = itemAction(row, in: owner) else { return nil }
    if case .run(let address) = action.kind, extensions.unopenableLinkTarget(address, from: owner) != nil {
      return nil
    }
    return HotkeyTarget(target: owner, item: row.id, entryList: row.entryList)
  }

  /// What a row's hotkey is bound to: an extension's command row, one of its static items (at the root,
  /// or inside the command when the view lists it with the same primary action) or a host command.
  /// Nil for a row with no address of its own, such as an app, a file or a fallback.
  func hotkeyTarget(of result: Result, atRoot: Bool) -> HotkeyTarget? {
    if Self.isRootRow(result) { return HotkeyTarget(target: result.provider) }
    guard let owner = extensions.commands[result.provider] else { return nil }
    if atRoot, result.rootExtensionRow == .command { return owner.commandHotkeyTarget }
    let row = result.row
    if let id = row.indexedItemID {
      let target = HotkeyTarget(target: owner.id, item: id, entryList: row.entryList)
      guard let item = owner.item(for: target) else { return nil }
      return itemHotkeyTarget(item, in: owner.id)
    }
    // A program can render a manifest row with its original ID and primary action.
    guard !atRoot, let action = row.actions.first,
      let item = owner.items.first(where: { item in
        item.entryList == nil && item.id == row.id && item.actions.first?.kind == action.kind
      })
    else { return nil }
    return itemHotkeyTarget(item, in: owner.id)
  }
  /// Use today's root row, never an action or argument captured when the alias was set.
  func aliasResult(_ target: HotkeyTarget, in configuration: Configuration) -> Result? {
    guard let id = target.target, isAvailable(id, in: configuration) else { return nil }
    guard let command = extensions.commands[id] else { return hostType(id)?.row }
    if target.item == nil {
      return command.manifest.hasCommandPage ? Ranking.command(id, command.manifest) : nil
    }
    guard let item = command.item(for: target), itemHotkeyTarget(item, in: id) != nil else { return nil }
    return Result(provider: id, row: command.rootItem(item), rootExtensionRow: .item)
  }

  /// The host's rows at the root, before ranking.
  func rootRows(_ configuration: Configuration) -> [Result] {
    Self.registered.filter {
      (configuration.onboarded == false || $0.row.provider != OnboardingCommand.commandID)
        && $0.isAvailable(in: configuration, extensions: extensions.ids)
    }.map { $0.row }
  }
  /// Whether a root row is the host's own (Settings or a host command's), which a hotkey can open.
  nonisolated static func isRootRow(_ result: Result) -> Bool {
    result.row.id == "open"
      && registered.contains { $0.row.provider == result.provider }
  }
}

/// An extension's command: its static items at once, or its program's view. It reads the extension
/// by its id at each request, so a changed extension answers the next one and a removed one says so.
struct ExtensionScreen: CommandScreenBehavior {
  let id: String
  let directory: CommandDirectory
  private var command: ExtensionCommand? { directory.extensions.commands[id] }
  var iconScope: ExtensionIcons.Scope? { command.map(directory.extensions.iconScope) }
  var descriptor: CommandDescriptor? {
    command.map {
      CommandDescriptor(
        name: $0.manifest.name, fields: $0.manifest.fields, submits: $0.manifest.mode == .submit,
        filtersItems: $0.manifest.mode == .items, asksAbout: true)
    }
  }
  func work(for request: CommandScreenRequest) -> CommandWork {
    if let problem = directory.unavailability(of: id) { return .unavailable(problem) }
    guard let command else { return .keepView }
    // Typing, voice and refreshes leave submit commands and prompts waiting for Return.
    if request.cause == .rerun, request.fieldChange == nil,
      request.prompting || command.manifest.inputField != nil && command.manifest.mode == .submit
    {
      return .keepView
    }
    switch directory.extensions.dispatch(
      command, request: request.provider, trigger: request.trigger,
      // A refresh reads the program's own view again, also over a command's static items.
      browseItems: request.fieldChange == nil && !request.prompting && request.cause != .refresh)
    {
    case .view(let view): return .immediate(.view(view))
    case .gate(let view): return .gate(view)
    case .program(let program):
      return .deferred {
        do {
          return try await program().map(CommandOutcome.view) ?? .done
        } catch {
          return .problem(command.report(request.provider, error: error), summary: error.localizedDescription)
        }
      }
    }
  }
  func agentContext(from shown: CommandScreen.Shown) -> AgentContext? {
    command.map { AgentContext($0, shown: shown) }
  }
}

/// A host command's screen: its list, answered at once from its store.
struct HostScreen: CommandScreenBehavior {
  let host: any HostCommand
  let directory: CommandDirectory
  var id: String { host.id }
  var descriptor: CommandDescriptor? { type(of: host).descriptor }
  func work(for request: CommandScreenRequest) -> CommandWork {
    if let problem = directory.unavailability(of: id) { return .unavailable(problem) }
    let provider = request.provider
    if let run = host.reopened(provider) { return .immediate(.restore(run)) }
    if let change = request.fieldChange, change.phase == .preview {
      return .immediate(.view(host.preview(change, in: provider)))
    }
    return .immediate(.view(host.view(for: provider)))
  }
  func refreshes(after changed: Set<String>?) -> Bool {
    host.refreshesAfterDataChange() || changed?.contains(id) == true
  }
  func agentContext(from shown: CommandScreen.Shown) -> AgentContext? { host.agentContext(from: shown) }
}
