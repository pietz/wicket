import Foundation

/// What each agent offers, saved per agent: a direct CLI's models, asked without a model call, or the
/// options an ACP agent reported in a session (`ConfigurationStore.recordCatalog`).
@MainActor
enum AgentDiscovery {
  static func url(_ agent: AgentID, in folder: URL) -> URL {
    folder.appending(path: "agent-options-\(agent.rawValue).json")
  }
  /// Only a known agent's ID names a file: one typed into `config.json` could hold a path.
  static func save(_ catalog: AgentCatalog, agent: AgentID, in folder: URL) throws {
    guard AgentDescriptor.find(agent) != nil else { throw AgentFailure(AgentDescriptor.unknown(agent)) }
    try JSONEncoder().encode(catalog).write(to: url(agent, in: folder), options: .atomic)
  }
  static func load(_ agent: AgentID, in folder: URL) -> AgentCatalog? {
    guard AgentDescriptor.find(agent) != nil else { return nil }
    return try? JSONDecoder().decode(AgentCatalog.self, from: Data(contentsOf: url(agent, in: folder)))
  }

  /// How to ask the CLI for its models without a model call; nil for an ACP agent, whose options come
  /// with a session.
  static func listing(_ agent: AgentID) -> Listing? {
    switch AgentDescriptor.find(agent)?.kind {
    case .claude: ClaudeTranslator.listing
    case .codex: CodexTranslator.listing
    case .acp, nil: nil
    }
  }

  static func discover(_ agent: AgentID, timeout: Duration = .seconds(10)) async throws -> AgentCatalog {
    guard let listing = listing(agent) else {
      throw AgentFailure("\(agent.title) reports its settings only during a conversation.")
    }
    let environment = AgentCLI.environment(for: agent)
    let cli = try AgentCLI.executable(agent, in: environment)
    return AgentCatalog(
      models: try await models(
        command: [cli.path] + listing.arguments, listing: listing, timeout: timeout, environment: environment)
    )
  }

  /// Runs `command`, sends the listing request and waits for the answer. The process always stops.
  static func models(
    command: [String], listing: Listing, timeout: Duration,
    environment: [String: String] = Launch.environment()
  ) async throws -> [AgentModel] {
    let folder = FileManager.default.temporaryDirectory.appending(path: "wicket-options-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let lines = try JSONLines(command: command, folder: folder, environment: environment)
    let (found, sink) = AsyncThrowingStream<[AgentModel], any Error>.makeStream()
    lines.onMessage = { message in
      if let models = listing.models(message) {
        sink.yield(models)
        sink.finish()
      }
    }
    lines.onClose = { sink.finish(throwing: AgentFailure("The CLI " + $0)) }
    let deadline = Task {
      try? await Task.sleep(for: timeout)
      sink.finish(throwing: AgentFailure("Timed out listing models. Check the CLI and its login."))
    }
    for line in listing.send { lines.send(line) }
    do {
      defer { deadline.cancel() }
      for try await models in found {
        await lines.stop()
        guard !models.isEmpty else { throw AgentFailure("The CLI listed no models.") }
        return models
      }
      throw AgentFailure("The CLI ended without listing models.")
    } catch {
      await lines.stop()
      throw error
    }
  }
}
