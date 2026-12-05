import AppKit
import Foundation

/// Native blocks refer to targets by ID. Only the ordered target table carries actions and their owners.
struct Page: Equatable, Sendable {
  enum Owner: Equatable, Sendable {
    case answer
    case command(String)
    case host

    var provider: String {
      switch self {
      case .answer: "answer"
      case .command(let id): id
      case .host: ""
      }
    }
  }

  struct Target: Equatable, Sendable {
    let owner: Owner
    var row: Row
  }

  var blocks: [PageBlock] = []
  var warnings: [String] = []
  private(set) var ownedTargets: [Target] = []
  var targets: [Row] { ownedTargets.map(\.row) }
  private(set) var iconRequests: [String: ExtensionIcons.Request] = [:]
  private(set) var fields: [String: Control] = [:]
  /// A command or answer can keep its turn while replacing positional click targets.
  var targetRevision: String?
  /// Metadata for following a growing answer, including changes that do not add whole blocks.
  private(set) var streamLength = 0
  /// An image file the host shows at the top of the page (`Row.picture`). Markdown never sets it.
  var picture: URL?
  var confirmation: ConfirmationContent? {
    if case .confirmation(let content) = blocks.first { content } else { nil }
  }
  var hasTextFields: Bool { fields.values.contains(where: \.isText) }

  init(blocks: [PageBlock] = [], picture: URL? = nil) {
    self.blocks = blocks
    self.picture = picture
  }

  init(confirmation: ConfirmationContent, owner: Owner, showsDetails: Bool = false) {
    blocks = [.confirmation(confirmation)]
    var rows: [PageItem] = []
    func add(_ id: String, _ kind: RowAction.Kind, title: String? = nil, tone: ActionTone? = nil) {
      let action = RowAction(kind, title: title, tone: tone)
      addTarget(Row(id: id, title: action.label, actions: [action], tone: tone), owner: owner)
      // The confirmation labels carry the meaning. The checkmark would also announce selection.
      rows.append(
        PageItem(
          target: id, title: action.label, tone: tone?.rawValue, icon: action.symbol, decorativeIcon: true))
    }
    for allowed in [false, true] {
      let title = allowed ? confirmation.allow : confirmation.decline
      let tone: ActionTone? = allowed && confirmation.destructive ? .destructive : nil
      add(ConfirmationContent.target(allowed), .decideConfirmation(allowed), title: title, tone: tone)
    }
    if confirmation.details != nil {
      add("#details", .showConfirmationDetails(!showsDetails))
    }
    blocks.append(.rows(rows))
    if showsDetails, let details = confirmation.details { blocks.append(.code(details, target: nil)) }
  }

  /// Only an extension's output can name a run on itself. A split preview has no code copy buttons.
  init(
    body: String, items: [Row] = [], runs: Bool, streaming: Bool = false, picture: URL? = nil,
    copies: Bool = true, controls preparedControls: [Control] = [], iconScope: ExtensionIcons.Scope? = nil,
    owner: Owner = .host
  ) {
    let controls = runs && !streaming && copies ? preparedControls : []
    self = Self.parse(
      body, owner: owner, runs: runs, streaming: streaming, copies: copies, controls: controls,
      items: items, iconScope: iconScope)
    self.picture = picture
    streamLength = streaming ? body.utf8.count : 0

  }

  mutating func addItem(_ item: Row, owner: Owner, iconScope: ExtensionIcons.Scope?) -> PageItem {
    var row = item
    if row.id.hasPrefix("#") { row.id = "#" + row.id }
    if let detail = item.detail {
      row.actions.insert(
        RowAction(.detail(Self.detailBody(title: item.title, content: detail))),
        at: item.actionFirst == true ? row.actions.count : 0)
    }
    var symbol = row.icon ?? "app"
    if let iconScope, ExtensionIcons.nativeFile(for: item) == nil {
      let choice = ExtensionIcons.choices(row.icon, manifest: iconScope.manifest)
      symbol = choice.symbol
      if !choice.paths.isEmpty { iconRequests[row.id] = .init(paths: choice.paths, scope: iconScope) }
    }
    addTarget(row, owner: owner)
    return PageItem(
      target: row.id, label: row.label?.singleLineInput, title: row.title.singleLineInput,
      subtitle: row.subtitle?.singleLineInput, disclosure: Self.discloses(row),
      value: row.value?.singleLineInput, tone: (row.tone ?? row.actions.first?.tone)?.rawValue,
      color: Self.color(row.color), icon: symbol, file: Self.file(row))
  }

  static func color(_ hex: String?) -> UInt32? {
    guard let hex, hex.wholeMatch(of: /#[0-9a-fA-F]{6}/) != nil else { return nil }
    return UInt32(hex.dropFirst(), radix: 16)
  }

  mutating func addTarget(_ row: Row, owner: Owner) {
    ownedTargets.append(Target(owner: owner, row: row))
  }

  mutating func addField(
    _ field: Control, owner: Owner, extra: [RowAction] = []
  ) -> PageBlock {
    fields[field.name] = field
    let actions = field.busy ? [] : [RowAction(.field(field.name), title: field.returnLabel)] + extra
    addTarget(
      Row(
        id: field.id, title: field.label, subtitle: field.icon == nil ? nil : field.definition.description,
        icon: field.icon, actions: actions),
      owner: owner)
    return .fields([field.name])
  }

  mutating func fill(_ name: String, with value: String, invalid: String?) {
    guard var field = fields[name], field.value != value || field.invalidText != invalid else { return }
    let returnLabel = field.returnLabel
    field.value = value
    field.invalidText = invalid
    fields[name] = field
    if !field.busy, field.returnLabel != returnLabel,
      let index = ownedTargets.firstIndex(where: { $0.row.id == field.id })
    {
      ownedTargets[index].row.actions[0].title = field.returnLabel
    }
  }

  var textFields: [Control] {
    ownedTargets.compactMap { target in
      guard case .field(let name)? = target.row.actions.first?.kind, let field = fields[name], field.isText
      else { return nil }
      return field
    }
  }

  /// The slots each tag shows. Rows, tiles, and spans can be targets.
  static let slots: [String: Set<String>] = [
    "row": ["label", "title", "subtitle", "value", "tone", "disclosure", "highlighted", "color"],
    "tile": ["label", "title", "subtitle", "value"],
    "span": ["label", "title", "subtitle", "value", "lane", "from", "to", "color"],
    "timeline": ["lanes", "from", "to", "now", "now-lane"],
    "progress": ["label", "value", "percent"], "badge": ["label", "tone"], "columns": [], "card": [],
    "field": ["name"],
  ]
  static let actionable: Set = ["row", "tile", "span"]
  static let containers: Set = ["columns", "card", "timeline"]

  static func discloses(_ row: Row) -> Bool {
    switch row.actions.first?.kind {
    case .detail, .confirm: return true
    case .run(let address): return address.link && address.targetID != "agent"
    default: return false
    }
  }

  static func file(_ row: Row) -> URL? {
    row.actions.first { if case .detail = $0.kind { false } else { true } }?.fileURL
  }

  static func symbol(_ name: String?) -> String? {
    guard let name, NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil else { return nil }
    return name
  }

  private static let actionNames = ["open", "copy", "copy-body", "ask", "run"]

  /// What an item names to do: nothing, one action, or something that must not exist (several,
  /// or one that is refused), whose tag is then dropped so nothing it names can ever run.
  enum Named {
    case none
    case one(RowAction, beforeDetail: Bool = false)
    case refused
  }
  static func action(_ values: [(String, String)], detail: String?, runs: Bool) -> Named {
    let named = values.filter { key, _ in actionNames.contains(key) && (runs || key != "run") }
    guard let (kind, value) = named.first else { return .none }
    guard named.count == 1 else { return .refused }
    let title = values.first { $0.0 == "action" }?.1
    switch kind {
    case "open":
      guard let url = openURL(value) else { return .refused }
      if let address = Address(url: url) { return .one(.run(address, title: title)) }
      return OpenPolicy.allowed(url) ? .one(.open(url, title: title)) : .refused
    case "copy": return .one(.copy(value, title: title))
    case "copy-body":
      guard value == "true", let detail else { return .refused }
      return .one(.copy(detail, title: title), beforeDetail: true)
    case "ask": return .one(.agent(value, title: title))
    default:
      let parts = value.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
      guard let action = parts.first?.removingPercentEncoding, !action.isEmpty else { return .refused }
      let items = parts.count == 2 ? URLComponents(string: "?" + parts[1])?.queryItems : nil
      let fields = items.map { Dictionary($0.map { ($0.name, $0.value ?? "") }) { _, last in last } }
      return .one(.run(Address(fields: fields, action: action), title: title))
    }
  }

  /// What an item is: shown only, with no action and no content; a target, which needs a title and
  /// whose content opens as detail by default; or dropped, when
  /// its action is refused or ambiguous or a target has no title.
  enum Kind {
    case shown
    case target(Row)
    case dropped
  }
  static func item(
    _ name: String, _ values: [(String, String)], detail: String?, id: String, named addressable: Bool,
    action: Named
  ) -> Kind {
    func value(_ key: String) -> String? { values.first { $0.0 == key }?.1 }
    let title = value("title")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    var named: RowAction?
    let beforeDetail: Bool
    switch action {
    case .refused: return .dropped
    case .none: (named, beforeDetail) = (nil, false)
    case .one(let action, let primary):
      (named, beforeDetail) = (action, primary || value("action-first") == "true")
    }
    if !addressable, named == nil, detail == nil { return .shown }
    guard !title.isEmpty else { return .dropped }
    // An unknown symbol would draw nothing; the action's own icon is the fallback.
    let icon = symbol(value("icon")) ?? named?.symbol ?? (detail == nil ? nil : "text.page")
    let tone = value("tone").flatMap(ActionTone.init)
    named?.tone = tone
    var actions = named.map { [$0] } ?? []
    if let detail {
      // A tile's title is often a figure, which its label names ("Wed · 14° 8°").
      let label = (name == "tile" ? value("label")?.trimmingCharacters(in: .whitespaces) : nil)
        .flatMap { $0.isEmpty ? nil : $0 }
      let heading = label.map { "\($0) · \(title)" } ?? title
      // The item's own action stands at the end of its detail as a row, named by its title.
      let row = named.map { Row(id: "action", title: $0.title ?? title, icon: icon, actions: [$0]) }
      let showDetail = RowAction(.detail(detailBody(title: heading, content: detail), action: row))
      actions.insert(showDetail, at: beforeDetail ? actions.count : 0)
    }
    return .target(
      Row(
        id: id, title: title, subtitle: value("subtitle").flatMap { $0.isEmpty ? nil : $0 }, icon: icon,
        actions: actions, tone: tone))
  }

  private static func detailBody(title: String, content: String) -> String {
    "## \(AnswerMarkdown.literal(title))\n\n\(content)"
  }

  /// An http, https, mailto or `wicket://` URL, or a file path that is absolute or starts with `~`.
  private static func openURL(_ value: String) -> URL? {
    if value.hasPrefix("/") || value.hasPrefix("~") {
      return URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
    }
    return URL(string: value).flatMap { $0.isFileURL ? nil : $0 }
  }
}
