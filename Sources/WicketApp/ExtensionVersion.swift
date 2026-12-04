import Foundation

struct ExtensionVersion: Decodable, Sendable, Equatable {
  let rawValue: String

  init?(_ raw: String) {
    let number = "(?:0|[1-9][0-9]*)"
    let prerelease = "(?:\(number)|[0-9]*[A-Za-z-][0-9A-Za-z-]*)"
    let build = "[0-9A-Za-z-]+"
    let pattern =
      "\\A\(number)\\.\(number)\\.\(number)"
      + "(?:-\(prerelease)(?:\\.\(prerelease))*)?(?:\\+\(build)(?:\\.\(build))*)?\\z"
    guard raw.range(of: pattern, options: .regularExpression) != nil else { return nil }
    rawValue = raw
  }

  init(from decoder: any Decoder) throws {
    let value = try decoder.singleValueContainer()
    guard let version = Self(try value.decode(String.self)) else {
      throw DecodingError.dataCorruptedError(
        in: value, debugDescription: "version must be a semantic version")
    }
    self = version
  }

  func precedes(_ other: Self) -> Bool {
    func identifiers(_ version: String) -> [Substring] {
      let parts = version.prefix(while: { $0 != "+" }).split(separator: "-", maxSplits: 1)
      // A release sorts after every prerelease identifier.
      return parts[0].split(separator: ".") + (parts.count == 1 ? ["~"] : parts[1].split(separator: "."))
    }
    func order(_ value: Substring) -> (Int, Substring) {
      (value.allSatisfy(\.isNumber) ? value.count : .max, value)
    }
    return identifiers(rawValue).lexicographicallyPrecedes(identifiers(other.rawValue)) {
      order($0) < order($1)
    }
  }
}
