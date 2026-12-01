import Foundation

enum ExtensionSetting: Decodable, Sendable, Equatable {
  case field(Field)
  case entries(SettingList)

  private enum Key: String, CodingKey { case type }
  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: Key.self)
    if try container.decode(String.self, forKey: .type) == "list" {
      self = .entries(try SettingList(from: decoder))
    } else {
      self = .field(try Field(from: decoder))
    }
  }
  var list: SettingList? { if case .entries(let list) = self { list } else { nil } }
  var name: String {
    switch self {
    case .field(let field): field.name
    case .entries(let list): list.name
    }
  }
  var valid: Bool {
    switch self {
    case .field(let field):
      field.validInManifest && field.optional == nil && field.hidden == nil && field.validation == nil
    case .entries(let list): list.valid
    }
  }
}

struct SettingList: Decodable, Sendable, Equatable {
  let name: String
  let description: String
  let fields: [Field]
  let item: JSONValue?
  var editable: Bool?
  var itemName: String?
  var label: String { description.components(separatedBy: " — ")[0] }
  var entryName: String { itemName ?? "Entry" }
  var editableFields: [Field] { fields.filter { $0.hidden != true } }
  var addable: Bool { editable != false && missingHidden([:]).isEmpty }

  func valuesForNewEntry(_ supplied: [String: String]) -> [String: String] {
    var values = supplied
    for field in fields where values[field.name] == nil {
      values[field.name] = field.default
      if values[field.name] == nil, field.hidden != true, field.type == .bool, field.optional != true {
        values[field.name] = "false"
      }
    }
    return values
  }

  /// The required hidden values `values` lacks or gets wrong; Settings can't supply them.
  func missingHidden(_ supplied: [String: String]) -> [String] {
    let values = valuesForNewEntry(supplied)
    return fields.filter { field in
      guard field.hidden == true, field.optional != true else { return false }
      guard let value = values[field.name], !value.allSatisfy(\.isWhitespace) else { return true }
      return field.canonical(value) == nil || field.validation?.matches(value) == false
    }.map(\.name)
  }

  var valid: Bool {
    let names = fields.map(\.name)
    guard !name.allSatisfy(\.isWhitespace), !name.contains("/"), !description.allSatisfy(\.isWhitespace),
      itemName?.allSatisfy(\.isWhitespace) != true, !fields.isEmpty, !names.contains("id"),
      Set(names).count == names.count,
      fields.allSatisfy(\.validInManifest)
    else { return false }
    let sample = Dictionary(uniqueKeysWithValues: names.map { ($0, "example") } + [("id", "example")])
    return item == nil || makeRow(sample) != nil
  }

  func accepts(_ values: [String: String]) -> Bool {
    acceptsTypes(values) && ruleProblem(values) == nil
  }

  func acceptsTypes(_ values: [String: String]) -> Bool {
    fields.allSatisfy { field in
      guard let value = values[field.name], !value.isEmpty else {
        return field.optional == true
      }
      return field.canonical(value) != nil && (field.optional == true || !value.allSatisfy(\.isWhitespace))
    }
  }

  func read(_ saved: JSONValue, keepingRuleFailures: Bool = false)
    -> (entries: [[String: String]], problems: [String])
  {
    guard case .array(let entries) = saved else { return ([], ["\(name) must be an array of entries"]) }
    var ids: Set<String> = []
    var valid: [[String: String]] = []
    var problems: [String] = []
    for (index, entry) in entries.enumerated() {
      guard case .object(let object) = entry else {
        problems.append("\(name) entry \(index + 1) must be an object")
        continue
      }
      let values = object.compactMapValues(\.string)
      guard let id = values["id"], !id.allSatisfy(\.isWhitespace),
        values.count == object.count, acceptsTypes(values), ids.insert(id).inserted
      else {
        problems.append("\(name) entry \(index + 1) needs a unique id and valid field values")
        continue
      }
      if let problem = ruleProblem(values) {
        problems.append("\(name) entry \(index + 1): \(problem.message)")
        if !keepingRuleFailures { continue }
      }
      valid.append(values)
    }
    return (valid, problems)
  }

  func title(_ values: [String: String]) -> String {
    item?["title"].string.map { substitute($0, values) }
      ?? editableFields.first(where: { $0.type == .text }).flatMap { values[$0.name] }
      ?? values["id"] ?? name
  }

  func ruleProblem(_ values: [String: String]) -> FormProblem? {
    for field in fields {
      if let rule = field.validation, let value = values[field.name], !value.isEmpty, !rule.matches(value) {
        return FormProblem(message: rule.message, field: field.hidden == true ? nil : field.name)
      }
    }
    return nil
  }

  func urlProblem(_ values: [String: String]) -> FormProblem? {
    for action in item?["actions"].array ?? [] where action["type"].string == "open" {
      guard let template = action["url"].string else { continue }
      let destination = substitute(template, values)
      guard let url = URL(string: destination, encodingInvalidCharacters: false),
        let scheme = url.scheme?.lowercased()
      else {
        return FormProblem(
          message: "Enter a complete URL, including its scheme.", field: urlField(for: template))
      }
      if ["http", "https"].contains(scheme), url.host()?.isEmpty != false {
        return FormProblem(message: "Enter a web URL with a host.", field: urlField(for: template))
      }
    }
    return nil
  }

  private func urlField(for template: String) -> String? {
    editableFields.first { template == "{\($0.name)}" }?.name
  }

  func row(_ values: [String: String]) -> Row? {
    guard ruleProblem(values) == nil, urlProblem(values) == nil else { return nil }
    return makeRow(values)
  }

  private func makeRow(_ values: [String: String]) -> Row? {
    guard case .object(var object)? = item, let id = values["id"] else { return nil }
    let icon = object["icon"]
    var refreshOnOpen: String?
    if case .object? = icon {
      guard let path = icon?["path"].string, path.hasPrefix("data:"),
        let action = icon?["refreshOnOpen"].string, !action.allSatisfy(\.isWhitespace)
      else { return nil }
      refreshOnOpen = action
      object["icon"] = .string(path)
    }
    let iconPath = object["icon"]?.string
    object = object.mapValues { substitute($0, values) }
    if let iconPath, iconPath.hasPrefix("data:") {
      let allowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
      let filenames = values.compactMapValues { $0.addingPercentEncoding(withAllowedCharacters: allowed) }
      object["icon"] = .string(substitute(iconPath, filenames))
    }
    object["id"] = .string(id)
    if case .array(let keywords)? = object["keywords"] {
      object["keywords"] = .array(keywords.filter { $0.string?.allSatisfy(\.isWhitespace) != true })
    }
    guard let data = try? JSONEncoder().encode(JSONValue.object(object)),
      var row = try? JSONDecoder().decode(Row.self, from: data)
    else { return nil }
    row.entryList = name
    if let refreshOnOpen {
      if case .open(let url) = row.actions.first?.kind,
        let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https"
      {
        row.iconRefreshAction = refreshOnOpen
      } else {
        row.icon = nil
      }
    }
    return row
  }

  private func substitute(_ value: JSONValue, _ values: [String: String]) -> JSONValue {
    switch value {
    case .string(let text): .string(substitute(text, values))
    case .array(let array): .array(array.map { substitute($0, values) })
    case .object(let object): .object(object.mapValues { substitute($0, values) })
    default: value
    }
  }

  private func substitute(_ text: String, _ values: [String: String]) -> String {
    var result = ""
    var start = text.startIndex
    for match in text.matches(of: /\{([^{}]+)\}/) {
      let name = String(match.1)
      result += text[start..<match.range.lowerBound]
      result += values[name] ?? (fields.contains { $0.name == name } ? "" : String(match.0))
      start = match.range.upperBound
    }
    return result + text[start...]
  }
}
