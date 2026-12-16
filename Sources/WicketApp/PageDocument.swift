import Foundation
import cmark_gfm
import cmark_gfm_extensions

extension UInt32 {
  init?(hexRGB: String) {
    guard hexRGB.wholeMatch(of: /#[0-9a-fA-F]{6}/) != nil else { return nil }
    self.init(hexRGB.dropFirst(), radix: 16)
  }
}

indirect enum PageBlock: Equatable, Sendable {
  case heading(Int, PageInline)
  case paragraph(PageInline)
  case list(ordered: Bool, start: Int, items: [[PageBlock]])
  case quote([PageBlock])
  case rule
  case table(PageTable)
  case code(String, target: String?)
  /// A run of titled rows, or of rows that only name a label and a value (`properties`).
  case rows([PageItem])
  case properties([PageItem])
  case tile(PageItem)
  case progresses([PageItem])
  /// A paragraph of nothing but badges.
  case badges([PageItem])
  case card(icon: String?, [PageBlock])
  case columns([PageBlock])
  case fields([String])
  case chart(Chart, pending: Bool)
  case timeline(Timeline)
  case confirmation(ConfirmationContent)

  func firstTextField(in fields: [String: Page.Control]) -> String? {
    switch self {
    case .fields(let names): names.first { fields[$0]?.isText == true }
    case .card(_, let blocks), .columns(let blocks), .quote(let blocks):
      blocks.lazy.compactMap { $0.firstTextField(in: fields) }.first
    case .list(_, _, let items): items.joined().lazy.compactMap { $0.firstTextField(in: fields) }.first
    default: nil
    }
  }

  /// Rows, bars and fields written one after another are one group.
  static func append(_ block: PageBlock, to blocks: inout [PageBlock]) {
    switch (blocks.last, block) {
    case (.rows(let run), .rows(let more)): blocks[blocks.count - 1] = .rows(run + more)
    case (.properties(let run), .properties(let more)): blocks[blocks.count - 1] = .properties(run + more)
    case (.progresses(let run), .progresses(let more)): blocks[blocks.count - 1] = .progresses(run + more)
    case (.fields(let run), .fields(let more)): blocks[blocks.count - 1] = .fields(run + more)
    default: blocks.append(block)
    }
  }

  /// Whether the block holds the target, for bringing a block the lazy page hasn't built into view.
  func holds(_ target: String) -> Bool {
    switch self {
    case .code(_, let id): id == target
    case .rows(let items), .properties(let items), .progresses(let items), .badges(let items):
      items.contains { $0.target == target }
    case .tile(let item): item.target == target
    case .timeline(let timeline):
      timeline.untimed.joined().contains { $0.target == target }
        || timeline.spans.contains { $0.item.target == target }
    case .card(_, let blocks), .columns(let blocks), .quote(let blocks):
      blocks.contains { $0.holds(target) }
    case .list(_, _, let items): items.contains { $0.contains { $0.holds(target) } }
    case .fields(let names): names.contains { "#field:" + $0 == target }
    default: false
    }
  }

  var tileTarget: String? {
    if case .tile(let item) = self { return item.target }
    return nil
  }
}

/// One item tag's slots, as `Page.slots` keeps them.
struct PageItem: Equatable, Sendable {
  var target: String?
  var label: String?
  var title: String?
  var subtitle: String?
  var summary = false
  var highlighted = false
  var disclosure = false
  var value: String?
  var percent: Double?
  var tone: String?
  var color: UInt32?
  var icon: String?
  var decorativeIcon = false
  /// A file's own icon, when the target opens or reveals it.
  var file: URL?
}

/// Text with inline styles and the badges written in it.
struct PageInline: Equatable, Sendable {
  enum Run: Equatable, Sendable {
    case text(AttributedString)
    case badge(PageItem)
  }
  var runs: [Run] = []

  init(runs: [Run] = []) { self.runs = runs }
  init(_ text: String) { runs = [.text(AttributedString(text))] }

  var isEmpty: Bool { runs.isEmpty }
  var badgesOnly: Bool {
    runs.allSatisfy {
      if case .text(let text) = $0 { String(text.characters).allSatisfy(\.isWhitespace) } else { true }
    } && runs.contains { if case .badge = $0 { true } else { false } }
  }
  var plain: String {
    runs.map {
      switch $0 {
      case .text(let text): String(text.characters)
      case .badge(let item): item.label ?? ""
      }
    }.joined()
  }
  mutating func append(_ text: AttributedString) {
    if case .text(let last) = runs.last {
      runs[runs.count - 1] = .text(last + text)
    } else {
      runs.append(.text(text))
    }
  }
}

struct PageTable: Equatable, Sendable {
  enum Alignment: Equatable, Sendable { case leading, center, trailing }
  var alignments: [Alignment]
  var header: [PageInline]
  var rows: [[PageInline]]
}

extension Page {
  static func parse(
    _ source: String, owner: Owner, streaming: Bool, copies: Bool, controls: [Control],
    items: [Row], iconScope: ExtensionIcons.Scope?
  ) -> Page {
    let declared = Dictionary(controls.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    return AnswerMarkdown.withTree(
      source, streaming: streaming, copies: copies, controls: Set(declared.keys)
    ) {
      reading, tree, fences, tokens in
      var builder = Builder(
        reading: reading, tree: tree, tokens: tokens, copies: fences, owner: owner, controls: declared,
        items: Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
        iconScope: iconScope)
      let blocks = builder.blocks(in: tree.root)
      var page = builder.page
      page.blocks = owner == .answer ? groupAnswerTiles(blocks) : blocks
      for field in controls where page.fields[field.name] == nil {
        let block = page.addField(field, owner: owner)
        PageBlock.append(block, to: &page.blocks)
      }
      for item in items where !builder.placed.contains(item.id) {
        let shown = page.addItem(item, owner: owner, iconScope: iconScope)
        PageBlock.append(.rows([shown]), to: &page.blocks)
      }
      return page
    }
  }

  /// Consecutive top-level answer tiles use the same layout as explicit columns.
  private static func groupAnswerTiles(_ blocks: [PageBlock]) -> [PageBlock] {
    var grouped: [PageBlock] = []
    var tiles: [PageBlock] = []
    func flushTiles() {
      guard !tiles.isEmpty else { return }
      grouped.append(tiles.count == 1 ? tiles[0] : .columns(tiles))
      tiles.removeAll()
    }
    for block in blocks {
      if case .tile(let item) = block, !item.summary {
        tiles.append(block)
      } else {
        flushTiles()
        grouped.append(block)
      }
    }
    flushTiles()
    return grouped
  }
}

private typealias Node = UnsafeMutablePointer<cmark_node>

/// Walks cmark's tree in reading order. Containers (card, columns) open and close as sibling
/// paragraphs, so each list of siblings keeps a stack of the ones open.
private struct Builder {
  let reading: AnswerMarkdown.Reading
  let tree: AnswerMarkdown.Tree
  let tokens: NSRegularExpression
  let copies: Set<Int>
  let owner: Page.Owner
  let controls: [String: Page.Control]
  var page = Page()
  let items: [String: Row]
  let iconScope: ExtensionIcons.Scope?
  var namedRows: Set<String> = []
  var placed: Set<String> = []
  var position = 0

  mutating func nextID() -> String {
    defer { position += 1 }
    return "#\(position)"
  }
  /// Inside a card or columns each line is its own, so a soft break there is a hard one.
  var depth = 0

  func children(_ node: Node) -> [Node] {
    var nodes: [Node] = []
    var child = cmark_node_first_child(node)
    while let current = child {
      nodes.append(current)
      child = cmark_node_next(current)
    }
    return nodes
  }

  private struct Container {
    let name: String
    let values: [(String, String)]
    var blocks: [PageBlock] = []
    var spans: [Timeline.Input] = []
    var hasOtherContent = false
  }

  mutating func blocks(in parent: Node) -> [PageBlock] {
    var out: [PageBlock] = []
    var open: [Container] = []
    func add(_ block: PageBlock, span: Timeline.Input? = nil) {
      if open.isEmpty {
        PageBlock.append(block, to: &out)
      } else {
        if let span {
          open[open.count - 1].spans.append(span)
        } else {
          open[open.count - 1].hasOtherContent = true
        }
        PageBlock.append(block, to: &open[open.count - 1].blocks)
      }
    }
    func close() {
      let box = open.removeLast()
      depth -= 1
      switch box.name {
      case "timeline":
        if !box.hasOtherContent, let timeline = Timeline(box.values, spans: box.spans) {
          add(.timeline(timeline))
        } else {
          for block in box.blocks { add(block) }
        }
      case "card": add(.card(icon: Page.symbol(Self.value("icon", box.values)), box.blocks))
      default: add(.columns(box.blocks))
      }
    }
    for node in children(parent) {
      switch cmark_node_get_type(node) {
      case CMARK_NODE_PARAGRAPH:
        if let native = soleToken(node) {
          switch native {
          case .tag(let tag, let detail, let action):
            let name = tag.name
            if Page.containers.contains(name) {
              if tag.closing {
                if open.last?.name == name { close() }
              } else {
                depth += 1
                open.append(Container(name: name, values: tag.values))
                if tag.selfClosing { close() }
              }
            } else if let item = pageItem(
              tag, detail: detail, action: action, topLevel: parent == tree.root && open.isEmpty)
            {
              switch name {
              case "span":
                let span =
                  open.last?.name == "timeline" ? Timeline.Input(item: item, values: tag.values) : nil
                add(.rows([item]), span: span)
              case "row": add(item.title == nil ? .properties([item]) : .rows([item]))
              case "tile": add(.tile(item))
              case "progress": add(.progresses([item]))
              default: break
              }
            }
          case .chart(let chart, let pending): add(.chart(chart, pending: pending))
          case .field(let name, let header):
            if let field = controls[name] {
              let block = page.addField(field, owner: owner)
              if header, case .command = owner, parent == tree.root, open.isEmpty, page.headerChoice == nil,
                case .choice = field.control
              {
                page.headerChoiceName = name
              } else {
                add(block)
              }
            }
          }
          continue
        }
        let text = inline(node)
        if text.badgesOnly {
          add(.badges(text.runs.compactMap { if case .badge(let item) = $0 { item } else { nil } }))
        } else if !text.isEmpty {
          add(.paragraph(text))
        }
      case CMARK_NODE_HEADING:
        add(.heading(Int(cmark_node_get_heading_level(node)), inline(node)))
      case CMARK_NODE_BLOCK_QUOTE: add(.quote(blocks(in: node)))
      case CMARK_NODE_LIST:
        add(
          .list(
            ordered: cmark_node_get_list_type(node) == CMARK_ORDERED_LIST,
            start: Int(cmark_node_get_list_start(node)),
            items: children(node).map { blocks(in: $0) }))
      case CMARK_NODE_CODE_BLOCK:
        let literal = String(cString: cmark_node_get_literal(node))
        let text = literal.hasSuffix("\n") ? String(literal.dropLast()) : literal
        let offset = tree.start(node)
        var target: String?
        if copies.contains(offset), reading.inertTail.map({ offset < $0 }) != false {
          let id = nextID()
          page.addTarget(
            Row(id: id, title: "Code", icon: "doc.on.doc", actions: [.copy(text, title: "Copy code")]),
            owner: owner)
          target = id
        }
        add(.code(text, target: target))
      case CMARK_NODE_THEMATIC_BREAK: add(.rule)
      case CMARK_NODE_HTML_BLOCK:
        // Raw HTML is text, as written.
        var text = PageInline()
        text.append(AttributedString(String(cString: cmark_node_get_literal(node))))
        add(.paragraph(text))
      default:
        if String(cString: cmark_node_get_type_string(node)) == "table" { add(.table(table(node))) }
      }
    }
    while !open.isEmpty { close() }
    return out
  }

  static func value(_ key: String, _ values: [(String, String)]) -> String? {
    values.first { $0.0 == key }?.1
  }

  mutating func pageItem(
    _ tag: AnswerMarkdown.Tag, detail: String? = nil, action: Page.Named? = nil, topLevel: Bool = false
  )
    -> PageItem?
  {
    let name = tag.name
    func value(_ key: String) -> String? {
      guard Page.slots[name]?.contains(key) == true || key == "icon" else { return nil }
      return Self.value(key, tag.values).flatMap { $0.isEmpty ? nil : $0 }
    }
    if Page.actionable.contains(name), let id = Self.value("item", tag.values) {
      let allowed: Set<String> = name == "span" ? ["item", "lane", "from", "to"] : ["item"]
      if tag.values.contains(where: { !allowed.contains($0.0) }) || detail != nil {
        page.warnings.append("Ignored slots on <\(name) item=\"\(id)\">")
      }
      guard let item = items[id], placed.insert(id).inserted else {
        page.warnings.append("Unresolved or duplicate item reference: \(id)")
        return nil
      }
      return page.addItem(item, owner: owner, iconScope: iconScope)
    }
    var row: Row?
    if let action, Page.actionable.contains(name) {
      if let id = Self.value("id", tag.values), items[id] != nil {
        page.warnings.append("Inline item ID duplicates a declared item: \(id)")
        return nil
      }
      let named = Self.value("id", tag.values).flatMap { id in
        id.wholeMatch(of: /[A-Za-z0-9_.-]{1,64}/) != nil ? "#row:" + id : nil
      }.flatMap { namedRows.contains($0) ? nil : $0 }
      switch Page.item(
        name, tag.values, detail: detail, id: named ?? "#\(position)", named: named != nil, action: action)
      {
      case .dropped: return nil
      case .shown: break
      case .target(let target):
        if let named { namedRows.insert(named) } else { position += 1 }
        page.addTarget(target, owner: owner)
        if topLevel, name == "row", value("layout") == "featured", page.inlineLink == nil,
          let link = target.actions.first, case .open(let url) = link.kind, link.tone == nil,
          !link.label.isEmpty, link.label.utf8.count <= 24, !link.label.contains(where: \.isNewline)
        {
          page.inlineLink = Page.InlineLink(target: target.id, label: link.label, url: url)
        }
        row = target
      }
    }
    let tone = value("tone")
    let icon = Page.actionable.contains(name) ? Page.symbol(value("icon")) : nil
    let spanAction = ["open", "copy", "copy-body", "ask"].contains { key in
      Self.value(key, tag.values) != nil
    }
    return PageItem(
      target: row?.id, label: value("label")?.singleLineInput, title: value("title")?.singleLineInput,
      subtitle: value("subtitle")?.singleLineInput,
      summary: name == "tile" && value("layout") == "summary" && value("value") != nil,
      highlighted: value("highlighted") == "true",
      disclosure: value("disclosure").map { $0 == "true" }
        ?? (name == "row" && row.map(Page.discloses) == true),
      value: value("value")?.singleLineInput, percent: value("percent").flatMap(Double.init),
      tone: name == "row" && tone.flatMap(ActionTone.init) == nil ? nil : tone,
      color: value("color").flatMap(UInt32.init(hexRGB:)),
      icon: name != "span" || spanAction ? row?.icon ?? icon : icon, file: row.flatMap(Page.file))
  }

  /// The placeholder a paragraph holds and nothing else.
  func soleToken(_ node: Node) -> AnswerMarkdown.Native? {
    guard let child = cmark_node_first_child(node), cmark_node_next(child) == nil,
      cmark_node_get_type(child) == CMARK_NODE_TEXT
    else { return nil }
    let literal = String(cString: cmark_node_get_literal(child))
    guard let native = reading.natives[literal] else { return nil }
    if case .tag(let tag, _, _) = native, tag.name == "badge" { return nil }
    return native
  }

  mutating func inline(_ node: Node) -> PageInline {
    var text = PageInline()
    inline(node, into: &text, intent: [], link: nil)
    return text
  }

  private mutating func inline(
    _ node: Node, into text: inout PageInline, intent: InlinePresentationIntent, link: URL?
  ) {
    func styled(_ string: String, _ extra: InlinePresentationIntent = []) -> AttributedString {
      var run = AttributedString(string)
      let combined = intent.union(extra)
      if !combined.isEmpty { run.inlinePresentationIntent = combined }
      if let link { run.link = link }
      return run
    }
    for child in children(node) {
      switch cmark_node_get_type(child) {
      case CMARK_NODE_TEXT:
        let literal = String(cString: cmark_node_get_literal(child))
        guard !reading.natives.isEmpty else {
          text.append(styled(literal))
          continue
        }
        let ns = literal as NSString
        var cursor = 0
        for match in tokens.matches(in: literal, range: NSRange(location: 0, length: ns.length)) {
          let key = ns.substring(with: match.range)
          if match.range.location > cursor {
            text.append(
              styled(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))))
          }
          cursor = NSMaxRange(match.range)
          if case .tag(let tag, _, _) = reading.natives[key], tag.name == "badge", let item = pageItem(tag) {
            text.runs.append(.badge(item))
          }
        }
        if cursor < ns.length { text.append(styled(ns.substring(from: cursor))) }
      case CMARK_NODE_SOFTBREAK: text.append(styled(depth > 0 ? "\n" : " "))
      case CMARK_NODE_LINEBREAK: text.append(styled("\n"))
      case CMARK_NODE_CODE: text.append(styled(String(cString: cmark_node_get_literal(child)), .code))
      case CMARK_NODE_HTML_INLINE: text.append(styled(String(cString: cmark_node_get_literal(child))))
      case CMARK_NODE_EMPH: inline(child, into: &text, intent: intent.union(.emphasized), link: link)
      case CMARK_NODE_STRONG:
        inline(child, into: &text, intent: intent.union(.stronglyEmphasized), link: link)
      case CMARK_NODE_LINK:
        let url = URL(string: String(cString: cmark_node_get_url(child)))
        inline(child, into: &text, intent: intent, link: AnswerLink.allowed(url) ? url : link)
      case CMARK_NODE_IMAGE: break  // Only the host can supply an image.
      default: inline(child, into: &text, intent: intent, link: link)
      }
    }
  }

  mutating func table(_ node: Node) -> PageTable {
    let count = Int(cmark_gfm_extensions_get_table_columns(node))
    var alignments: [PageTable.Alignment] = Array(repeating: .leading, count: count)
    if let raw = cmark_gfm_extensions_get_table_alignments(node) {
      for index in 0..<count {
        alignments[index] =
          switch raw[index] {
          case UInt8(ascii: "c"): .center
          case UInt8(ascii: "r"): .trailing
          default: .leading
          }
      }
    }
    var header: [PageInline] = []
    var rows: [[PageInline]] = []
    for row in children(node) {
      var cells = children(row).map { inline($0) }
      cells += Array(repeating: PageInline(), count: max(0, count - cells.count))
      if cmark_gfm_extensions_get_table_row_is_header(row) != 0 { header = cells } else { rows.append(cells) }
    }
    return PageTable(alignments: alignments, header: header, rows: rows)
  }
}
