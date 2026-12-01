import Foundation

/// A field declared in a manifest or a command view. The surface decides which kinds it can draw.
struct Field: Codable, Sendable, Equatable {
  enum Kind: String, Codable, Sendable { case text, number, bool, choice }

  struct Validation: Codable, Sendable, Equatable {
    let pattern: String
    let message: String
    private let regex: NSRegularExpression

    private enum CodingKeys: String, CodingKey { case pattern, message }

    init(from decoder: any Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      pattern = try c.decode(String.self, forKey: .pattern)
      message = try c.decode(String.self, forKey: .message)
      guard !pattern.isEmpty, pattern.utf8.count <= NSRegularExpression.manifestLimit,
        let regex = try? NSRegularExpression(pattern: "\\A(?:\(pattern))\\z")
      else {
        throw DecodingError.dataCorruptedError(
          forKey: .pattern, in: c,
          debugDescription: "Expected a nonempty ICU regular expression (maximum 512 bytes)")
      }
      guard !message.allSatisfy(\.isWhitespace) else {
        throw DecodingError.dataCorruptedError(
          forKey: .message, in: c, debugDescription: "Expected a validation message")
      }
      self.regex = regex
    }

    func matches(_ text: String) -> Bool { regex.matchesWithinLimits(text) }

    static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.pattern == rhs.pattern && lhs.message == rhs.message
    }
  }

  struct Option: Codable, Sendable, Equatable {
    let value: String
    let label: String
    let requiresApp: String?
    let enabled: Bool

    init(_ value: String, label: String? = nil, requiresApp: String? = nil, enabled: Bool = true) {
      self.value = value
      self.label = label ?? value
      self.requiresApp = requiresApp
      self.enabled = enabled
    }

    private enum CodingKeys: String, CodingKey { case value, label, requiresApp }
    init(from decoder: any Decoder) throws {
      if let value = try? decoder.singleValueContainer().decode(String.self) {
        self.init(value)
      } else {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
          try c.decode(String.self, forKey: .value), label: try c.decode(String.self, forKey: .label),
          requiresApp: try c.decodeIfPresent(String.self, forKey: .requiresApp))
      }
    }
    func encode(to encoder: any Encoder) throws {
      if value == label && requiresApp == nil {
        var c = encoder.singleValueContainer()
        try c.encode(value)
      } else {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(value, forKey: .value)
        try c.encode(label, forKey: .label)
        try c.encodeIfPresent(requiresApp, forKey: .requiresApp)
      }
    }
  }

  enum Action: Codable, Sendable, Equatable {
    case automatic(Bool)
    case named(String)

    init(from decoder: any Decoder) throws {
      let c = try decoder.singleValueContainer()
      if let enabled = try? c.decode(Bool.self) {
        self = .automatic(enabled)
      } else {
        self = .named(try c.decode(String.self))
      }
    }
    func encode(to encoder: any Encoder) throws {
      var c = encoder.singleValueContainer()
      switch self {
      case .automatic(let enabled): try c.encode(enabled)
      case .named(let action): try c.encode(action)
      }
    }
  }

  var name: String
  let type: Kind
  var label: String?
  var description: String?
  var placeholder: String?
  var options: [Option]?
  var suggestions: [Option]?
  var `default`: String?
  var optional: Bool?
  var hidden: Bool?
  var min: Double?
  var max: Double?
  var step: Double?
  var value: String?
  var action: Action?
  var validation: Validation?
  /// Presentation-only overrides used by host views. The slider increment need not constrain stored values.
  var unsetLabel = "Unset"
  var sliderLabels: [String: String]?
  var sliderStep: Double?
  var sliderPercent = false
  /// Off where the value would read as noise beside the slider; VoiceOver still reads it.
  var showsSliderValue = true
  var usesNumberText = false
  var keyStepCommitDelay: Duration?

  var title: String { placeholder ?? description ?? name }
  var inSearchBar: Bool { type == .text || type == .number }

  func availableOptions(isAppInstalled: (String) -> Bool) -> [Option] {
    (options ?? []).filter { $0.requiresApp.map(isAppInstalled) ?? true }
  }

  private enum CodingKeys: String, CodingKey {
    case name, type, label, description, placeholder, options, suggestions, `default`, optional, hidden,
      min, max, step, value, action, validation
  }

  init(
    name: String, type: Kind, label: String? = nil, description: String? = nil,
    placeholder: String? = nil, options: [Option]? = nil,
    min: Double? = nil, max: Double? = nil, step: Double? = nil, value: String? = nil, action: Action? = nil
  ) {
    self.name = name
    self.type = type
    self.label = label
    self.description = description
    self.placeholder = placeholder
    self.options = options
    self.min = min
    self.max = max
    self.step = step
    self.value = value
    self.action = action
  }

  init(from decoder: any Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    name = try c.decode(String.self, forKey: .name)
    type = try c.decode(Kind.self, forKey: .type)
    label = try c.decodeIfPresent(String.self, forKey: .label)
    description = try c.decodeIfPresent(String.self, forKey: .description)
    placeholder = try c.decodeIfPresent(String.self, forKey: .placeholder)
    options = try c.decodeIfPresent([Option].self, forKey: .options)
    suggestions = try c.decodeIfPresent([Option].self, forKey: .suggestions)
    optional = try c.decodeIfPresent(Bool.self, forKey: .optional)
    hidden = try c.decodeIfPresent(Bool.self, forKey: .hidden)
    min = try c.decodeIfPresent(Double.self, forKey: .min)
    max = try c.decodeIfPresent(Double.self, forKey: .max)
    step = try c.decodeIfPresent(Double.self, forKey: .step)
    action = try c.decodeIfPresent(Action.self, forKey: .action)
    validation = try c.decodeIfPresent(Validation.self, forKey: .validation)
    self.default = try Self.readValue(.default, type: type, from: c)
    value = try Self.readValue(.value, type: type, from: c)
  }

  private static func readValue(
    _ key: CodingKeys, type: Kind, from c: KeyedDecodingContainer<CodingKeys>
  ) throws -> String? {
    switch try c.decodeIfPresent(JSONValue.self, forKey: key) {
    case .none, .null: return nil
    case .string(let text): return text
    case .number(let number) where type == .number && number.isFinite: return wire(number)
    case .bool(let enabled) where type == .bool: return String(enabled)
    default:
      throw DecodingError.dataCorruptedError(
        forKey: key, in: c, debugDescription: "Expected a string or a JSON value matching the field type")
    }
  }

  var validInManifest: Bool {
    valid && description?.allSatisfy(\.isWhitespace) == false && value == nil && action == nil
  }

  var valid: Bool {
    guard !name.allSatisfy(\.isWhitespace), validation == nil || type == .text else { return false }
    if type == .choice {
      guard let options, !options.isEmpty, Set(options.map(\.value)).count == options.count,
        options.allSatisfy({ !$0.value.isEmpty && !$0.label.isEmpty })
      else { return false }
    } else if options != nil {
      return false
    }
    if type == .number {
      guard min?.isFinite != false, max?.isFinite != false,
        step.map({ $0.isFinite && $0 > 0 && (min ?? 0) + $0 > (min ?? 0) }) != false
      else { return false }
      if let min, let max, !(min < max && (max - min).isFinite) { return false }
    } else if min != nil || max != nil || step != nil {
      return false
    }
    if let suggestions {
      guard type == .number, !suggestions.isEmpty,
        suggestions.allSatisfy({ canonical($0.value) != nil && !$0.label.isEmpty && $0.requiresApp == nil }),
        Set(suggestions.compactMap { canonical($0.value) }).count == suggestions.count
      else { return false }
    }
    return [self.default, value].compactMap { $0 }.allSatisfy {
      canonical($0) != nil && (optional == true && $0.isEmpty || validation?.matches($0) != false)
    }
  }

  /// A numeric setting may have been stored as a JSON number before it became a picker.
  func savedSettingText(_ saved: JSONValue?) -> String? {
    if case .number(let number) = saved, number.isFinite, type == .number || type == .choice {
      return Self.wire(number)
    }
    return saved?.string
  }

  func canonical(_ value: String) -> String? {
    switch type {
    case .text: return value
    case .bool: return value == "true" || value == "false" ? value : nil
    case .choice: return options?.contains { $0.value == value } == true ? value : nil
    case .number:
      guard let number = Self.number(value), min.map({ number >= $0 }) != false,
        max.map({ number <= $0 }) != false
      else { return nil }
      if let step {
        let start = min ?? 0
        if let decimalValue = Decimal(string: value, locale: Self.posixLocale),
          let decimalStart = Decimal(string: Self.wire(start), locale: Self.posixLocale),
          let decimalStep = Decimal(string: Self.wire(step), locale: Self.posixLocale),
          decimalStep > 0
        {
          var quotient = (decimalValue - decimalStart) / decimalStep
          guard !quotient.isNaN else { return nil }
          var rounded = Decimal()
          NSDecimalRound(&rounded, &quotient, 0, .plain)
          guard decimalStart + rounded * decimalStep == decimalValue else { return nil }
        } else {
          let index = (number - start) / step
          let tolerance = Swift.min(0.000_001, Swift.max(index.ulp, (start.ulp + number.ulp) / step) * 4)
          guard abs(index - index.rounded()) <= tolerance else { return nil }
        }
      }
      return Self.wire(number)
    }
  }

  private static let posixLocale = Locale(identifier: "en_US_POSIX")

  static func number(_ value: String) -> Double? {
    guard value.wholeMatch(of: /[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?/) != nil,
      let number = Double(value), number.isFinite
    else { return nil }
    return number
  }

  static func wire(_ number: Double) -> String {
    if number == 0 { return "0" }
    let parts = String(abs(number)).split(separator: "e")
    let mantissa = parts[0].split(separator: ".")
    let whole = String(mantissa[0])
    let fraction = mantissa.count == 2 && mantissa[1] != "0" ? String(mantissa[1]) : ""
    let digits = whole + fraction
    let position = whole.count + (parts.count == 2 ? Int(parts[1])! : 0)
    let sign = number < 0 ? "-" : ""
    if position <= 0 {
      return sign + "0." + String(repeating: "0", count: -position) + digits
    }
    if position >= digits.count {
      return sign + digits + String(repeating: "0", count: position - digits.count)
    }
    return sign + digits.prefix(position) + "." + digits.dropFirst(position)
  }
}
