import Foundation

struct AgentConfiguration: Codable, Equatable, Sendable {
  enum Agent: String, Codable, CaseIterable, Sendable {
    case claude, codex
    var title: String { self == .claude ? "Claude" : "ChatGPT" }
  }
  enum AnswerRetention: Int, Codable, CaseIterable, Sendable {
    case immediately = 0
    case thirtySeconds = 30
    case oneMinute = 60
    case threeMinutes = 180
    case fiveMinutes = 300
    case tenMinutes = 600
    case fifteenMinutes = 900
    case never = -1

    var label: String {
      switch self {
      case .immediately: "Immediately"
      case .thirtySeconds: "30 s"
      case .never: "Never"
      default: "\(rawValue / 60) min"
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
  /// Smallest to largest. Settings stores the tier, so a turn always takes its newest model.
  static let tiers: [AgentConfiguration.Agent: [String]] = [
    .claude: ["Haiku", "Sonnet", "Opus", "Fable"], .codex: ["Luna", "Terra", "Sol", "Astra"],
  ]
  static let modes: [AgentConfiguration.Agent: [String]] = [
    .claude: ["default", "acceptEdits", "auto", "bypassPermissions"],
    .codex: ["read-only", "workspace-write", "agent", "agent-full-access"],
  ]

  /// The newest model of a tier. Claude's alias is the tier name; ChatGPT's is the highest
  /// version whose ID names the tier.
  static func latest(_ tier: String, in models: [AgentModel], agent: AgentConfiguration.Agent)
    -> AgentModel?
  {
    let tier = tier.lowercased()
    if agent == .claude { return models.first { $0.id == tier } }
    return models.filter { names(tier, $0.id) }
      .sorted { $0.id.compare($1.id, options: .numeric) == .orderedDescending }.first
  }
  private static func names(_ tier: String, _ id: String) -> Bool {
    id.lowercased().split(whereSeparator: { !$0.isLetter }).contains(Substring(tier))
  }
  /// The tier a saved model belongs to: its own name, an alias like `opus[1m]`, or a versioned ID
  /// saved by an earlier version or by the agent.
  static func tier(of model: String, agent: AgentConfiguration.Agent) -> String? {
    tiers[agent, default: []].map { $0.lowercased() }.first { names($0, model) }
  }
  static func defaultModel(agent: AgentConfiguration.Agent) -> String {
    agent == .claude ? "sonnet" : "terra"
  }
  /// The model this turn uses. Claude gets the saved value as is, an alias or an exact ID; ChatGPT gets
  /// the newest model of the saved tier, also for a version an earlier Wicket saved.
  static func model(_ settings: AgentConfiguration, in models: [AgentModel]) -> AgentModel? {
    let agent = settings.agent
    let saved = settings.model ?? defaultModel(agent: agent)
    let exact = models.first { $0.id == saved }
    if agent == .claude, let exact { return exact }
    return tier(of: saved, agent: agent).flatMap { latest($0, in: models, agent: agent) } ?? exact
  }
  /// What a Codex turn names: its tier's newest listed model, or the saved ID. Nil leaves the choice to
  /// Codex, since a bare tier name is not a Codex model.
  static func codexModel(_ settings: AgentConfiguration, in models: [AgentModel]) -> String? {
    if let id = model(settings, in: models)?.id { return id }
    let saved = settings.model ?? defaultModel(agent: .codex)
    return tier(of: saved, agent: .codex) == saved ? nil : saved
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
      return zip(["Low", "Medium", "High", "Extra high"], ["low", "medium", "high", "xhigh"]).map {
        Choice(title: $0, value: $1, available: known.contains($1))
      }
    case "mode":
      return zip(["Supervised", "Auto-accept edits", "Auto", "Full access"], modes[agent, default: []])
        .map { Choice(title: $0, value: $1, available: true) }
    default:
      return [
        Choice(title: "Regular", value: "off", available: true),
        Choice(title: "Fast", value: "on", available: chosen?.fast == true),
      ]
    }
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
  /// user's Claude allow rules broaden Claude's Supervised. These only read, so a reopened run never gets
  /// more than the user chose.
  static let readOnly: [AgentConfiguration.Agent: String] = [.claude: "plan", .codex: "read-only"]
  /// Whether Settings offers Fast: the chosen model has it, or a value is already saved.
  static func offersFast(_ settings: AgentConfiguration, models: [AgentModel]) -> Bool {
    model(settings, in: models)?.fast == true || settings.speed != nil
  }
}
