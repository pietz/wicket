// Avoids Foundation, which would add about 10 ms to every keystroke.

/// The whole collection by category, or the best matches first when there is a query.
func answer(_ request: JSON?) -> String {
  let action = request?["action"]?.string ?? ""
  if request?["event"]?.string == "action", action != "submit" {
    return #"{"items":[{"id":"failed","title":"Unknown Emoji action.","actions":[]}]}"#
  }
  let copyFirst = request?["settings"]?["returnAction"]?.string == "copy"
  let collection = EmojiCollection()
  let query = Query(request?["fields"]?["query"]?.string ?? "")
  var items: [String] = []
  if query.phrase.isEmpty {
    var category: Range<Int>?
    for emoji in collection.emoji {
      let section = emoji.category == category ? nil : collection.text(emoji.category)
      category = emoji.category
      items.append(item(emoji, in: collection, section: section, copyFirst: copyFirst))
    }
  } else {
    // One bucket per rank keeps Unicode's order within it.
    var ranked = [[EmojiCollection.Entry]](repeating: [], count: Query.ranks)
    for emoji in collection.emoji {
      if let rank = query.rank(emoji, in: collection.folded) { ranked[rank].append(emoji) }
    }
    items = ranked.joined().map { item($0, in: collection, section: nil, copyFirst: copyFirst) }
  }
  return #"{"layout":"grid","items":["# + items.joined(separator: ",") + "]}"
}

/// The generated data needs no escaping. The symbol is a stable ID because Unicode never reassigns one.
private func item(
  _ emoji: EmojiCollection.Entry, in collection: EmojiCollection, section: String?, copyFirst: Bool
) -> String {
  let symbol = collection.text(emoji.symbol)
  let name = collection.text(emoji.name)
  let paste = #"{"type":"paste","text":"\#(symbol)"}"#
  let copy = #"{"type":"copy","text":"\#(symbol)"}"#
  let actions = copyFirst ? "\(copy),\(paste)" : "\(paste),\(copy)"
  let heading = section.map { #""section":"\#($0)","# } ?? ""
  return #"{"id":"\#(symbol)","icon":"\#(symbol)","title":"\#(name)",\#(heading)"actions":[\#(actions)]}"#
}

struct EmojiCollection {
  /// Byte ranges into the data.
  struct Entry {
    let category: Range<Int>
    let symbol: Range<Int>
    let name: Range<Int>
    /// Comma-separated words people type first for this emoji.
    let common: Range<Int>
    let keywords: Range<Int>
  }

  let emoji: [Entry]
  /// Same offsets as the original, see `fold`.
  let folded: [UInt8]
  private let bytes = Array(emojiData.utf8)

  init() {
    var entries: [Entry] = []
    var category = 0..<0
    for line in bytes.split(separator: UInt8(ascii: "\n")) {
      if line.starts(with: "# ".utf8) {
        category = line.startIndex + 2..<line.endIndex
        continue
      }
      let fields = line.split(separator: UInt8(ascii: "\t"), omittingEmptySubsequences: false).map(\.indices)
      entries.append(
        Entry(category: category, symbol: fields[0], name: fields[1], common: fields[2], keywords: fields[3]))
    }
    emoji = entries
    folded = bytes.map(fold)
  }

  func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }
}

/// Lowercases ASCII and reads hyphens and underscores as spaces.
private func fold(_ byte: UInt8) -> UInt8 {
  switch byte {
  case UInt8(ascii: "A")...UInt8(ascii: "Z"): byte | 0x20
  case UInt8(ascii: "-"), UInt8(ascii: "_"): UInt8(ascii: " ")
  default: byte
  }
}

private func isWordByte(_ byte: UInt8) -> Bool {
  switch byte {
  case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"), 0x80...: true
  default: false
  }
}

struct Query {
  let phrase: ArraySlice<UInt8>
  private let symbol: [Unicode.Scalar]?
  private let words: [ArraySlice<UInt8>]

  init(_ text: String) {
    // Keep a leading hyphen in "-1", but drop spaces and the colons of ":tada:".
    var text = Substring(text.lowercased())
    while text.first?.isWhitespace == true { text.removeFirst() }
    while text.last?.isWhitespace == true { text.removeLast() }
    if text.count > 2, text.first == ":" {
      text.removeFirst()
      if text.last == ":" { text.removeLast() }
    }
    // A pasted symbol may request text or emoji presentation, or specify neither.
    symbol =
      text.count == 1 && text.utf8.contains(where: { $0 >= 128 })
      ? Self.withoutPresentation(text) : nil
    phrase = text.utf8.map(fold)[...]
    words = phrase.split { !isWordByte($0) }
  }

  private static func withoutPresentation(_ text: some StringProtocol) -> [Unicode.Scalar] {
    text.unicodeScalars.filter { $0 != "\u{FE0E}" && $0 != "\u{FE0F}" }
  }

  static let ranks = 8

  /// Lower is better, nil is no match.
  func rank(_ emoji: EmojiCollection.Entry, in data: [UInt8]) -> Int? {
    let name = data[emoji.name]
    let common = data[emoji.common]
    if data[emoji.symbol] == phrase || name == phrase || lists(common, whole: true) { return 0 }
    if let symbol, data[emoji.symbol].first == phrase.first,
      Self.withoutPresentation(String(decoding: data[emoji.symbol], as: UTF8.self)) == symbol
    {
      return 0
    }
    if lists(common, whole: false) { return 1 }
    if matches(name, whole: true) { return 2 }
    if name.starts(with: phrase) { return 3 }
    if lists(data[emoji.keywords], whole: true) { return 4 }
    if matches(name, whole: false) { return 5 }
    if matches(data[emoji.name.lowerBound..<emoji.keywords.upperBound], whole: false) { return 6 }
    // "berry" finds Strawberry.
    if phrase.count > 2, find(phrase, in: name, whole: false, startsAfter: { _ in true }) { return 7 }
    return nil
  }

  /// The phrase equals, or starts, an entry of a comma-separated list.
  private func lists(_ list: ArraySlice<UInt8>, whole: Bool) -> Bool {
    find(phrase, in: list, whole: whole) { $0 == UInt8(ascii: ",") }
  }

  /// Every typed word equals, or starts, some word of the text.
  private func matches(_ text: ArraySlice<UInt8>, whole: Bool) -> Bool {
    !words.isEmpty && words.allSatisfy { find($0, in: text, whole: whole) { !isWordByte($0) } }
  }

  /// Finds a needle at the start of the text or after a boundary, and before one too when `whole`.
  private func find(
    _ needle: ArraySlice<UInt8>, in text: ArraySlice<UInt8>, whole: Bool,
    startsAfter isBoundary: (UInt8) -> Bool
  ) -> Bool {
    guard let first = needle.first, needle.count <= text.count else { return false }
    for start in text.startIndex...(text.endIndex - needle.count) where text[start] == first {
      let end = start + needle.count
      if start == text.startIndex || isBoundary(text[start - 1]),
        !whole || end == text.endIndex || isBoundary(text[end]), text[start..<end] == needle
      {
        return true
      }
    }
    return false
  }
}
