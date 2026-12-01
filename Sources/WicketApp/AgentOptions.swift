import Foundation

struct AgentConfiguration: Codable, Equatable, Sendable {
  enum Agent: String, Codable, CaseIterable, Sendable {
    case claude, codex
    var title: String { self == .claude ? "Claude" : "ChatGPT" }
  }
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
  var agent: Agent = .claude
  var model: String?
  var effort: String?
  var mode: String?
  var speed: String?
  var streamAnswers = true
  var answerRetention = AnswerRetention.oneMinute
  /// The size answers are drawn at, which the instructions state. It is General's Text size, set
  /// when a question is sent, and never saved under `agent`.
  var textSize = Configuration.TextSize.medium
  init() {}
  enum CodingKeys: String, CodingKey {
    case agent = "name"
    case answerRetention = "answerRetentionSeconds"
    case model, effort, mode, speed, streamAnswers
  }
  init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    agent = try c.decodeIfPresent(Agent.self, forKey: .agent) ?? .claude
    model = try c.decodeIfPresent(String.self, forKey: .model)
    effort = try c.decodeIfPresent(String.self, forKey: .effort)
    mode = try c.decodeIfPresent(String.self, forKey: .mode)
    speed = try c.decodeIfPresent(String.self, forKey: .speed)
    streamAnswers = try c.decodeIfPresent(Bool.self, forKey: .streamAnswers) ?? true
    answerRetention = try c.decodeIfPresent(AnswerRetention.self, forKey: .answerRetention) ?? answerRetention
  }
  var permissionMode: String { mode ?? (agent == .claude ? "auto" : "agent") }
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

/// What a CLI listed and when, saved per agent so Settings has names before the next listing.
struct AgentCatalog: Codable, Equatable, Sendable {
  var models: [AgentModel]
  var updated: Double
  init(models: [AgentModel], updated: Double = Date().timeIntervalSince1970) {
    self.models = models
    self.updated = updated
  }
  var isFresh: Bool { Date().timeIntervalSince1970 - updated < 3600 }
}

/// The choices Settings offers and the values a turn uses, from a CLI's own model listing.
enum AgentOptions {
  struct Choice: Sendable {
    let title: String
    let value: String
    let available: Bool
  }
  /// Largest to smallest. Settings stores the tier, so a turn always takes its newest model.
  static let tiers: [AgentConfiguration.Agent: [String]] = [
    .claude: ["Fable", "Opus", "Sonnet", "Haiku"], .codex: ["Astra", "Sol", "Terra", "Luna"],
  ]
  private static let modes: [AgentConfiguration.Agent: [(value: String, description: String)]] = [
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

  /// The newest model of a tier. Claude's alias is the tier name; ChatGPT's is the highest
  /// version of `gpt-<version>-<tier>`.
  static func latest(_ tier: String, in models: [AgentModel], agent: AgentConfiguration.Agent)
    -> AgentModel?
  {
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
  static func tier(of model: String, agent: AgentConfiguration.Agent) -> String? {
    tiers[agent, default: []].map { $0.lowercased() }.first {
      model == $0 || agent == .codex && codexID(model, names: $0)
    }
  }
  static func defaultModel(agent: AgentConfiguration.Agent) -> String {
    agent == .claude ? "sonnet" : "terra"
  }
  /// The model this turn uses: the newest of the saved tier, or the saved ID.
  static func model(_ settings: AgentConfiguration, in models: [AgentModel]) -> AgentModel? {
    let agent = settings.agent
    let saved = settings.model ?? defaultModel(agent: agent)
    guard let tier = tier(of: saved, agent: agent) else { return models.first { $0.id == saved } }
    return latest(tier, in: models, agent: agent)
  }
  /// What a Codex turn names. A tier takes its newest listed model; nil when the listing has none, or
  /// without a listing for a bare tier, which is no Codex model. Another saved ID is sent as saved.
  static func codexModel(_ settings: AgentConfiguration, in models: [AgentModel]) -> String? {
    let saved = settings.model ?? defaultModel(agent: .codex)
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
    modes[settings.agent]?.first { $0.value == settings.permissionMode }?.description
  }

  /// The value a turn uses for `key`, as saved or by default.
  static func resolved(_ settings: AgentConfiguration, key: String, models: [AgentModel]) -> String {
    switch key {
    case "mode": settings.permissionMode
    case "effort": settings.effort ?? "low"
    case "speed": settings.speed ?? "off"
    default: settings.model ?? defaultModel(agent: settings.agent)
    }
  }
  /// Each agent's most restrictive mode, for a run of the agent not configured now. Settings' labels do
  /// not carry across safely: Codex's workspace write lets scripts change files without asking, and the
  /// user's Claude allow rules broaden Claude's Ask. These only read, so a reopened run never gets
  /// more than the user chose.
  static let readOnly: [AgentConfiguration.Agent: String] = [.claude: "plan", .codex: "read-only"]
  /// Whether Settings offers Fast: the chosen model has it, or a value is already saved.
  static func offersFast(_ settings: AgentConfiguration, models: [AgentModel]) -> Bool {
    model(settings, in: models)?.fast == true || settings.speed != nil
  }
}
