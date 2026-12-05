import Foundation

extension AgentConfiguration.Agent {
  /// The CLI behind the name in the interface.
  var product: String { self == .claude ? "Claude Code" : "Codex" }
  var signIn: String { rawValue + (self == .claude ? " auth login" : " login") }
  var usesCLI: String { "\(title) uses \(self == .codex ? "the Codex CLI" : product)" }
  var notInstalled: String { "\(usesCLI), which isn’t installed" }
  var notSignedIn: String { "\(usesCLI), which isn’t signed in" }
  var installHint: String { "Install it, then run \(signIn) in Terminal." }
  var signInHint: String { "Run \(signIn) in Terminal." }
  /// What a turn that failed because the CLI is signed out says.
  var signedOut: String { "\(notSignedIn). \(signInHint)" }
}

/// Finding an installed CLI, checking its login and starting it. Wicket bundles nothing and keeps
/// no credentials: if `claude` or `codex` is installed and signed in, it works.
enum AgentCLI {
  static func executable(
    _ agent: AgentConfiguration.Agent, in environment: [String: String] = Launch.environment()
  ) throws -> URL {
    guard let cli = Launch.which(agent.rawValue, in: environment) else {
      throw AgentFailure("\(agent.notInstalled). \(agent.installHint)")
    }
    return cli
  }

  static func installed(_ agent: AgentConfiguration.Agent) -> Bool { Launch.which(agent.rawValue) != nil }

  static func environment(
    for agent: AgentConfiguration.Agent,
    inheriting base: [String: String] = ProcessInfo.processInfo.environment
  ) -> [String: String] {
    var environment = Launch.environment(base)
    // Claude Code can export this as 0, making the next CLI wait for every MCP connector at startup.
    if agent == .claude { environment.removeValue(forKey: "MCP_CONNECTION_NONBLOCKING") }
    return environment
  }

  enum SignIn: Sendable { case signedIn, signedOut, unknown }

  /// The CLI's own status command, with no model call. The launcher uses the last available result
  /// without waiting for this check.
  static func signIn(_ agent: AgentConfiguration.Agent) async -> SignIn {
    guard let cli = try? executable(agent) else { return .unknown }
    return await signIn(
      cli, arguments: agent == .claude ? ["auth", "status", "--json"] : ["login", "status"])
  }

  static func signIn(_ cli: URL, arguments: [String]) async -> SignIn {
    guard
      let result = try? await Launch.capture(cli, arguments, in: .temporaryDirectory, limit: .seconds(8))
    else { return .unknown }
    let auth = try? JSONDecoder().decode(JSONValue.self, from: result.output)
    if auth?["loggedIn"] == .bool(false) { return .signedOut }
    if result.exit.isClean { return .signedIn }
    let lines = String(decoding: result.diagnostic, as: UTF8.self).split(whereSeparator: \.isNewline)
    return lines.contains("Not logged in") ? .signedOut : .unknown
  }

  /// What the agent is told once per conversation, as system or developer instructions: the bundled
  /// `agent-instructions.md` with the page reference and placeholders filled in, then the owner's
  /// `instructions.md` if it has text. The canvas is described as the user sees it: the answer card's width, the
  /// answer area's cap and the page's body size after text-size scaling.
  static func instructions(
    in folder: URL, textSize: Configuration.TextSize = .medium,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    instructionTemplate: String? = nil
  ) -> String {
    let executable = environment["WICKET_EXECUTABLE"] ?? Bundle.main.executableURL?.path ?? "Wicket"
    var base =
      instructionTemplate
      ?? (try? String(
        contentsOf: Bundle.wicket.url(forResource: "agent-instructions", withExtension: "md")!,
        encoding: .utf8)) ?? ""
    let components =
      (try? String(
        contentsOf: Bundle.wicket.url(forResource: "page-components", withExtension: "md")!,
        encoding: .utf8))?.trimmingCharacters(in: .newlines) ?? ""
    for (key, value) in [
      "{{components}}": components,
      "{{executable}}": executable, "{{folder}}": folder.path,
      "{{config}}": folder.appending(path: "config.json").path,
      "{{contract}}": folder.appending(path: "extension-contract.md").path,
      "{{extensions}}": folder.appending(path: "extensions").path,
      "{{width}}": "\(Int(PaletteLayout.pageWidth))",
      "{{height}}": "\(Int(PaletteLayout.answerMax))",
      "{{fontSize}}": "\(Int((PageMetrics.bodySize * textSize.scale).rounded()))",
    ] {
      base = base.replacingOccurrences(of: key, with: value)
    }
    let own =
      (try? String(contentsOf: folder.appending(path: "instructions.md"), encoding: .utf8))?
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return own.isEmpty ? base : base + "\n## The owner's additions\n\n" + own + "\n"
  }

  /// Starts the CLI in `folder`, continuing `resume` if given. A new conversation gets Wicket's
  /// instructions; a resumed one already has them.
  @MainActor
  static func connect(
    _ settings: AgentConfiguration, folder: URL, resume: String?, log: AgentLog,
    environment: [String: String] = ProcessInfo.processInfo.environment, instructionTemplate: String? = nil
  ) throws -> any AgentConnection {
    let agent = settings.agent
    let environment = Self.environment(for: agent, inheriting: environment)
    let cli = try executable(agent, in: environment)
    let instructions = instructions(
      in: folder, textSize: settings.textSize, environment: environment,
      instructionTemplate: instructionTemplate)
    switch agent {
    case .claude:
      return try link(ClaudeTranslator(), cli, settings, folder, resume, instructions, environment, log)
    case .codex:
      return try link(
        CodexTranslator(folder: folder, resume: resume, settings: settings, instructions: instructions), cli,
        settings, folder, resume, instructions, environment, log)
    }
  }
  @MainActor
  private static func link<T: Translator>(
    _ translator: T, _ cli: URL, _ settings: AgentConfiguration, _ folder: URL, _ resume: String?,
    _ instructions: String, _ environment: [String: String], _ log: AgentLog
  ) throws -> AgentLink<T> {
    let command = [cli.path] + T.arguments(for: settings, resume: resume, instructions: instructions)
    let run = log.begin(settings, command: command, folder: folder)
    do {
      return AgentLink(
        translator,
        lines: try JSONLines(command: command, folder: folder, environment: environment, log: run),
        log: run)
    } catch {
      run.note("END", "failed to start: \(error.localizedDescription)")
      run.close()
      throw error
    }
  }
}
