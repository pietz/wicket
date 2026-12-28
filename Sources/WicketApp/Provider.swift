import Foundation

/// The same request and view are serializable at the process boundary. Scheduling (name,
/// pattern or fallback) belongs to the host, not the provider or its rows.
struct ProviderRequest: Codable, Sendable, Equatable {
  enum Event: String, Codable, Sendable { case match, view, action }
  private(set) var contract = ExtensionManifest.currentContract
  var event: Event
  var isAction: Bool { event == .action }
  private var text: String?
  var input: String {
    get { text ?? "" }
    set { text = newValue }
  }
  mutating func omitInput() { text = nil }
  private enum CodingKeys: String, CodingKey {
    case contract, event
    case text = "input"
    case fields, action, locale, settings
  }
  /// Named values: those the user filled into declared fields and those a run action set.
  var fields: [String: String]
  /// The name of this activation, absent on a rerun.
  let action: String?
  /// The user's number format, so an extension reads and writes numbers as the user does without a
  /// locale library of its own (the calculator links no Foundation, which costs 10 ms per process).
  let locale: NumberMarks
  /// An extension's settings from config.json over their manifest defaults (`ExtensionHost.run`).
  var settings: [String: JSONValue] = [:]
  struct NumberMarks: Codable, Sendable, Equatable {
    var decimal: String
    /// Empty where the user's numbers have no grouping.
    var grouping: String
    // Strings, like every other locale value, so an extension that decodes `locale` as a string map keeps working.
    var groupingSize: String? = "3"
    var secondaryGroupingSize: String? = "3"

    static var current: Self { localized(.autoupdatingCurrent) }

    static func localized(_ locale: Locale) -> Self {
      // FormatStyle does not expose the locale’s two grouping sizes.
      let formatter = NumberFormatter()
      formatter.locale = locale
      formatter.numberStyle = .decimal
      let primary = formatter.groupingSize
      let secondary = formatter.secondaryGroupingSize
      // en_US_POSIX reports a "," separator while grouping is off.
      let grouping = formatter.usesGroupingSeparator ? locale.groupingSeparator ?? "" : ""
      return Self(
        decimal: locale.decimalSeparator ?? ".", grouping: grouping,
        groupingSize: String(primary), secondaryGroupingSize: String(secondary > 0 ? secondary : primary))
    }
  }
  init(
    input: String, fields: [String: String] = [:], action: String? = nil, event: Event? = nil,
    locale: NumberMarks = .current
  ) {
    text = input
    self.fields = fields
    self.event = event ?? (action == nil ? .view : .action)
    self.action = self.event == .action ? action : nil
    self.locale = locale
  }
}

/// One view with optional parts: Markdown `body` (the answer page), `items` (a native list alone, rows
/// after the body on a page) and `actions` for the header. At least one of body and items is present on
/// the wire, unless the view consists of page fields.
struct ProviderView: Codable, Sendable, Equatable {
  var title: String?
  var body: String?
  var items: [Row]
  var actions: [RowAction]
  struct Form: Codable, Sendable, Equatable {
    let action: String
    let title: String?
    let values: [String: String]?
  }
  struct Save: Codable, Sendable, Equatable {
    let setting: String
    let values: [String: String]
  }
  var form: Form?
  var save: Save?
  var focus: String?
  enum Diagnostic: String, Codable, Sendable {
    case timeout, offline, connection, rateLimited, httpClient, httpServer, invalidResponse
    case storage, launch, systemAction, diskScan, eject, accessibility
  }
  var diagnostic: Diagnostic?
  /// Asks for one more `view` request this long after the response, while the view is on screen.
  var refreshAfterMs: Int?
  var home = false
  /// Wait at least 100 ms between refreshes. The upper bound keeps any number a safe timer.
  var refreshDelay: Duration? {
    guard form == nil else { return nil }
    return refreshAfterMs.map { .milliseconds(min(max($0, 100), 86_400_000)) }
  }
  var warnings: [String] = []
  let fields: [Field]?
  /// Shows the items as a collection, in rows or as a grid of icons, with at most one choice field above
  /// them. Nil is a list, or with fields a page.
  enum Layout: String, Codable, Sendable { case list, grid }
  var layout: Layout?
  /// A host command can supply the native page directly. Never part of the wire format.
  var nativePage: Page?
  var keepsTurnOnRefresh = false
  var surfaceStyle: PaletteSurfaceStyle?
  func pageControls(reservedFields: [Field] = []) -> [Page.Control] {
    guard let fields, !fields.isEmpty else { return [] }
    let reserved = Set(reservedFields.map(\.name))
    let declarations = Dictionary(grouping: fields, by: \.name)
    return fields.compactMap { definition in
      var field = definition
      guard declarations[field.name]?.count == 1, !reserved.contains(field.name) else { return nil }
      if let form {
        field.action = nil
        field.value = form.values?[field.name] ?? field.value
      }
      return Page.Control(field)
    }
  }
  func pageBody(reservedFields: [Field] = []) -> String? {
    body ?? (layout != nil || pageControls(reservedFields: reservedFields).isEmpty ? nil : "")
  }

  init(
    body: String? = nil, items: [Row] = [], actions: [RowAction] = [],
    fields: [Field]? = nil, title: String? = nil
  ) {
    self.title = title
    self.body = body
    self.fields = fields
    self.items = items
    self.actions = actions
  }

  struct Empty: Error {}
  private enum CodingKeys: String, CodingKey, CaseIterable {
    case body, items, actions, fields, title, form, save, focus, diagnostic, refreshAfterMs, layout, home
  }
  init(from decoder: any Decoder) throws {
    ExtensionWarnings.check(decoder, CodingKeys.self)
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let body = try c.decodeIfPresent(String.self, forKey: .body)
    let items = try c.decodeIfPresent([Row].self, forKey: .items)
    let fields = try c.decodeIfPresent([Field].self, forKey: .fields)
    let form = try c.decodeIfPresent(Form.self, forKey: .form)
    let save = try c.decodeIfPresent(Save.self, forKey: .save)
    guard save != nil || form != nil || body != nil || items != nil || fields?.isEmpty == false else {
      throw Empty()
    }
    if let form, form.action.allSatisfy(\.isWhitespace) || fields?.isEmpty != false {
      throw DecodingError.dataCorruptedError(
        forKey: .form, in: c, debugDescription: "A form needs an action and fields")
    }
    if save != nil, body != nil || items != nil || fields != nil || form != nil || c.contains(.actions) {
      throw DecodingError.dataCorruptedError(
        forKey: .save, in: c, debugDescription: "A save response stands alone")
    }
    guard Row.validIDs(items ?? []) else {
      throw DecodingError.dataCorruptedError(forKey: .items, in: c, debugDescription: Row.invalidIDs)
    }
    self.init(
      body: body, items: items ?? [],
      actions: try c.decodeIfPresent([RowAction].self, forKey: .actions) ?? [],
      fields: fields,
      title: try c.decodeIfPresent(String.self, forKey: .title)
    )
    home = try c.decodeIfPresent(Bool.self, forKey: .home) ?? false
    // Ignore unsupported codes. A diagnostic must never break an otherwise valid reply.
    diagnostic = try? c.decodeIfPresent(Diagnostic.self, forKey: .diagnostic)
    // A wrong delay costs the view its refresh, never its content.
    if c.contains(.refreshAfterMs), try !c.decodeNil(forKey: .refreshAfterMs) {
      if let delay = try? c.decode(Int.self, forKey: .refreshAfterMs), delay > 0 {
        refreshAfterMs = delay
      } else {
        ExtensionWarnings.add(
          "Expected a positive whole number for refreshAfterMs. The view will not refresh.", to: decoder)
      }
    }
    // Nor does a layout it cannot have.
    if c.contains(.layout), try !c.decodeNil(forKey: .layout) {
      let named = (try? c.decode(String.self, forKey: .layout)).flatMap(Layout.init)
      if named == nil {
        ExtensionWarnings.add("Expected list or grid for layout. The view ignores it.", to: decoder)
      } else if items == nil || body != nil || form != nil || (fields?.count ?? 0) > 1
        || fields?.contains(where: { $0.type != .choice }) == true
      {
        ExtensionWarnings.add(
          "A layout needs items, at most one choice field and no body or form. The view ignores it.",
          to: decoder)
      } else {
        layout = named
      }
    }
    self.form = form
    self.save = save
    focus = try c.decodeIfPresent(String.self, forKey: .focus)
  }

  func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    if let save { return try c.encode(save, forKey: .save) }
    if home { try c.encode(true, forKey: .home) }
    try c.encodeIfPresent(diagnostic, forKey: .diagnostic)
    try c.encodeIfPresent(body, forKey: .body)
    try c.encode(items, forKey: .items)
    try c.encode(actions, forKey: .actions)
    try c.encodeIfPresent(fields, forKey: .fields)
    try c.encodeIfPresent(title, forKey: .title)
    try c.encodeIfPresent(form, forKey: .form)
    try c.encodeIfPresent(focus, forKey: .focus)
    try c.encodeIfPresent(refreshAfterMs, forKey: .refreshAfterMs)
    try c.encodeIfPresent(layout, forKey: .layout)
  }
}

struct Row: Codable, Sendable, Equatable, Identifiable {
  /// Stable within a provider; the host namespaces this for selection and usage.
  var id: String
  let title: String
  var subtitle: String?
  var tone: ActionTone?
  /// An SF Symbol name, one emoji or, for an extension, a PNG or SVG path.
  var icon: String?
  var actions: [RowAction]
  /// An inert pattern hint may identify the run it will offer once the user supplies an argument.
  var pendingRun: Address?
  let keywords: [String]?
  let prominent: Bool?
  struct Metric: Codable, Equatable, Sendable {
    let label: String
    let value: String
    let icon: String?
  }
  var metrics: [Metric]?
  /// Markdown with the six tags, like a tag row's content: in a command's list it shows beside the list
  /// while the item is selected, and on a page Return opens it.
  let detail: String?
  /// Host only, never decoded: typed blocks for the split preview.
  var detailBlocks: [PageBlock]? = nil
  /// Host only, never decoded: an image file the host shows above the detail, such as a copied image.
  var picture: URL? = nil
  /// Host only, never decoded: the list owning this indexed entry.
  var entryList: String? = nil
  /// The list template's action that refreshes the icon in the background after a successful web open.
  var iconRefreshAction: String? = nil
  /// Host only, never decoded: the original ID of an item displayed by the index.
  var indexedItemID: String? = nil
  /// The extension whose assets a host list row can use.
  var iconProvider: String? = nil
  /// Short trailing text: an item's `value`, or the host's status on a list row.
  var status: String? = nil
  /// The heading this item and those after it stand under, in a view with a `layout`.
  var section: String? = nil
  /// Host only, set on permission gate rows by extension dispatch.
  var permission: Permission? = nil

  init(
    id: String, title: String, subtitle: String? = nil, icon: String? = nil, actions: [RowAction],
    keywords: [String]? = nil, prominent: Bool? = nil, detail: String? = nil, picture: URL? = nil,
    tone: ActionTone? = nil
  ) {
    self.id = id
    self.title = title
    self.subtitle = subtitle
    self.tone = tone
    self.icon = icon
    self.actions = actions
    self.keywords = keywords
    self.prominent = prominent
    self.detail = detail
    self.picture = picture
  }
  private enum CodingKeys: String, CodingKey, CaseIterable {
    case id, title, subtitle, icon, actions, pendingRun, keywords, prominent, metrics, detail, tone, section
    case status = "value"
  }
  init(from decoder: any Decoder) throws {
    ExtensionWarnings.check(decoder, CodingKeys.self)
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      id: try c.decode(String.self, forKey: .id), title: try c.decode(String.self, forKey: .title),
      subtitle: try c.decodeIfPresent(String.self, forKey: .subtitle),
      icon: try c.decodeIfPresent(String.self, forKey: .icon),
      actions: try c.decodeIfPresent([RowAction].self, forKey: .actions) ?? [],
      keywords: try c.decodeIfPresent([String].self, forKey: .keywords),
      prominent: try c.decodeIfPresent(Bool.self, forKey: .prominent),
      detail: try c.decodeIfPresent(String.self, forKey: .detail),
      tone: try c.decodeIfPresent(ActionTone.self, forKey: .tone))
    // Decorative metadata must never cost a result its action or its plain subtitle.
    if prominent == true, let values = try? c.decode([Metric].self, forKey: .metrics) {
      metrics = Array(
        values.prefix(4).filter {
          !$0.label.isEmpty && !$0.value.isEmpty && $0.label.utf8.count <= 64 && $0.value.utf8.count <= 64
            && ($0.icon?.utf8.count ?? 0) <= 64
            && !$0.label.contains(where: \.isNewline) && !$0.value.contains(where: \.isNewline)
        })
    }
    pendingRun = try c.decodeIfPresent(Address.self, forKey: .pendingRun)
    status = try c.decodeIfPresent(String.self, forKey: .status)
    section = try c.decodeIfPresent(String.self, forKey: .section)
  }
  /// The one rule for a list of items, in a view or a manifest: ids nonempty and unique.
  static func validIDs(_ rows: [Row]) -> Bool {
    Set(rows.map(\.id)).count == rows.count && rows.allSatisfy { !$0.id.isEmpty }
  }
  static let invalidIDs = "Item ids must be nonempty and unique"
}

/// A request and where it goes. Every field is optional and an omitted one means "this one, as now":
/// without `extension` the extension that produced the action, without `input` what is typed in the open
/// command (empty anywhere else), without `fields` the command's current values. Two spellings, one value: JSON for an
/// extension's own rows, `{"type":"run","extension":"weather","input":"berlin","fields":{"view":"hourly"}}`,
/// and a URL for outsiders, `wicket://weather?input=berlin`, which carries no fields. `agent`,
/// Settings, Clipboard, Agent History and Setup have reserved targets. `agent` fills the input and never sends,
/// `clipboard` and `history` are the Clipboard and Agent History commands, and an empty
/// `extension`, as in a URL without one, is a root query.
struct Address: Codable, Sendable, Equatable {
  var extensionName: String?
  var input: String?
  var fields: [String: String]?
  var action: String?
  /// Spelled as a URL, or a host row that only shows what a pattern produced as such a URL would.
  /// Following a link is never a choice, so its request is not submitted. Never on the wire.
  var link = false
  /// In-memory actions can request that the current selection survive submission.
  var keepsSelection = false
  private var push: Bool?
  var keepsPreviousScreen: Bool {
    get { push == true }
    set { push = newValue ? true : nil }
  }
  /// An item or control to select when opening the destination.
  var focus: String?
  private var hideForRun: Bool?
  var background: Bool { hideForRun == true }
  private var requiredFields: [String]?
  var require: [String] { requiredFields ?? [] }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case extensionName = "extension"
    case input, fields, action, focus, push
    case hideForRun = "background"
    case requiredFields = "require"
  }
  var runsInBackground: Bool { !link && action != nil && background }

  func missingFields(in fields: [String: String]) -> [String] {
    require.filter { fields[$0]?.allSatisfy(\.isWhitespace) != false }
  }
  static let schemes = ["wicket", "wicket-dev"]
  static let reserved = ["agent", "settings", "clipboard", "history", "onboarding"]

  init(
    extensionName: String? = nil, input: String? = nil, fields: [String: String]? = nil,
    action: String? = nil, focus: String? = nil,
    link: Bool = false,
    background: Bool = false, require: [String] = [], push: Bool = false
  ) {
    self.extensionName = extensionName
    self.input = input
    self.fields = fields
    self.action = action
    self.focus = focus
    self.link = link
    hideForRun = background ? true : nil
    requiredFields = require.isEmpty ? nil : require
    keepsPreviousScreen = push
  }
  /// The address of an extension by its ID, `extension:weather`.
  init(
    id: String, input: String? = nil, fields: [String: String]? = nil, action: String? = nil,
    focus: String? = nil,
    link: Bool = false,
    background: Bool = false
  ) {
    self.init(
      extensionName: id.hasPrefix("extension:") ? String(id.dropFirst("extension:".count)) : id,
      input: input, fields: fields, action: action, focus: focus, link: link, background: background)
  }
  /// Links may supply input and a selection but cannot set fields or submit an action.
  init?(url: URL) {
    guard let scheme = url.scheme?.lowercased(), Self.schemes.contains(scheme),
      let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { return nil }
    let name = (parts.host ?? "").isEmpty ? parts.path.trimmingCharacters(in: ["/"]) : parts.host!
    self.init(
      extensionName: name,
      input: parts.queryItems?.first { $0.name == "input" }?.value,
      focus: parts.queryItems?.first { $0.name == "focus" }?.value, link: true)
  }

  /// The host's name for the target: a reserved name, an extension ID, or nil for the root.
  var targetID: String? {
    guard let name = extensionName, !name.isEmpty else { return nil }
    if Self.reserved.contains(name.lowercased()) { return name.lowercased() }
    return name.hasPrefix("extension:") ? name : "extension:" + name
  }

  var linkComponents: URLComponents {
    var url = URLComponents()
    url.scheme = Self.schemes[0]
    url.encodedHost = (extensionName ?? "").addingPercentEncoding(withAllowedCharacters: .urlHostAllowed)
    let items = [("input", input), ("focus", focus)].compactMap { name, value in
      value.map { URLQueryItem(name: name, value: $0) }
    }
    if !items.isEmpty { url.queryItems = items }
    return url
  }
}

enum ActionTone: String, Codable, Sendable {
  case destructive
}

/// What Return, a button or a menu item does. Every row carries one, including the host's own, so one
/// dispatcher serves all of them and a row's ID is only its identity. An optional `title` names it in
/// menus in place of the kind's own label.
struct RowAction: Codable, Sendable, Equatable {
  enum Kind: Sendable, Equatable {
    case open(URL)
    case copy(String, concealed: Bool = false)
    case paste(String, concealed: Bool = false)
    case run(Address)
    /// Show an existing file or folder in Finder. Nothing is opened or run.
    case reveal(URL)
    /// Host only, never decoded: send the text to the agent as a question.
    case send(String)
    /// Host only, never decoded: ask about the current screen.
    case ask
    // Host-only actions on the existing turn, never decoded from an extension.
    case showTurn(AgentActivity)
    case cancelTurn
    case dismissTurn
    /// Host only, never decoded: show this Markdown as its own page, an item's detail, with the item's
    /// own action as a row at its end, exactly as parsed. Escape returns.
    case detail(String, action: Row? = nil)
    /// Host only: advance a field on the visible command page.
    case field(String)
    /// Host only, never decoded: copy or paste the clipboard history's image with this ID, read when it runs.
    case clip(String, paste: Bool)
    /// Host only, never decoded: record a row's hotkey (Set Hotkey…), or with `record` false remove it.
    case hotkey(HotkeyTarget?, record: Bool)
    /// Host-only confirmation shown as a page before the follow-on action is dispatched.
    indirect case confirm(ConfirmationContent, then: RowAction)
    case decideConfirmation(Bool)
    case showConfirmationDetails(Bool)
    case clearAgentHistory
    case loginItems
    case save(setting: String, values: [String: String])
    case removeExtension(String, trash: Bool)
    case restoreExtension(String)
    // Host notice actions, never decoded.
    case checkForUpdates
    case dismissNotice
  }
  var kind: Kind
  var title: String?
  var tone: ActionTone?

  init(_ kind: Kind, title: String? = nil, tone: ActionTone? = nil) {
    self.kind = kind
    self.title = title
    self.tone = tone
  }
  static func open(_ url: URL, title: String? = nil) -> Self { Self(.open(url), title: title) }
  static func copy(_ text: String, title: String? = nil) -> Self { Self(.copy(text), title: title) }
  static func paste(_ text: String, title: String? = nil) -> Self { Self(.paste(text), title: title) }
  static func run(_ address: Address, title: String? = nil) -> Self { Self(.run(address), title: title) }
  static func reveal(_ url: URL, title: String? = nil) -> Self { Self(.reveal(url), title: title) }
  static func send(_ text: String) -> Self { Self(.send(text)) }
  /// Fill the input with the text and send nothing.
  static func agent(_ text: String, title: String? = nil) -> Self {
    .run(Address(extensionName: "agent", input: text), title: title)
  }

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case type, url, text, title, paste, concealed, setting, values, tone
    case extensionName = "extension"
  }
  init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    title = try c.decodeIfPresent(String.self, forKey: .title)
    tone = try c.decodeIfPresent(ActionTone.self, forKey: .tone)
    let type = try c.decode(String.self, forKey: .type)
    let options: [String] =
      switch type {
      case "run": Address.CodingKeys.allCases.map(\.stringValue)
      case "open", "reveal": [CodingKeys.url.stringValue]
      case "copy", "paste": [CodingKeys.text.stringValue, CodingKeys.concealed.stringValue]
      case "ask": [CodingKeys.text.stringValue]
      case "save": [CodingKeys.setting.stringValue, CodingKeys.values.stringValue]
      default: []
      }
    ExtensionWarnings.check(decoder, names: Set(options + ["type", "title", "tone"]))
    switch type {
    case "open":
      let url = try c.decode(URL.self, forKey: .url)
      kind = Address(url: url).map(Kind.run) ?? .open(url)
    case "reveal": kind = .reveal(try c.decode(URL.self, forKey: .url))
    case "copy", "paste":
      let text = try c.decode(String.self, forKey: .text)
      let concealed = try c.decodeIfPresent(Bool.self, forKey: .concealed) ?? false
      kind = type == "copy" ? .copy(text, concealed: concealed) : .paste(text, concealed: concealed)
    case "save":
      guard !c.contains(.extensionName) else {
        throw DecodingError.dataCorruptedError(
          forKey: .extensionName, in: c, debugDescription: "Save can only target its own extension")
      }
      kind = .save(
        setting: try c.decode(String.self, forKey: .setting),
        values: try c.decode([String: String].self, forKey: .values))
    case "run":
      let address = try Address(from: decoder)
      if address.action?.allSatisfy(\.isWhitespace) == true {
        throw DecodingError.dataCorrupted(
          .init(codingPath: decoder.codingPath, debugDescription: "Expected an action name"))
      }
      if address.action == nil, address.background || !address.require.isEmpty {
        ExtensionWarnings.add("A run needs an action to use background or require", to: decoder)
      }
      kind = .run(address)
    case "ask": kind = Self.agent(try c.decode(String.self, forKey: .text)).kind
    default:
      throw DecodingError.dataCorruptedError(
        forKey: .type, in: c, debugDescription: "Unknown action type: \(type)")
    }
  }
  func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encodeIfPresent(title, forKey: .title)
    try c.encodeIfPresent(tone, forKey: .tone)
    switch kind {
    case .open(let url):
      try c.encode("open", forKey: .type)
      try c.encode(url, forKey: .url)
    case .reveal(let url):
      try c.encode("reveal", forKey: .type)
      try c.encode(url, forKey: .url)
    case .copy(let text, let concealed), .paste(let text, let concealed):
      if case .copy = kind {
        try c.encode("copy", forKey: .type)
      } else {
        try c.encode("paste", forKey: .type)
      }
      try c.encode(text, forKey: .text)
      if concealed { try c.encode(true, forKey: .concealed) }
    case .run(let address) where !address.link && address.targetID == "agent":
      try c.encode("ask", forKey: .type)
      try c.encode(address.input ?? "", forKey: .text)
    case .run(let address) where address.link:
      try c.encode("open", forKey: .type)
      try c.encode(address.linkComponents.string ?? "wicket://", forKey: .url)
    case .run(let address):
      try c.encode("run", forKey: .type)
      try address.encode(to: encoder)
    case .send(let text):
      try c.encode("send", forKey: .type)
      try c.encode(text, forKey: .text)
    case .showTurn:
      try c.encode("showTurn", forKey: .type)
    case .cancelTurn:
      try c.encode("cancelTurn", forKey: .type)
    case .dismissTurn:
      try c.encode("dismissTurn", forKey: .type)
    case .ask:
      try c.encode("ask", forKey: .type)
    case .detail(let text, _):
      try c.encode("detail", forKey: .type)
      try c.encode(text, forKey: .text)
    case .field(let name):
      try c.encode("field", forKey: .type)
      try c.encode(name, forKey: .text)
    case .clip(let id, let paste):
      try c.encode("clip", forKey: .type)
      try c.encode(id, forKey: .text)
      try c.encode(paste, forKey: .paste)
    case .hotkey(let target, let record):
      try c.encode(record ? "setHotkey" : "removeHotkey", forKey: .type)
      try c.encodeIfPresent(target?.description, forKey: .text)
    case .confirm:
      try c.encode("confirm", forKey: .type)
    case .decideConfirmation:
      try c.encode("decideConfirmation", forKey: .type)
    case .showConfirmationDetails:
      try c.encode("showConfirmationDetails", forKey: .type)
    case .clearAgentHistory:
      try c.encode("clearAgentHistory", forKey: .type)
    case .loginItems:
      try c.encode("loginItems", forKey: .type)
    case .save(let setting, let values):
      try c.encode("save", forKey: .type)
      try c.encode(setting, forKey: .setting)
      try c.encode(values, forKey: .values)
    case .removeExtension(_, let trash):
      try c.encode(trash ? "trashExtension" : "removeExtension", forKey: .type)
    case .restoreExtension:
      try c.encode("restoreExtension", forKey: .type)
    case .checkForUpdates:
      try c.encode("checkForUpdates", forKey: .type)
    case .dismissNotice:
      try c.encode("dismissNotice", forKey: .type)
    }
  }
}

/// What an `open` or `reveal` may touch, checked when the action runs rather than when a view is decoded,
/// so one vanished or unsafe file refuses only its own action and never the whole view.
enum OpenPolicy {
  static func allowed(_ url: URL) -> Bool {
    // System Settings panes too, so an extension can send the user to the permission it needs.
    guard url.isFileURL else {
      return ["http", "https", "mailto", "x-apple.systempreferences"].contains(url.scheme?.lowercased() ?? "")
    }
    let file = url.resolvingSymlinksInPath()
    let ext = file.pathExtension.lowercased()
    guard
      !["command", "pkg", "mpkg", "dmg", "sh", "bash", "zsh", "py", "js", "scpt", "applescript", "workflow"]
        .contains(ext)
    else { return false }
    var directory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: file.path, isDirectory: &directory) else { return false }
    return directory.boolValue || !FileManager.default.isExecutableFile(atPath: file.path)
  }
  /// Revealing selects an item in Finder and runs nothing, so any existing file or folder will do.
  static func revealable(_ url: URL) -> Bool {
    url.isFileURL && FileManager.default.fileExists(atPath: url.path)
  }
  /// Why an open or reveal must do nothing, or nil when it may run.
  static func refusal(_ action: RowAction) -> String? {
    switch action.kind {
    case .open(let url) where !allowed(url):
      guard url.isFileURL else {
        return "Wicket opens only http, https, mailto, System Settings and wicket links"
      }
      return revealable(url) ? "Wicket does not open scripts, installers or executables" : missing
    case .reveal(let url) where !revealable(url): return url.isFileURL ? missing : "Reveal needs a file"
    default: return nil
    }
  }
  private static let missing = "This file no longer exists"
}
