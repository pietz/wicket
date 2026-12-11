import Foundation

/// A tool or permission question the agent raised, for the native confirmation card.
struct AgentPermission: Identifiable, Equatable, Sendable {
  enum Kind: String, Sendable { case edit, read, execute, delete, other }
  /// The CLI's request ID, kept as sent so the reply can echo it.
  let id: JSONValue
  var title: String
  var kind: Kind
  var paths: [String] = []
  var command: String?
  /// What the CLI sent, for Show details.
  var raw: JSONValue = .null

  /// The user's answer. A turn being cancelled settles what is still open as `cancelled`, which a
  /// protocol without that answer sends as a denial.
  enum Decision: Equatable, Sendable { case allow, deny, cancelled }
}

/// What AgentSession needs from a CLI, whichever CLI it is.
enum AgentEvent: Equatable, Sendable {
  /// The CLI's own ID of the conversation, to resume it later.
  case session(String)
  /// Answer text. A new `message` ID starts a new message of the answer.
  case text(String, message: String)
  /// A tool started or moved on; the title says what it does.
  case tool(String)
  case permission(AgentPermission)
  /// The turn ended, or was cancelled.
  case finished(cancelled: Bool)
  case failed(String)
  /// The CLI no longer has the session it was asked to resume; the message is its own.
  case sessionMissing(String)
  /// The CLI said something that shows nothing, such as a command's output: it is still working.
  case activity
  /// The agent's settings as it reported them during the turn, for Settings to offer next.
  case catalog(AgentCatalog)
  /// The CLI said it isn't signed in. The turn still ends with its own `failed`.
  case signedOut
}

/// One running CLI. Everything it says arrives as events; a turn ends with `finished` or `failed`.
@MainActor
protocol AgentConnection: AnyObject {
  var onEvent: (AgentEvent) -> Void { get set }
  func prompt(_ text: String, settings: AgentConfiguration)
  func decide(_ id: JSONValue, _ decision: AgentPermission.Decision)
  func cancel()
  /// Ends the process, with the reason it is let go for when the run's log has no other ending.
  func stop(_ reason: String) async
}

/// What a translator answers with: events for the session and lines for the CLI.
struct Step {
  var events: [AgentEvent] = []
  var send: [JSONValue] = []
}

/// How to ask a CLI for its models without a model call.
struct Listing: Sendable {
  let arguments: [String]
  let send: [JSONValue]
  /// The models, if this message is the answer.
  let models: @Sendable (JSONValue) -> [AgentModel]?
}

/// One CLI's protocol, as a state machine with no process, timer or UI: each message in gives the
/// events and reply lines out, so recorded traffic can test it. How the process starts is `AgentCLI`'s.
protocol Translator {
  /// Lines to write when the process starts.
  mutating func start() -> Step
  mutating func prompt(_ text: String, settings: AgentConfiguration) -> Step
  mutating func receive(_ message: JSONValue) -> Step
  mutating func decide(_ id: JSONValue, _ decision: AgentPermission.Decision) -> Step
  mutating func cancel() -> Step
}

/// Joins a translator to its process.
@MainActor
final class AgentLink<T: Translator>: AgentConnection {
  var onEvent: (AgentEvent) -> Void = { _ in }
  private var translator: T
  /// The CLI as a failure names it: "Codex exited (status 1)".
  private let name: String
  private let lines: JSONLines
  private let log: AgentLog.Run?
  private var cancelling = false
  private var ended = false

  init(_ translator: T, name: String, lines: JSONLines, log: AgentLog.Run? = nil) {
    self.translator = translator
    self.name = name
    self.lines = lines
    self.log = log
    lines.onMessage = { [weak self] message in
      guard let self else { return }
      let step = self.translator.receive(message)
      apply(step.events.isEmpty ? Step(events: [.activity], send: step.send) : step)
    }
    lines.onClose = { [weak self] reason in
      guard let self else { return }
      emit(cancelling ? .finished(cancelled: true) : .failed("\(name) \(reason)"))
    }
    apply(self.translator.start())
  }
  func prompt(_ text: String, settings: AgentConfiguration) {
    cancelling = false
    apply(translator.prompt(text, settings: settings))
  }
  func decide(_ id: JSONValue, _ decision: AgentPermission.Decision) {
    apply(translator.decide(id, decision))
  }
  func cancel() {
    cancelling = true
    log?.note("CANCEL", "requested")
    apply(translator.cancel())
  }
  func stop(_ reason: String) async {
    await lines.stop()
    end("stopped", detail: reason)
    log?.close()
  }
  private func apply(_ step: Step) {
    for line in step.send { lines.send(line) }
    for event in step.events { emit(event) }
  }
  private func emit(_ event: AgentEvent) {
    switch event {
    case .finished(let cancelled): end(cancelled ? "cancelled" : "finished")
    case .failed(let message), .sessionMissing(let message): end("failed", detail: "failed: \(message)")
    default: break
    }
    onEvent(event)
  }
  /// The first ending is the run's: a stop after a finished turn adds nothing.
  private func end(_ outcome: StaticString, detail: String? = nil) {
    guard !ended else { return }
    ended = true
    log?.note("END", outcome, detail: detail)
  }
}
