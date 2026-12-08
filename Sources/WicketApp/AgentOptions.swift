import Foundation

struct AgentConfiguration: Codable, Equatable, Sendable {
  enum AnswerRetention: Int, Codable, CaseIterable, Sendable {
    case immediately = 0
    case fifteenSeconds = 15
    case thirtySeconds = 30
    case oneMinute = 60
    case fiveMinutes = 300
    case never = -1

    init(from decoder: any Decoder) throws {
      let seconds = try decoder.singleValueContainer().decode(Int.self)
      // Earlier steps (3, 10 and 15 min) keep a long wait instead of making the whole file invalid.
      guard let retention = Self(rawValue: [180, 600, 900].contains(seconds) ? 300 : seconds) else {
        throw DecodingError.dataCorrupted(
          .init(codingPath: decoder.codingPath, debugDescription: "\(seconds)"))
      }
      self = retention
    }

    var label: String {
      switch self {
      case .immediately: "Immediately"
      case .never: "Never"
      default: rawValue < 60 ? "\(rawValue) s" : "\(rawValue / 60) min"
      }
    }
  }
  var agent: AgentID = .claude
  /// Each agent's own choices by key, as saved under `agent.options.<id>`, so switching agents loses
  /// none. A key not saved takes the agent's default (`AgentOptions.resolved`).
  var options: [AgentID: [String: String]] = [:]
  var streamAnswers = true
  var answerRetention = AnswerRetention.oneMinute
  /// The size answers are drawn at, which the instructions state. It is General's Text size, set
  /// when a question is sent, and never saved under `agent`.
  var textSize = Configuration.TextSize.medium
  init() {}

  /// The selected agent's saved choice for `key`.
  subscript(option key: String) -> String? {
    get { options[agent]?[key] }
    set {
      options[agent, default: [:]][key] = newValue
      if options[agent]?.isEmpty == true { options[agent] = nil }
    }
  }
  var model: String? {
    get { self[option: "model"] }
    set { self[option: "model"] = newValue }
  }
  var effort: String? {
    get { self[option: "effort"] }
    set { self[option: "effort"] = newValue }
  }
  var mode: String? {
    get { self[option: "mode"] }
    set { self[option: "mode"] = newValue }
  }
  var speed: String? {
    get { self[option: "speed"] }
    set { self[option: "speed"] = newValue }
  }

  /// Where earlier versions saved the selected agent's choices: beside `name`. They still read as that
  /// agent's, and the next write moves them under `options` (`ConfigurationFile`).
  static let legacyKeys = ["model", "effort", "mode", "speed"]
  enum CodingKeys: String, CodingKey {
    case agent = "name"
    case answerRetention = "answerRetentionSeconds"
    case options, streamAnswers, model, effort, mode, speed
  }
  init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    agent = try c.decodeIfPresent(AgentID.self, forKey: .agent) ?? .claude
    options = try c.decodeIfPresent([AgentID: [String: String]].self, forKey: .options) ?? [:]
    for key in [CodingKeys.model, .effort, .mode, .speed] where self[option: key.rawValue] == nil {
      self[option: key.rawValue] = try c.decodeIfPresent(String.self, forKey: key)
    }
    streamAnswers = try c.decodeIfPresent(Bool.self, forKey: .streamAnswers) ?? true
    answerRetention = try c.decodeIfPresent(AnswerRetention.self, forKey: .answerRetention) ?? answerRetention
  }
  func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(agent, forKey: .agent)
    try c.encode(streamAnswers, forKey: .streamAnswers)
    try c.encode(answerRetention, forKey: .answerRetention)
    let saved = options.filter { !$0.value.isEmpty }
    if !saved.isEmpty { try c.encode(saved, forKey: .options) }
  }
}

/// A model a CLI offers, as its own listing reports it.
struct AgentModel: Codable, Hashable, Sendable {
  var id: String
  var name: String
  /// The reasoning efforts it supports.
  var efforts: [String]
  /// Whether it has a fast speed.
  var fast: Bool
  init(id: String, name: String? = nil, efforts: [String] = [], fast: Bool = false) {
    self.id = id
    self.name = name ?? id
    self.efforts = efforts
    self.fast = fast
  }
}

/// A setting an ACP agent declares for its session, as its `configOptions` report it.
struct AgentConfigOption: Codable, Equatable, Sendable {
  struct Choice: Codable, Equatable, Sendable {
    var value: String
    var name: String
    var description: String?
  }
  var id: String
  var name: String
  var description: String?
  /// `model`, `mode`, `thought_level` or `speed` for the ones Settings shows; others stay the agent's.
  var category: String?
  var currentValue: String?
  var choices: [Choice] = []
  /// A session mode from before config options, shown as Settings shows a mode option.
  var isLegacyMode = false
}
extension AgentConfigOption {
  private enum CodingKeys: String, CodingKey {
    case id, name, description, category, currentValue, choices, isLegacyMode
  }
  init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    name = try c.decode(String.self, forKey: .name)
    description = try c.decodeIfPresent(String.self, forKey: .description)
    category = try c.decodeIfPresent(String.self, forKey: .category)
    currentValue = try c.decodeIfPresent(String.self, forKey: .currentValue)
    choices = try c.decodeIfPresent([Choice].self, forKey: .choices) ?? []
    isLegacyMode = try c.decodeIfPresent(Bool.self, forKey: .isLegacyMode) ?? false
  }
}

/// What an agent reported it offers and when, saved per agent so Settings has names before the next
/// report: a direct CLI's model listing, or an ACP agent's config options.
struct AgentCatalog: Codable, Equatable, Sendable {
  var models: [AgentModel] = []
  var configOptions: [AgentConfigOption] = []
  /// Saved options that produced `configOptions`, so plain-file `config.json` edits trigger a re-probe.
  var forOptions: [String: String]?
  var updated: Double
  init(
    models: [AgentModel] = [], configOptions: [AgentConfigOption] = [],
    forOptions: [String: String]? = nil, updated: Double = Date().timeIntervalSince1970
  ) {
    self.models = models
    self.configOptions = configOptions
    self.forOptions = forOptions
    self.updated = updated
  }
  private enum CodingKeys: String, CodingKey { case models, configOptions, forOptions, updated }
  init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    models = try c.decodeIfPresent([AgentModel].self, forKey: .models) ?? []
    configOptions = try c.decodeIfPresent([AgentConfigOption].self, forKey: .configOptions) ?? []
    forOptions = try c.decodeIfPresent([String: String].self, forKey: .forOptions)
    updated = try c.decode(Double.self, forKey: .updated)
  }
  var isFresh: Bool { Date().timeIntervalSince1970 - updated < 3600 }
}

/// The choices Settings offers and the values a turn uses: curated for Claude and ChatGPT from their CLIs'
/// model listings, and as declared for an ACP agent.
enum AgentOptions {
  struct Choice: Sendable {
    let title: String
    let value: String
    let available: Bool
  }
  /// Largest to smallest. Settings stores the tier, so a turn always takes its newest model.
  static let tiers: [AgentID: [String]] = [
    .claude: ["Fable", "Opus", "Sonnet", "Haiku"], .codex: ["Astra", "Sol", "Terra", "Luna"],
  ]
  /// What a turn uses for a key the user never chose.
  private static let defaults: [AgentID: [String: String]] = [
    .claude: ["model": "sonnet", "effort": "low", "mode": "auto", "speed": "off"],
    .codex: ["model": "terra", "effort": "low", "mode": "agent", "speed": "off"],
  ]
  private static let modes: [AgentID: [(value: String, description: String)]] = [
    .claude: [
      ("default", "Asks before edits and commands that need approval."),
      ("acceptEdits", "Allows edits and common file commands."),
      ("auto", "Automatically approves or blocks actions."),
      ("bypassPermissions", "Bypasses Claude’s permission checks."),
    ],
    .codex: [
      ("read-only", "Read-only sandbox. Asks for more access."),
      ("workspace-write", "Workspace edits. Asks for more access."),
      ("agent", "Can auto-approve access beyond the sandbox."),
      ("agent-full-access", "Full Mac access. No sandbox or prompts."),
    ],
  ]
  /// Settings' action for an agent option: its own namespace, so no key an agent declares can take the
  /// name of one of Settings' own actions.
  static let actionPrefix = "option:"
  /// The ACP config option categories Settings shows.
  private static let shownCategories: Set = ["model", "mode", "thought_level", "speed"]

  /// The value a turn uses for `key`, as saved or by default; nil for a key the agent has no default for.
  static func resolved(_ settings: AgentConfiguration, key: String) -> String? {
    settings[option: key] ?? defaults[settings.agent]?[key]
  }

  /// The newest model of a tier. Claude's alias is the tier name; ChatGPT's is the highest
  /// version of `gpt-<version>-<tier>`.
  static func latest(_ tier: String, in models: [AgentModel], agent: AgentID) -> AgentModel? {
    let tier = tier.lowercased()
    if agent == .claude { return models.first { $0.id == tier } }
    return models.filter { codexID($0.id, names: tier) }
      .sorted { $0.id.compare($1.id, options: .numeric) == .orderedDescending }.first
  }
  private static func codexID(_ id: String, names tier: String) -> Bool {
    id.lowercased().wholeMatch(of: /gpt-[0-9]+(\.[0-9]+)*-([a-z]+)/)?.output.2 == Substring(tier)
  }
  /// The tier a saved model stands for: the tier's own name, or for ChatGPT a version an earlier Wicket
  /// saved. Anything else, like Claude's `opus[1m]` or a pinned ID, is kept and sent as saved.
  static func tier(of model: String, agent: AgentID) -> String? {
    tiers[agent, default: []].map { $0.lowercased() }.first {
      model == $0 || agent == .codex && codexID(model, names: $0)
    }
  }
  /// The model this turn uses: the newest of the saved tier, or the saved ID.
  static func model(_ settings: AgentConfiguration, in models: [AgentModel]) -> AgentModel? {
    let saved = resolved(settings, key: "model") ?? ""
    guard let tier = tier(of: saved, agent: settings.agent) else { return models.first { $0.id == saved } }
    return latest(tier, in: models, agent: settings.agent)
  }
  /// What a Codex turn names. A tier takes its newest listed model; nil when the listing has none, or
  /// without a listing for a bare tier, which is no Codex model. Another saved ID is sent as saved.
  static func codexModel(_ settings: AgentConfiguration, in models: [AgentModel]) -> String? {
    let saved = resolved(settings, key: "model") ?? ""
    guard let tier = tier(of: saved, agent: .codex) else { return saved }
    return latest(tier, in: models, agent: .codex)?.id ?? (models.isEmpty && tier != saved ? saved : nil)
  }
  static func choices(_ models: [AgentModel], key: String, for settings: AgentConfiguration)
    -> [Choice]
  {
    let agent = settings.agent
    let chosen = model(settings, in: models)
    switch key {
    case "model":
      // Before a listing arrives every tier is offered, so the choices don't change as it loads.
      return tiers[agent, default: []].map { title in
        Choice(
          title: title, value: title.lowercased(),
          available: models.isEmpty || latest(title, in: models, agent: agent) != nil)
      }
    case "effort":
      let known = chosen?.efforts ?? models.flatMap(\.efforts)
      return zip(["Low", "Medium", "High", "X high"], ["low", "medium", "high", "xhigh"]).map {
        Choice(title: $0, value: $1, available: known.contains($1))
      }
    case "mode":
      return zip(["Ask", "Edits", "Auto", "Full"], modes[agent, default: []])
        .map { Choice(title: $0, value: $1.value, available: true) }
    default:
      return [
        Choice(title: "Regular", value: "off", available: true),
        Choice(title: "Fast", value: "on", available: chosen?.fast == true),
      ]
    }
  }
  static func modeDescription(for settings: AgentConfiguration) -> String? {
    let mode = resolved(settings, key: "mode")
    return modes[settings.agent]?.first { $0.value == mode }?.description
  }
  /// Whether Settings offers Fast: the chosen model has it, or a value is already saved.
  static func offersFast(_ settings: AgentConfiguration, models: [AgentModel]) -> Bool {
    model(settings, in: models)?.fast == true || settings.speed != nil
  }

  /// The selected agent's own settings as Settings ▸ Agent shows them, each acting as `option:<key>`.
  static func fields(_ settings: AgentConfiguration, catalog: AgentCatalog?) -> [Field] {
    switch AgentDescriptor.find(settings.agent)?.kind {
    case .claude, .codex:
      let models = catalog?.models ?? []
      return [
        field("Model", key: "model", settings, models),
        field("Reasoning effort", key: "effort", settings, models),
        field("Permissions", key: "mode", settings, models, description: modeDescription(for: settings)),
      ] + (offersFast(settings, models: models) ? [field("Speed", key: "speed", settings, models)] : [])
    case .acp:
      return (catalog?.configOptions ?? []).compactMap { field($0, settings) }
    case nil:
      return []
    }
  }

  /// Saved ACP option keys the agent's latest catalog no longer offers, or whose saved value is no longer
  /// offered in Settings: Settings offers a one-click reset so a removed option can't block every turn.
  static func staleKeys(_ settings: AgentConfiguration, catalog: AgentCatalog?) -> [String] {
    guard case .acp = AgentDescriptor.find(settings.agent)?.kind, let catalog,
      let saved = settings.options[settings.agent], !saved.isEmpty
    else { return [] }
    let byID = Dictionary(
      catalog.configOptions.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    return saved.keys.sorted().filter { key in
      guard let option = byID[key], let value = saved[key] else { return true }
      return !option.choices.contains { $0.value == value }
    }
  }

  /// Every choice shows what the next turn uses: an unsaved one its default, a model its tier, and a model
  /// the agent pinned (like `opus[1m]`) itself, until a tier is chosen.
  private static func field(
    _ title: String, key: String, _ settings: AgentConfiguration, _ models: [AgentModel],
    description: String? = nil
  ) -> Field {
    var options = choices(models, key: key, for: settings).map { item in
      Field.Option(item.value, label: item.title, enabled: item.available)
    }
    var value = resolved(settings, key: key) ?? ""
    if key == "model", let tier = tier(of: value, agent: settings.agent) { value = tier }
    let detail: String?
    if let selected = options.first(where: { $0.value == value }) {
      if selected.enabled {
        detail = description
      } else if key == "model" ? !models.isEmpty : model(settings, in: models) != nil {
        let model = resolved(settings, key: "model") ?? ""
        let target =
          key == "model"
          ? settings.agent.title
          : tier(of: model, agent: settings.agent)?.capitalized ?? model.singleLineInput
        detail = "\(selected.label) isn’t available for \(target)."
      } else {
        detail = description
      }
    } else {
      let saved = value.singleLineInput
      options.append(.init(value, label: "Saved: " + saved, enabled: false))
      detail = "“\(saved)” isn’t offered in Settings."
    }
    return Field(
      name: key, type: .choice, label: title, description: detail, options: options, value: value,
      action: actionPrefix + key)
  }

  /// An ACP option Settings shows, with the selected choice's description. Its field name is namespaced
  /// like its action; an ID outside the page's name grammar is left to the agent's own default.
  private static func field(_ option: AgentConfigOption, _ settings: AgentConfiguration) -> Field? {
    guard !option.choices.isEmpty, option.category.map(shownCategories.contains) == true,
      option.id.wholeMatch(of: /[A-Za-z0-9_.-]{1,56}/) != nil
    else { return nil }
    var options = option.choices.map { Field.Option($0.value, label: $0.name) }
    let value = settings[option: option.id] ?? option.currentValue
    let selected = option.choices.first { $0.value == value }
    if let value, selected == nil {
      options.append(.init(value, label: "Saved: " + value.singleLineInput, enabled: false))
    }
    return Field(
      name: "option." + option.id, type: .choice, label: option.name,
      description: selected?.description ?? option.description, options: options, value: value,
      action: actionPrefix + option.id)
  }
}
