import Foundation
import Synchronization
import cmark_gfm
import cmark_gfm_extensions

/// Normalize Wicket tags before handing Markdown to cmark.
enum AnswerMarkdown {
  private static let lock = Mutex(())
  private static let tagLimit = 4096
  private static let tags = try! NSRegularExpression(
    pattern: #"^</?([A-Za-z][A-Za-z0-9_-]*)(?:\s(?:[^<>"']|"[^"]*"|'[^']*')*)?/?>$"#)
  static let attributes = try! NSRegularExpression(
    pattern: #"([a-z][a-z0-9-]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s/>]+))"#)
  private static let inlineSyntax = CharacterSet(charactersIn: "\r\n!\"#&'()*<>[\\]_`|")
  /// Embed text within Markdown without letting it change the surrounding syntax.
  static func literal(_ text: String) -> String {
    var escaped = ""
    for scalar in text.unicodeScalars {
      if inlineSyntax.contains(scalar) {
        escaped += "&#\(scalar.value);"
      } else {
        escaped.unicodeScalars.append(scalar)
      }
    }
    return escaped
  }
  /// A Wicket tag's source range (UTF-8 offsets), name and attributes.
  struct Tag {
    let range: Range<Int>
    let name: String
    let values: [(String, String)]
    let closing: Bool
    let selfClosing: Bool
  }

  enum Native {
    case tag(Tag, detail: String? = nil, action: Page.Named? = nil)
    case chart(Chart, pending: Bool)
    case field(String, header: Bool)
  }

  struct Reading {
    var text = ""
    /// Where each kept stretch of the source landed in the normalized text.
    var spans: [(normalized: Int, original: Int)] = []
    var natives: [String: Native] = [:]
    var hasItemBody = false
    var hiddenDetails: [Range<Int>] = []
    var inertTail: Int?
    func originalRanges(_ ranges: [Range<Int>]) -> [Range<Int>] {
      ranges.compactMap {
        let start = original($0.lowerBound)
        let end = original($0.upperBound)
        return start < end ? start..<end : nil
      }
    }

    func original(_ offset: Int) -> Int {
      let span = spans.last { $0.normalized <= offset } ?? (0, 0)
      return span.original + offset - span.normalized
    }
  }

  static func withTree<T>(
    _ source: String, streaming: Bool, copies: Bool, controls: Set<String>,
    _ body: (Reading, Tree, Set<Int>, NSRegularExpression) -> T
  ) -> T {
    lock.withLock { _ in
      let nonce = "WICKET" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
      let tokens = try! NSRegularExpression(pattern: nonce + "T[0-9]+END")
      let canContainCode =
        source.utf8.contains { $0 == 96 || $0 == 126 || $0 == 9 } || source.contains("    ")
      guard canContainCode else {
        let reading = normalize(
          source, protected: [], nonce: nonce, streaming: streaming, controls: controls)
        return body(reading, Tree(reading.text), [], tokens)
      }
      // A tag can break a Markdown paragraph but must stay literal in code. When the two mix,
      // locate the code with inline placeholders first, then check the ranges after laying out the tags.
      let probe =
        source.contains("<")
        ? normalize(source, protected: [], nonce: nonce, streaming: streaming, inline: true)
        : Reading(text: source)
      var parsedText = probe.text
      var parsed = scan(parsedText, streaming: streaming, copies: copies)
      var protected = probe.originalRanges(parsed.code)
      func layout(keepDetails: Bool) -> Reading {
        var reading = probe
        for _ in 0..<4 {
          reading = normalize(
            source, protected: protected, nonce: nonce, streaming: streaming, controls: controls,
            keepDetails: keepDetails)
          if reading.text != parsedText {
            parsedText = reading.text
            parsed = scan(parsedText, streaming: streaming, copies: copies)
          }
          let code = reading.originalRanges(parsed.code)
          // Code in a detail still protects its closing tags after the detail disappears from the tree.
          let next =
            code
            + protected.filter { range in
              reading.hiddenDetails.contains { $0.contains(range.lowerBound) }
            }
          let ranges = Array(Set(next)).sorted { $0.lowerBound < $1.lowerBound }
          if ranges == protected { break }
          protected = ranges
        }
        return reading
      }
      // A fence can start right after an item's opening tag. Lay out that tag while its body
      // is still visible, so a closing tag inside the fence can't truncate the detail.
      if probe.hasItemBody { _ = layout(keepDetails: true) }
      let reading = layout(keepDetails: false)
      return body(reading, parsed.tree, parsed.copies, tokens)
    }
  }

  /// A cmark document with GitHub tables, freed with it.
  final class Tree {
    let parser: UnsafeMutablePointer<cmark_parser>
    let root: UnsafeMutablePointer<cmark_node>
    /// Where each line starts (UTF-8 offsets; LF, CRLF and bare CR end a line).
    let lines: [Int]
    init(_ text: String) {
      var lines = [0]
      let bytes = Array(text.utf8)
      for (i, byte) in bytes.enumerated()
      where byte == 10 || (byte == 13 && (i + 1 == bytes.count || bytes[i + 1] != 10)) { lines.append(i + 1) }
      self.lines = lines
      cmark_gfm_core_extensions_ensure_registered()
      let parser = cmark_parser_new(CMARK_OPT_DEFAULT)!
      cmark_parser_attach_syntax_extension(parser, cmark_find_syntax_extension("table"))
      text.withCString { cmark_parser_feed(parser, $0, text.utf8.count) }
      self.parser = parser
      root = cmark_parser_finish(parser)!
    }
    deinit {
      cmark_node_free(root)
      cmark_parser_free(parser)
    }
    /// A node's first byte.
    func start(_ node: UnsafeMutablePointer<cmark_node>) -> Int {
      lines[min(lines.count - 1, max(0, Int(cmark_node_get_start_line(node)) - 1))]
        + max(0, Int(cmark_node_get_start_column(node)) - 1)
    }
  }
  /// Where code is in `text` and its fenced blocks, in `text`'s offsets.
  private static func scan(_ text: String, streaming: Bool, copies: Bool) -> (
    tree: Tree, code: [Range<Int>], copies: Set<Int>
  ) {
    let tree = Tree(text)
    let bytes = Array(text.utf8)
    let lines = tree.lines
    /// Where a line ends, before its line break.
    func end(_ line: Int) -> Int {
      guard line + 1 < lines.count else { return bytes.count }
      let next = lines[line + 1]
      return next - (next >= 2 && bytes[next - 2] == 13 && bytes[next - 1] == 10 ? 2 : 1)
    }
    let iter = cmark_iter_new(tree.root)!
    defer { cmark_iter_free(iter) }
    var code: [Range<Int>] = []
    var closedFences: Set<Int> = []
    while cmark_iter_next(iter) != CMARK_EVENT_DONE {
      let node = cmark_iter_get_node(iter)!
      let type = cmark_node_get_type(node)
      guard type == CMARK_NODE_CODE || type == CMARK_NODE_CODE_BLOCK else { continue }
      let start = tree.start(node)
      let first = max(0, Int(cmark_node_get_start_line(node)) - 1)
      var last = min(lines.count - 1, max(0, Int(cmark_node_get_end_line(node)) - 1))
      var length: Int32 = 0
      var indent: Int32 = 0
      var character: CChar = 0
      guard type == CMARK_NODE_CODE_BLOCK, cmark_node_get_fenced(node, &length, &indent, &character) == 1
      else {
        let end = lines[last] + Int(cmark_node_get_end_column(node))
        if end > start, code.last != start..<end { code.append(start..<end) }
        continue
      }
      let literal = String(cString: cmark_node_get_literal(node))
      let count = lineCount(literal)
      // cmark ends a block either on its closing fence or on the line that closed its container (a quote
      // or a list item), and says the same of both: whether the last line is a fence is cmark's to say.
      let closed =
        count == last - first - 1
        && !(streaming && last == lines.count - 1 && end(last) == bytes.count)
        && fence(
          bytes, lines: lines, line: lines[last]..<end(last), of: node, length: Int(length),
          character: UInt8(bitPattern: character), count: count)
      if !closed { last = min(lines.count - 1, first + count) }
      code.append(start..<max(start, end(last)))
      if copies, closed { closedFences.insert(start) }
    }
    return (tree, code, closedFences)
  }
  /// How many lines a code block's text has.
  private static func lineCount(_ text: String) -> Int {
    let bytes = Array(text.utf8)
    return bytes.indices.count {
      bytes[$0] == 10 || (bytes[$0] == 13 && ($0 + 1 == bytes.count || bytes[$0 + 1] != 10))
    }
  }
  /// Whether `line`, which ends a fenced block, closes it: with its fence run replaced by text, the line
  /// would be the block's next line of content if, and only if, it closed it. Only the top-level block
  /// that holds it is parsed again, which nothing before it changes, so a reply's blocks cost one pass.
  private static func fence(
    _ bytes: [UInt8], lines: [Int], line: Range<Int>, of node: UnsafeMutablePointer<cmark_node>,
    length: Int, character: UInt8, count: Int
  ) -> Bool {
    var end = line.upperBound
    while end > line.lowerBound, bytes[end - 1] == 32 || bytes[end - 1] == 9 { end -= 1 }
    var run = end
    while run > line.lowerBound, bytes[run - 1] == character { run -= 1 }
    guard end - run >= length else { return false }
    var top = node
    while let parent = cmark_node_parent(top), cmark_node_get_type(parent) != CMARK_NODE_DOCUMENT {
      top = parent
    }
    let skipped = cmark_node_get_start_line(top) - 1
    let probe = Tree(
      String(decoding: bytes[lines[Int(skipped)]..<run] + Array("x".utf8), as: UTF8.self))
    let iter = cmark_iter_new(probe.root)!
    defer { cmark_iter_free(iter) }
    while cmark_iter_next(iter) != CMARK_EVENT_DONE {
      let other = cmark_iter_get_node(iter)!
      guard cmark_node_get_type(other) == CMARK_NODE_CODE_BLOCK,
        cmark_node_get_start_line(other) + skipped == cmark_node_get_start_line(node),
        cmark_node_get_start_column(other) == cmark_node_get_start_column(node)
      else { continue }
      return lineCount(String(cString: cmark_node_get_literal(other))) == count + 1
    }
    return false
  }
  private static func normalize(
    _ source: String, protected: [Range<Int>], nonce: String, streaming: Bool,
    controls: Set<String> = [], inline: Bool = false, keepDetails: Bool = false,
    literalTags: Bool = false
  ) -> Reading {
    let bytes = Array(source.utf8)
    var result = Reading()
    var length = 0
    func keep(_ range: Range<Int>) {
      guard !range.isEmpty else { return }
      result.spans.append((length, range.lowerBound))
      result.text += String(decoding: bytes[range], as: UTF8.self)
      length += range.count
    }
    func add(_ text: String) {
      result.text += text
      length += text.utf8.count
    }
    var cursor = 0
    var i = 0
    var code = 0
    var timelines = 0
    var placed: Set<String> = []
    var open: (tag: Tag, depth: Int, copiesBody: Bool)?
    func emit(_ native: Native, inline: Bool = false) {
      let key = nonce + "T\(result.natives.count)END"
      add(inline ? key : "\n\n\(key)\n\n")
      result.natives[key] = native
    }
    func emitItem(_ tag: Tag, detail: String? = nil) {
      let action =
        Page.actionable.contains(tag.name)
        ? Page.action(tag.values, detail: detail) : Page.Named.none
      if case .refused = action { return }
      // An untitled item with something to do is dropped too (`Page.item`): before layout, like a refusal.
      let titled = tag.values.contains { $0.0 == "title" && !$0.1.allSatisfy(\.isWhitespace) }
      let acts = if case .one = action { true } else { detail != nil }
      if Page.actionable.contains(tag.name), acts, !titled { return }
      emit(.tag(tag, detail: detail, action: action), inline: tag.name == "badge")
    }
    // Bound each candidate before invoking regex, and emit unchanged spans only once.
    while i < bytes.count {
      let backslash = bytes[i] == 92 && i + 1 < bytes.count
      if backslash, bytes[i + 1] == 92 {
        i += 2
        continue
      }
      let escaped = backslash && bytes[i + 1] == 60
      if escaped { i += 1 }
      guard bytes[i] == 60 else {
        i += 1
        continue
      }
      while code < protected.count, protected[code].upperBound <= i { code += 1 }
      if code < protected.count, protected[code].contains(i) {
        i = min(bytes.count, protected[code].upperBound)
        continue
      }
      // Leave the comment intact so cmark's raw HTML node can be escaped as written.
      if !escaped, bytes[i...].starts(with: "<!--".utf8) {
        while i < bytes.count, !bytes[i...].starts(with: "-->".utf8) { i += 1 }
        i = min(bytes.count, i + 3)
        continue
      }
      let candidate = tagEnd(bytes, at: i)
      // A tag still being written, quotes and all, waits: nothing from its `<` on is page yet.
      if open == nil, streaming, !escaped, candidate == bytes.count,
        partial(bytes[(i + 1)...], inTimeline: timelines > 0)
      {
        keep(cursor..<i)
        return result
      }
      guard let (tag, original) = readTag(bytes, at: i, end: candidate, attributes: !inline && !escaped)
      else {
        i += 1
        continue
      }
      let (name, closing, selfClosing) = (tag.name, tag.closing, tag.selfClosing)
      i = tag.range.upperBound
      // To find the code, a word in the tag's place, which breaks no code span, is enough.
      if inline {
        keep(cursor..<(escaped ? tag.range.lowerBound - 1 : tag.range.lowerBound))
        cursor = i
        add(nonce)
        if !result.hasItemBody, !escaped, !closing, !selfClosing, Page.slots[name] != nil,
          !Page.containers.contains(name),
          name != "field"
        {
          result.hasItemBody = true
        }
        continue
      }
      if var item = open {
        guard !escaped else { continue }
        if name == "chart", !closing {
          i = readChart(bytes, opening: tag, collect: false).end
        }
        if name == item.tag.name { item.depth += closing ? -1 : selfClosing ? 0 : 1 }
        if item.depth == 0 {
          let range = item.tag.range.upperBound..<tag.range.lowerBound
          let detail = String(decoding: bytes[range], as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
          result.hiddenDetails.append(range)
          emitItem(item.tag, detail: detail.isEmpty ? nil : detail)
          cursor = i
          open = nil
        } else {
          open = item
        }
        continue
      }
      keep(cursor..<(escaped ? tag.range.lowerBound - 1 : tag.range.lowerBound))
      cursor = i
      if literalTags {
        add(literal(original))
        continue
      }
      if !escaped, name == "chart", !closing {
        let chart = readChart(bytes, opening: tag, collect: true)
        cursor = chart.end
        i = cursor
        if let content = chart.content { emit(.chart(content, pending: streaming && !chart.closed)) }
        continue
      }
      guard !escaped, Page.slots[name] != nil, name != "span" || timelines > 0 else {
        add(literal(original))
        continue
      }
      if name == "timeline", !selfClosing { timelines = max(0, timelines + (closing ? -1 : 1)) }
      if name == "field" {
        let names = tag.values.filter { $0.0 == "name" }
        if selfClosing, !closing, names.count == 1, controls.contains(names[0].1),
          placed.insert(names[0].1).inserted
        {
          emit(.field(names[0].1, header: tag.values.contains { $0 == ("placement", "header") }))
        }
      } else if keepDetails {
        add(name == "badge" ? nonce : "\n\n\(nonce)\n\n")
      } else if Page.containers.contains(name) {
        emit(.tag(tag))
      } else if selfClosing && !closing {
        emitItem(tag)
      } else if !closing {
        let copiesBody = Page.actionable.contains(name) && tag.values.contains { $0 == ("copy-body", "true") }
        open = (tag, 1, copiesBody)
        // A later chunk can turn what looks like a closing tag into code.
        if streaming, copiesBody { break }
      }
    }
    if let item = open {
      result.hiddenDetails.append(cursor..<bytes.count)
      if item.copiesBody, !streaming {
        add("\n\n")
        result.inertTail = length
        // An interrupted copy shows its draft. Tags in the draft are literal, and fenced code
        // here never becomes a new target.
        let tail = String(decoding: bytes[cursor...], as: UTF8.self)
        let code = protected.compactMap { range -> Range<Int>? in
          guard range.lowerBound >= cursor else { return nil }
          return (range.lowerBound - cursor)..<(range.upperBound - cursor)
        }
        add(normalize(tail, protected: code, nonce: nonce, streaming: false, literalTags: true).text)
      } else {
        emit(.tag(item.tag), inline: item.tag.name == "badge")
      }
    } else {
      keep(cursor..<bytes.count)
    }
    return result
  }
  private static func tagEnd(_ bytes: [UInt8], at start: Int) -> Int {
    let nameStart = start + (start + 1 < bytes.count && bytes[start + 1] == 47 ? 2 : 1)
    let name = bytes[nameStart...].prefix(7).prefix(while: {
      (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
    })
    let nameText = String(decoding: name, as: UTF8.self)
    // An oversized chart opening still encloses its marks, but its attributes are never parsed.
    let limit = nameText == "chart" && nameStart == start + 1 ? bytes.count - start + 1 : tagLimit
    var end = start + 1
    var quote: UInt8?
    while end < bytes.count, end - start < limit {
      let byte = bytes[end]
      if let q = quote {
        if byte == q { quote = nil }
      } else if byte == 34 || byte == 39 {
        quote = byte
      } else if byte == 60 || byte == 62 {
        break
      }
      end += 1
    }
    return end - start == limit ? start : end
  }

  private static func readTag(
    _ bytes: [UInt8], at start: Int, end: Int, attributes: Bool
  ) -> (Tag, String)? {
    guard end < bytes.count, bytes[end] == 62 else { return nil }
    let range = start..<(end + 1)
    if range.count > tagLimit {
      let chart = Tag(
        range: range, name: "chart", values: [], closing: false, selfClosing: bytes[end - 1] == 47)
      return (chart, "")
    }
    let original = String(decoding: bytes[range], as: UTF8.self)
    let ns = original as NSString
    guard let match = tags.firstMatch(in: original, range: NSRange(location: 0, length: ns.length))
    else { return nil }
    let closing = original.hasPrefix("</")
    let name = ns.substring(with: match.range(at: 1))
    let known = Page.slots[name] != nil || Chart.tagNames.contains(name)
    let tag = Tag(
      range: range, name: name, values: attributes && known && !closing ? values(original) : [],
      closing: closing, selfClosing: original.hasSuffix("/>"))
    return (tag, original)
  }

  private static func readChart(
    _ bytes: [UInt8], opening: Tag, collect: Bool
  ) -> (content: Chart?, end: Int, closed: Bool) {
    var chart = collect ? Chart(opening) : nil
    var cursor = opening.range.upperBound
    if opening.range.count > tagLimit { chart?.invalid = true }
    if opening.selfClosing { return (chart, cursor, true) }
    var depth = 1
    while let next = bytes[cursor...].firstIndex(where: { $0 != 32 && $0 != 10 && $0 != 13 && $0 != 9 }) {
      cursor = next + 1
      guard bytes[next] == 60,
        let (tag, original) = readTag(bytes, at: next, end: tagEnd(bytes, at: next), attributes: collect)
      else {
        chart?.invalid = true
        continue
      }
      cursor = tag.range.upperBound
      if tag.name == "chart", !tag.selfClosing {
        depth += tag.closing ? -1 : 1
        if depth == 0 {
          let suffix = original.dropFirst(7).dropLast()
          if !suffix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { chart?.invalid = true }
          return (chart, cursor, true)
        }
      }
      if depth == 1 { chart?.add(tag) } else { chart?.invalid = true }
    }
    chart?.invalid = true
    return (chart, bytes.count, false)
  }

  /// What follows a `<` that may still become a tag: nothing yet, the start of a tag's name, or a whole
  /// name with its attributes. Anything else (`x<y holds`) is text and holds nothing back.
  private static func partial(_ rest: ArraySlice<UInt8>, inTimeline: Bool) -> Bool {
    let written = rest.first == 47 ? rest.dropFirst() : rest
    let name = written.prefix { (97...122).contains($0) }
    let text = String(decoding: name, as: UTF8.self)
    let known = Chart.tagNames.union(Page.slots.keys).filter { inTimeline || $0 != "span" }
    return name.count == written.count ? known.contains { $0.hasPrefix(text) } : known.contains(text)
  }

  /// A tag's attributes, in the order written.
  static func values(_ tag: String) -> [(String, String)] {
    let ns = tag as NSString
    return attributes.matches(in: tag, range: NSRange(location: 0, length: ns.length)).map { match in
      let range = (2...4).map { match.range(at: $0) }.first { $0.location != NSNotFound }!
      return (ns.substring(with: match.range(at: 1)), ns.substring(with: range))
    }
  }

}

enum AnswerLink {
  static func allowed(_ url: URL?) -> Bool {
    guard let url, let scheme = url.scheme?.lowercased() else { return false }
    return ["https", "http", "mailto"].contains(scheme) || Address.schemes.contains(scheme)
  }
}
