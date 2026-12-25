import CoreGraphics
import Foundation

/// Window and content use one set of dimensions; measurements never depend on window height.
enum PaletteLayout {
  static let margin: CGFloat = 40
  static let width: CGFloat = 640 + 2 * margin
  /// The list card: at least one row, at most eight before it scrolls.
  static func rowsHeight(_ count: Int, prominentFirst: Bool = false, rowHeight: Double = 40) -> CGFloat {
    CGFloat(max(1, min(count, 8))) * (rowHeight + 2) - 2 + 2 * listInset + (prominentFirst ? 20 : 0)
  }
  /// The card's inner width, where pages lay out.
  static let pageWidth: CGFloat = width - 2 * margin
  /// The list's width when the selected item's detail stands beside it, and the detail's after the
  /// divider between them.
  static let splitList: CGFloat = 260
  static let splitDetail: CGFloat = pageWidth - splitList - 1
  static let search: CGFloat = 56, gap: CGFloat = 8, header: CGFloat = 40, footer: CGFloat = 35
  // The cancel control's text is inset four points further than the question's visible first line.
  static let questionInset: CGFloat = 16
  static let waitingGap: CGFloat = 10, cancelHeight: CGFloat = 24, waitingBottom: CGFloat = questionInset - 4
  static let waitingFooter = waitingGap + cancelHeight + waitingBottom
  static let cardRadius: CGFloat = 22, searchRadius: CGFloat = 28
  /// The list's margin to the card's edge on every side.
  static let listInset: CGFloat = 10
  /// A selection nests in the card's corner: the card's radius less the margin between them.
  static let rowRadius = cardRadius - listInset
  /// A grid's square cells fill the card's width, whatever the text size.
  static let gridColumns = 12
  static let gridSpacing: CGFloat = 4
  static let gridCell =
    (pageWidth - 2 * listInset - CGFloat(gridColumns - 1) * gridSpacing) / CGFloat(gridColumns)
  static let sectionHeading: CGFloat = 28
  static let error: CGFloat = 220, permission: CGFloat = 114
  static let answerMin: Double = 80, answerMax: Double = 500
  static func panelHeight(card: CGFloat, hidesSearch: Bool = false) -> CGFloat {
    2 * margin + card + (hidesSearch ? 0 : search + (card > 0 ? gap : 0))
  }
  static func answerCap(available: CGFloat) -> Double {
    max(answerMin, min(answerMax, available - panelHeight(card: header + footer + permission)))
  }
  static func frame(anchor: CGPoint, height: CGFloat) -> CGRect {
    CGRect(x: anchor.x, y: anchor.y - height, width: width, height: height)
  }
  static func answerHeight(
    _ measured: Double, previous: Double, streaming: Bool, cap: Double
  ) -> Double {
    let bounded = min(max(answerMin, measured.rounded(.up)), max(answerMin, cap))
    return streaming ? max(min(previous, cap), bounded) : bounded
  }
}

/// The card's size for the screens' committed presentation: one policy for the native frame
/// (`PaletteController.resize`) and the hosted card (`LauncherView`), so both change in the same turn.
extension PaletteLayout {
  /// The list's height: as tall as its rows, or beside a detail always eight rows, so that arrowing
  /// through details of different lengths never changes it; a longer detail scrolls.
  /// A collection grows to the same eight rows with its headings.
  static func listHeight(_ screens: PalettePresentation) -> CGFloat {
    let limit = rowsHeight(8, rowHeight: screens.rowHeight)
    if let grid = screens.collection, grid.isGrid, !grid.lines.isEmpty {
      return grid.gridHeight(upTo: limit)
    }
    let rows = rowsHeight(
      screens.preview != nil ? 8 : screens.sizedRows,
      prominentFirst: screens.preview == nil && screens.rows.first?.row.prominent == true,
      rowHeight: screens.rowHeight)
    return max(rows, min(rows + (screens.collection?.headingsHeight ?? 0), limit))
  }
  /// `answer` is the renderer's measured page height, `cap` the most a command's page may take.
  static func cardHeight(_ screens: PalettePresentation, answer: CGFloat, cap: Double) -> CGFloat {
    guard screens.showsCard else { return 0 }
    let list = listHeight(screens) + (screens.showsFooter ? footer : 0)
    // The action panel is a list, over whatever it was opened on.
    if screens.actionsTitle != nil { return list }
    if let agent = screens.agent {
      if agent.question.isEmpty { return answerMin + footer }
      if screens.waitingForAnswer { return min(560, screens.headerHeight) + waitingFooter }
      return min(560, screens.headerHeight + answer) + footer
    }
    if screens.problem != nil { return header + error + footer }
    if let page = screens.page {
      return (page.confirmation == nil ? header : 0) + min(answer, CGFloat(cap)) + footer
    }
    return list + (screens.collectionChoice == nil ? 0 : header)
  }
}
