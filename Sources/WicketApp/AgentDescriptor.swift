import Foundation

/// An agent as `config.json` and Agent History name it. Open, so an ID this version doesn't know (saved
/// by a newer Wicket or typed by hand) still reads and the file stays valid.
struct AgentID: RawRepresentable, Hashable, Codable, CodingKeyRepresentable, Sendable,
  ExpressibleByStringLiteral, CustomStringConvertible
{
  let rawValue: String
  init(rawValue: String) { self.rawValue = rawValue }
  init(stringLiteral value: String) { rawValue = value }
  var description: String { rawValue }

  static let claude: AgentID = "claude"
  static let codex: AgentID = "codex"
  static let antigravity: AgentID = "antigravity"
  static let opencode: AgentID = "opencode"
  static let pi: AgentID = "pi"

  /// The name in the interface: a known agent's title, or the ID as saved.
  var title: String { AgentDescriptor.find(self)?.title ?? rawValue }
}

/// What Wicket knows about one agent: its names, its CLI and the protocol it speaks. Behavior that
/// differs by protocol switches on `kind`, and only in the agent core (`AgentCLI`, `AgentDiscovery`,
/// `AgentOptions`).
struct AgentDescriptor: Equatable, Sendable {
  enum Kind: Equatable, Sendable {
    case claude, codex
    /// Speaks the Agent Client Protocol when started with these arguments.
    case acp(arguments: [String])
  }
  let id: AgentID
  let title: String
  /// The CLI behind the name in the interface.
  let product: String
  /// How a sentence names the CLI: "ChatGPT uses the Codex CLI".
  let cli: String
  let executable: String
  /// The Terminal command that signs the CLI in.
  let signIn: String
  let installHint: String
  let kind: Kind

  static let claude = AgentDescriptor(
    id: .claude, title: "Claude", product: "Claude Code", cli: "Claude Code", executable: "claude",
    signIn: "claude auth login", installHint: "Install it, then run claude auth login in Terminal.",
    kind: .claude)
  static let codex = AgentDescriptor(
    id: .codex, title: "ChatGPT", product: "Codex", cli: "the Codex CLI", executable: "codex",
    signIn: "codex login", installHint: "Install it, then run codex login in Terminal.", kind: .codex)
  /// In Settings' order, which is also the order the first launch picks an installed one in.
  static let all = [
    claude, codex,
    AgentDescriptor(
      id: .antigravity, title: "Antigravity", product: "Antigravity CLI", cli: "the Antigravity CLI",
      executable: "agy", signIn: "agy", installHint: "Install it, then run agy in Terminal to sign in.",
      kind: .acp(arguments: ["acp"])),
    AgentDescriptor(
      id: .opencode, title: "OpenCode", product: "OpenCode", cli: "the OpenCode CLI", executable: "opencode",
      signIn: "opencode auth login", installHint: "Install it, then run opencode auth login in Terminal.",
      kind: .acp(arguments: ["acp"])),
    AgentDescriptor(
      id: .pi, title: "Pi", product: "pi-acp", cli: "pi-acp", executable: "pi-acp", signIn: "pi",
      installHint: "Install pi and pi-acp, then run pi in Terminal to sign in.", kind: .acp(arguments: [])),
  ]
  static func find(_ id: AgentID) -> AgentDescriptor? { all.first { $0.id == id } }

  var usesCLI: String { "\(title) uses \(cli)" }
  var notInstalled: String { "\(usesCLI), which isn’t installed" }
  var notSignedIn: String { "\(usesCLI), which isn’t signed in" }
  var signInHint: String { "Run \(signIn) in Terminal." }
  /// What a turn that failed because the CLI is signed out says.
  var signedOut: String { "\(notSignedIn). \(signInHint)" }
  /// Which protocol a saved session belongs to: a session from one never resumes over the other.
  var protocolTag: String {
    if case .acp = kind { "acp" } else { "direct" }
  }
  /// The CLI's own sign-in status command, which makes no model call. An ACP agent has none: it says it
  /// needs a sign-in when a session starts.
  var signInStatus: [String]? {
    switch kind {
    case .claude: ["auth", "status", "--json"]
    case .codex: ["login", "status"]
    case .acp: nil
    }
  }
  var supportsOfflineSignInCheck: Bool { signInStatus != nil }

  /// Why an ID this version doesn't know can't run.
  static func unknown(_ id: AgentID) -> String {
    "Wicket doesn’t know the agent “\(id.rawValue)”. Choose another in Settings ▸ Agent."
  }
}
