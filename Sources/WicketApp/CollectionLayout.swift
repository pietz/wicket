import CoreGraphics
import Foundation

/// How the rows of a view with a `layout` fall into lines. The keys, the drawing and the card's height
/// share it, so none of them waits for the others.
struct CollectionLayout: Equatable, Sendable {
  /// One row of a list, or as many cells of a grid as fit side by side, under the heading they start.
  struct Line: Equatable, Identifiable, Sendable {
    let heading: String?
    let rows: Range<Int>
    var id: Int { rows.lowerBound }
  }
  let layout: ProviderView.Layout
  let lines: [Line]
  var isGrid: Bool { layout == .grid }

  init(_ layout: ProviderView.Layout, rows: [Result], columns: Int = PaletteLayout.gridColumns) {
    self.layout = layout
    let columns = layout == .grid ? columns : 1
    var lines: [Line] = []
    var section: String?
    var start = 0
    var heading: String?
    for index in rows.indices {
      // Repeating the section on each of its items is the same section.
      let next = rows[index].row.section.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0.singleLineInput }
      let starts = next != nil && next != section
      if index > start, starts || index - start == columns {
        lines.append(Line(heading: heading, rows: start..<index))
        start = index
        heading = nil
      }
      if starts {
        section = next
        heading = next
      }
    }
    if start < rows.count { lines.append(Line(heading: heading, rows: start..<rows.count)) }
    self.lines = lines
  }

  func line(of index: Int) -> Int? { lines.firstIndex { $0.rows.contains(index) } }

  /// The cell `delta` lines away, as near to `column` as that line reaches. The last line keeps the
  /// selection; nil is above the first.
  func index(from index: Int, lines delta: Int, column: Int) -> Int? {
    guard let line = line(of: index), line + delta >= 0 else { return nil }
    let rows = lines[min(line + delta, lines.count - 1)].rows
    return rows.lowerBound + min(column, rows.count - 1)
  }

  /// The height of the collection’s headings.
  var headingsHeight: CGFloat {
    CGFloat(lines.count { $0.heading != nil }) * PaletteLayout.sectionHeading
  }
  /// Open on complete lines. Include the bottom inset only at the end of the scrollable content.
  func gridHeight(upTo limit: CGFloat) -> CGFloat {
    var height = PaletteLayout.listInset
    for line in lines {
      let heading = line.heading == nil ? 0 : PaletteLayout.sectionHeading
      let bottom = height + heading + PaletteLayout.gridCell
      if bottom > limit { return min(height, limit) }
      height = bottom + PaletteLayout.gridSpacing
    }
    return min(limit, height - PaletteLayout.gridSpacing + PaletteLayout.listInset)
  }

  /// Keep an item's identity and actions intact when moving it out of its original section.
  /// Only the empty grid uses this ordering. Search results stay in the extension's order.
  static func promotingRecentItems(_ rows: [Result], using usage: UsageStore) -> [Result] {
    let used = rows.indices.compactMap { index -> (index: Int, date: Date)? in
      guard let date = usage.lastUsed("grid:" + rows[index].id) else { return nil }
      return (index, date)
    }
    guard !used.isEmpty else { return rows }
    let recent = used.sorted { $0.date > $1.date }.prefix(PaletteLayout.gridColumns).map(\.index)
    func titled(_ result: Result, _ section: String?) -> Result {
      guard result.row.section != section else { return result }
      var row = result.row
      row.section = section
      return Result(provider: result.provider, row: row)
    }
    var ordered = recent.enumerated().map { titled(rows[$1], $0 == 0 ? "Recent" : nil) }
    let promoted = Set(recent)
    var heading: String? = "Other"
    for (i, result) in rows.enumerated() {
      if let section = result.row.section, !section.allSatisfy(\.isWhitespace) { heading = section }
      guard !promoted.contains(i) else { continue }
      ordered.append(titled(result, heading))
      heading = nil
    }
    return ordered
  }
}
