import Foundation

struct ExtensionManifest: Decodable, Sendable, Equatable {
  /// The version of this contract the manifest is written for; absent means 1. A newer one is read
  /// before any other key, so it says which Wicket it needs instead of failing as broken.
  let contract: Int
  /// The contract this Wicket reads. Raise it only for a change an older Wicket would misread.
  static let currentContract = 3
  /// For a local copy of a built-in, this is the version it was based on.
  let version: ExtensionVersion?
  let name: String
  /// One line on what it does, for Settings.
  let description: String?
  let keyword: String?
  /// The program that answers the command.
  let command: [String]?
  let icon: String?
  let color: UInt32?
  private let match: MatchPattern?
  /// A pattern takes the place of a named command page unless the manifest also declares a keyword.
  var hasCommandPage: Bool { match == nil || keyword != nil }
  let fallback: Bool
  /// Offer recently used grid items first when browsing without a query.
  let recentItems: Bool
  let submitFields: Bool
  /// A known list read once for name matches at the root and static command views.
  let items: [Row]?
  enum Mode: String, Decodable, Sendable { case live, submit, items }
  let mode: Mode
  let fields: [Field]
  var inputField: Field? { fields.first { $0.type == .text } }
  var warnings: [String] = []
  /// Values the user sets in Settings, kept in config.json and sent in every `request.settings`.
  let settings: [ExtensionSetting]
  /// The macOS permissions its program needs, which Wicket checks before running it
  /// (`Permissions.gate`).
  let permissions: [Permission]

  private struct MatchPattern: Sendable, Equatable {
    let pattern: String
    // NSRegularExpression is immutable and thread-safe.
    let regex: NSRegularExpression

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.pattern == rhs.pattern }
  }

  /// Recover the readable metadata even if the rest of a local manifest needs repair.
  struct Header: Decodable {
    let name: String?
    let contract: Int?
    let version: ExtensionVersion?

    init(from decoder: any Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      name = try? c.decode(String.self, forKey: .name)
      contract = try? c.decodeIfPresent(Int.self, forKey: .contract) ?? 1
      version = try? c.decode(ExtensionVersion.self, forKey: .version)
    }
  }

  static let maxSearchFields = 3

  private enum CodingKeys: String, CodingKey, CaseIterable {
    case name, description, keyword, command, icon, color, match, fallback, items, mode, fields, features,
      settings, permissions, contract, version, recentItems, submitFields
  }
  enum ContractError: Error, CustomStringConvertible {
    case newer(Int)
    case older(Int)
    case unsupported([String])

    static let newerPhrase = "needs a newer Wicket"
    static let olderProgramPhrase = "needs updating to contract 3"
    var description: String {
      switch self {
      case .newer(let contract):
        "This extension \(Self.newerPhrase): it is written for extension contract \(contract), and this Wicket reads contract \(ExtensionManifest.currentContract). Update Wicket to use it."
      case .older(let contract):
        "This extension uses contract \(contract) and \(Self.olderProgramPhrase). Follow Migration in extension-contract.md."
      case .unsupported(let features):
        "This extension \(Self.newerPhrase) for: \(features.joined(separator: ", "))."
      }
    }
  }
  init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    contract = try c.decodeIfPresent(Int.self, forKey: .contract) ?? 1
    guard contract >= 1 else {
      throw DecodingError.dataCorruptedError(
        forKey: .contract, in: c, debugDescription: "contract is a whole number from 1")
    }
    // Report the version before keys from another contract can look like misspellings.
    if contract > Self.currentContract { throw ContractError.newer(contract) }
    if contract == 2 || contract == 1 && c.contains(.command) { throw ContractError.older(contract) }
    command = try c.decodeIfPresent([String].self, forKey: .command)
    let features = try c.decodeIfPresent([String].self, forKey: .features) ?? []
    if !features.isEmpty { throw ContractError.unsupported(features) }
    ExtensionWarnings.check(decoder, CodingKeys.self)
    name = try c.decode(String.self, forKey: .name)
    version = try c.decodeIfPresent(ExtensionVersion.self, forKey: .version)
    description = try c.decodeIfPresent(String.self, forKey: .description)
    keyword = try c.decodeIfPresent(String.self, forKey: .keyword)
      .flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
    icon = try c.decodeIfPresent(String.self, forKey: .icon)
    if c.contains(.color), try !c.decodeNil(forKey: .color) {
      color = (try? c.decode(String.self, forKey: .color)).flatMap(UInt32.init(hexRGB:))
      if color == nil { warnings.append("Expected #RRGGBB for color. Using an automatic icon color.") }
    } else {
      color = nil
    }
    let pattern = try c.decodeIfPresent(String.self, forKey: .match)
    fallback = try c.decodeIfPresent(Bool.self, forKey: .fallback) ?? false
    submitFields = try c.decodeIfPresent(Bool.self, forKey: .submitFields) ?? false
    recentItems = try c.decodeIfPresent(Bool.self, forKey: .recentItems) ?? false
    items = try c.decodeIfPresent([Row].self, forKey: .items)
    fields = try c.decodeIfPresent([Field].self, forKey: .fields) ?? []
    mode = try c.decodeIfPresent(Mode.self, forKey: .mode) ?? (command == nil ? .items : .live)
    if c.contains(.mode), mode != .items, !fields.contains(where: { $0.type == .text }) {
      warnings.append("Mode \(mode.rawValue) needs a text field")
    }
    settings = try c.decodeIfPresent([ExtensionSetting].self, forKey: .settings) ?? []
    let declared = try c.decodeIfPresent([String].self, forKey: .permissions) ?? []
    permissions = declared.compactMap(Permission.init(rawValue:))
    guard permissions.count == declared.count, Set(declared).count == declared.count,
      command != nil || declared.isEmpty
    else {
      throw DecodingError.dataCorruptedError(
        forKey: .permissions, in: c,
        debugDescription:
          "permissions need a command and are distinct names from: \(Permission.allCases.map(\.rawValue).joined(separator: ", "))"
      )
    }
    let names = fields.map(\.name)
    guard fields.filter(\.inSearchBar).count <= Self.maxSearchFields,
      Set(names).count == names.count,
      fields.allSatisfy({
        $0.inSearchBar && $0.validInManifest && $0.default == nil && $0.optional == nil
          && $0.hidden == nil && $0.validation == nil
      })
    else {
      throw DecodingError.dataCorruptedError(
        forKey: .fields, in: c,
        debugDescription:
          "Fields need unique names, descriptions and valid type options, with no default and at most \(Self.maxSearchFields) text or number fields"
      )
    }
    let settingNames = settings.map(\.name)
    guard Set(settingNames).count == settingNames.count, settings.allSatisfy(\.valid),
      command != nil || settings.allSatisfy({ $0.list != nil })
    else {
      throw DecodingError.dataCorruptedError(
        forKey: .settings, in: c,
        debugDescription:
          "Settings need unique names, descriptions and valid fields. Scalar settings need a program.")
    }
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw DecodingError.dataCorruptedError(forKey: .name, in: c, debugDescription: "Name must be nonempty")
    }
    if let command {
      guard !command.isEmpty, command.allSatisfy({ !$0.contains("\0") }), !command[0].isEmpty else {
        throw DecodingError.dataCorruptedError(
          forKey: .command, in: c, debugDescription: "Command is a nonempty argv array without NULs")
      }
    } else {
      guard items != nil || settings.contains(where: { $0.list?.item != nil }) else {
        throw DecodingError.dataCorruptedError(
          forKey: .command, in: c, debugDescription: "A manifest needs a command, items or both")
      }
      guard pattern == nil, !fallback, mode == .items else {
        throw DecodingError.dataCorruptedError(
          forKey: .command, in: c,
          debugDescription: "match, fallback and modes other than items need a command")
      }
    }
    if let items, !Row.validIDs(items) {
      throw DecodingError.dataCorruptedError(forKey: .items, in: c, debugDescription: Row.invalidIDs)
    }
    if let pattern {
      guard pattern.utf8.count <= NSRegularExpression.manifestLimit,
        let regex = try? NSRegularExpression(pattern: pattern)
      else {
        throw DecodingError.dataCorruptedError(
          forKey: .match, in: c, debugDescription: "Invalid match regular expression (maximum 512 bytes)")
      }
      match = MatchPattern(pattern: pattern, regex: regex)
    } else {
      match = nil
    }
  }

  func matches(_ input: String) -> Bool { match?.regex.matchesWithinLimits(input) == true }
}

extension NSRegularExpression {
  /// The longest pattern a manifest can declare, in UTF-8 bytes.
  static let manifestLimit = 512

  /// A manifest's pattern runs on the main actor against what the user types or saves, so a slow pattern or
  /// a long value must not stall it: input over 4,096 bytes and a search past 5 ms count as no match.
  func matchesWithinLimits(_ input: String) -> Bool {
    guard input.utf8.count <= 4096 else { return false }
    var found = false
    let deadline = ContinuousClock.now + .milliseconds(5)
    enumerateMatches(in: input, options: .reportProgress, range: NSRange(input.startIndex..., in: input)) {
      result, _, stop in
      if result != nil {
        found = true
        stop.pointee = true
      }
      if ContinuousClock.now > deadline { stop.pointee = true }
    }
    return found
  }
}
