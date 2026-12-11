import CryptoKit
import Foundation

/// Finding an installed CLI, checking its login and starting it. Wicket bundles nothing and keeps
/// no credentials: if the agent's CLI is installed and signed in, it works.
enum AgentCLI {
  static func executable(_ agent: AgentID, in environment: [String: String] = Launch.environment()) throws
    -> URL
  {
    guard let descriptor = AgentDescriptor.find(agent) else {
      throw AgentFailure(AgentDescriptor.unknown(agent))
    }
    guard let cli = Launch.which(descriptor.executable, in: environment) else {
      throw AgentFailure("\(descriptor.notInstalled). \(descriptor.installHint)")
    }
    return cli
  }

  static func installed(_ agent: AgentID) -> Bool {
    AgentDescriptor.find(agent).map { Launch.which($0.executable) != nil } ?? false
  }

  static func environment(
    for agent: AgentID, inheriting base: [String: String] = ProcessInfo.processInfo.environment
  ) -> [String: String] {
    var environment = Launch.environment(base)
    // Claude Code can export this as 0, making the next CLI wait for every MCP connector at startup.
    if AgentDescriptor.find(agent)?.kind == .claude {
      environment.removeValue(forKey: "MCP_CONNECTION_NONBLOCKING")
    }
    return environment
  }

  /// `notChecked` is an agent with no status command to ask (`AgentDescriptor.signInStatus`): it counts as
  /// connected until a turn finds it signed out.
  enum SignIn: Sendable { case signedIn, signedOut, unknown, notChecked }

  /// The CLI's own status command, with no model call. The launcher uses the last available result
  /// without waiting for this check.
  static func signIn(_ agent: AgentID) async -> SignIn {
    guard let descriptor = AgentDescriptor.find(agent) else { return .unknown }
    guard let arguments = descriptor.signInStatus else { return .notChecked }
    guard let cli = try? executable(agent) else { return .unknown }
    return await signIn(cli, arguments: arguments)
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

  /// What Wicket tells the agent: the bundled `agent-instructions.md` with the page reference and
  /// placeholders filled in, then the owner's `instructions.md` if it has text. The canvas is described
  /// as the user sees it: the answer card's width, the answer area's cap and the page's scaled body size.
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

  /// Starts the CLI in `folder`, continuing `resume` if given.
  @MainActor
  static func connect(
    _ settings: AgentConfiguration, folder: URL, resume: String?, log: AgentLog,
    environment: [String: String] = ProcessInfo.processInfo.environment, instructionTemplate: String? = nil
  ) throws -> any AgentConnection {
    let agent = settings.agent
    guard let descriptor = AgentDescriptor.find(agent) else {
      throw AgentFailure(AgentDescriptor.unknown(agent))
    }
    let environment = Self.environment(for: agent, inheriting: environment)
    let cli = try executable(agent, in: environment)
    let instructions = instructions(
      in: folder, textSize: settings.textSize, environment: environment,
      instructionTemplate: instructionTemplate)
    switch descriptor.kind {
    case .claude:
      let arguments = ClaudeTranslator.arguments(for: settings, resume: resume, instructions: instructions)
      return try link(
        ClaudeTranslator(), [cli.path] + arguments, descriptor, settings, folder, environment, log)
    case .codex:
      return try link(
        CodexTranslator(folder: folder, resume: resume, settings: settings, instructions: instructions),
        [cli.path] + CodexTranslator.arguments, descriptor, settings, folder, environment, log)
    case .acp(let arguments):
      var environment = environment
      var promptInstructions = instructions
      // OpenCode takes system instructions as a file its inline config names. A config the environment
      // already carries is the user's and stays: the instructions then lead the first prompt.
      if agent == .opencode, !instructions.isEmpty, environment["OPENCODE_CONFIG_CONTENT"] == nil {
        environment["OPENCODE_CONFIG_CONTENT"] = try writeOpenCodeInstructions(
          instructions, folder: folder, environment: environment)
        promptInstructions = ""
      }
      return try link(
        ACPTranslator(
          descriptor: descriptor, folder: folder, resume: resume, settings: settings,
          instructions: promptInstructions),
        [cli.path] + arguments, descriptor, settings, folder, environment, log)
    }
  }

  private static func writeOpenCodeInstructions(
    _ instructions: String, folder: URL, environment: [String: String]
  ) throws -> String {
    let directory = Edition.current.privateDirectory(environment: environment)
    let path = folder.resolvingSymlinksInPath().standardizedFileURL.path
    let key = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
    let file = directory.appending(path: "opencode-instructions-\(key).md")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data(instructions.utf8).write(to: file, options: .atomic)
    return String(decoding: try JSONEncoder().encode(["instructions": [file.path]]), as: UTF8.self)
  }

  @MainActor
  private static func link<T: Translator>(
    _ translator: T, _ command: [String], _ descriptor: AgentDescriptor, _ settings: AgentConfiguration,
    _ folder: URL, _ environment: [String: String], _ log: AgentLog
  ) throws -> AgentLink<T> {
    let run = log.begin(settings, command: command, folder: folder)
    do {
      return AgentLink(
        translator, name: descriptor.product,
        lines: try JSONLines(command: command, folder: folder, environment: environment, log: run), log: run)
    } catch {
      run.note("END", "failed to start", detail: "failed to start: \(error.localizedDescription)")
      run.close()
      throw error
    }
  }
}
