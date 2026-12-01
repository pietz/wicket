import AppKit
import Charts
import Foundation
import SwiftUI
import Testing

@testable import WicketApp

struct ChartFixture: Decodable {
  let question: String
  let body: String
  let text: [String]

  static let all: [String: Self] = {
    let file = Bundle.module.url(
      forResource: "capture-charts", withExtension: "json", subdirectory: "Fixtures")!
    return try! JSONDecoder().decode([String: Self].self, from: Data(contentsOf: file))
  }()
}

struct ChartTests {
  private func chart(_ body: String, streaming: Bool = false) -> (WicketApp.Chart, Bool)? {
    document(body, streaming: streaming).blocks.compactMap {
      if case .chart(let chart, let pending) = $0 { (chart, pending) } else { nil }
    }.first
  }

  @Test(arguments: ["chart-bars", "chart-area", "chart-columns", "chart-shares"])
  func validChartFixturesRender(_ name: String) throws {
    let body = try #require(ChartFixture.all[name]).body
    let (parsed, pending) = try #require(chart(body))
    #expect(!parsed.invalid && !pending)
    switch name {
    case "chart-bars":
      #expect(parsed.bars && parsed.withUnit("4.8") == "4.8 s")
      #expect(parsed.highlighted(parsed.marks.compactMap(\.value)) != nil)
    case "chart-area":
      #expect(parsed.plot && parsed.series.first?.kind == .area)
      #expect(parsed.marks.last?.label == "Deploy" && parsed.marks.last?.at == "14:00")
      #expect(parsed.marks.contains { $0.kind == .rule && $0.label == "SLA" && $0.tone == "warning" })
    case "chart-columns":
      #expect(parsed.plot && parsed.series.map(\.kind) == [.column, .column, .line])
      #expect(parsed.series[0].stack == parsed.series[1].stack && parsed.series[2].style == "dashed")
    default:
      #expect(parsed.shares && parsed.marks.count == 6)
      #expect(parsed.marks.filter(\.isRest).map(\.label) == ["Free"])
      #expect(parsed.marks.last?.value == 212)
    }
  }

  @Test(arguments: [
    #"<bar label="Good & <safe>" value="3"/><share label="Share" value="2"/>"#,
    #"<bar label="Good & <safe>" value="3"/><bar label="Bad" value="NaN"/>"#,
    #"<bar label="Good & <safe>" value="3"/><bar label="Bad" value="Infinity"/>"#,
    #"<bar label="Good & <safe>" value="3"/><row title="Hidden" run="effect"/>"#,
    #"<share label="Good & <safe>" value="3"/><share label="Bad" value="-2"/>"#,
    #"<share label="Good & <safe>" value="3" rest="true"/><share label="Bad" value="2" rest="true"/>"#,
    #"<bar label="Good & <safe>" value="3">Unexpected</bar>"#,
  ])

  func invalidChartPreservesReadableData(_ marks: String) throws {
    let (parsed, _) = try #require(chart("<chart>\(marks)</chart>"))
    #expect(parsed.invalid || !parsed.plot && !parsed.bars && !parsed.shares)
    #expect(parsed.marks.first?.label == "Good & <safe>")
    #expect(parsed.marks.first?.value == 3)
  }

  @Test(arguments: [
    #"<chart title="Empty"></chart>"#,
    #"<chart><line values="1,2"/></chart>"#,
    #"<chart labels="Mon,Tue"><area values="1,2"/><rule at="Wed"/></chart>"#,
    #"<chart labels="Mon,Tue"><column stack="a" values="1,-2"/></chart>"#,
    #"<chart labels="Mon,Tue"><line values="bad,2"/></chart>"#,
    #"<chart labels="A"><line values=""/><rule value="2"/></chart>"#,
    #"<chart><share label="None" value="0"/></chart>"#,
  ])

  func invalidSeriesOrEmptyChartFallsBack(_ body: String) throws {
    let (parsed, _) = try #require(chart(body))
    #expect(
      parsed.invalid || !parsed.plot && !parsed.bars && parsed.marks.allSatisfy { ($0.value ?? 0) <= 0 })
  }

  @Test func gapsAndRepeatedCategoriesAreKeptByPosition() throws {
    let (parsed, _) = try #require(
      chart(
        """
        <chart labels="A,B,A,D,E">
        <line name="Short" values="1,,3,4"/>
        <line name="Long" values="1,2,3,4,5,999"/>
        </chart>
        """))
    #expect(!parsed.invalid && parsed.labels == ["A", "B", "A", "D", "E"])
    #expect(parsed.series[0].points.map { $0?.value } == [1, nil, 3, 4])
    #expect(parsed.series[1].points.compactMap { $0?.value } == [1, 2, 3, 4, 5])
  }

  @MainActor @Test func aStreamedPlotKeepsItsPlaceholderHeight() throws {
    let body = try #require(ChartFixture.all["chart-area"]).body
    let partial = String(body.dropLast("</chart>".count))
    let renderer = NativePageRenderer()
    renderer.update(Page(body: partial, runs: false, streaming: true), turn: "chart", streaming: true)
    let height = renderer.height
    #expect(height > PaletteLayout.answerMin)
    #expect(chart(partial, streaming: true)?.1 == true && chart(body, streaming: true)?.1 == false)
    renderer.update(Page(body: body, runs: false), turn: "chart")
    #expect(renderer.height == height)
  }

  @MainActor @Test func sharesDrawSquareJoinsAndPutTheGreyRemainderLast() throws {
    let parts = (1...8).map { #"<share label="Part \#($0)" value="100"/>"# }.joined()
    let (parsed, _) = try #require(
      chart(
        """
        <chart>
        <share label="Free" value="200" rest="true"/>
        \(parts)
        <share label="Tiny" value="0.00001" rest="false"/>
        <share label="Empty" value="0"/>
        </chart>
        """))
    #expect(!parsed.invalid && parsed.marks.filter(\.isRest).map(\.label) == ["Free"])

    let renderer = ImageRenderer(content: NativeChart(chart: parsed, pending: false).frame(width: 372))
    renderer.scale = 2
    let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
    func isFilled(_ x: Int, _ y: Int) -> Bool { (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.9 }

    let runs = (0..<bitmap.pixelsWide).filter { isFilled($0, 18) }.reduce(into: [Range<Int>]()) {
      if let last = $0.last, last.upperBound == $1 {
        $0[$0.count - 1] = last.lowerBound..<($1 + 1)
      } else {
        $0.append($1..<($1 + 1))
      }
    }
    try #require(runs.count == 10)
    #expect((3...4).contains(runs[8].count))
    #expect(abs(runs[9].count - 2 * runs[0].count) <= 2)
    #expect(!isFilled(0, 0) && !isFilled(bitmap.pixelsWide - 1, 0))
    #expect(runs.dropFirst().dropLast().allSatisfy { isFilled($0.lowerBound + 1, 0) })

    let colors = runs.compactMap { bitmap.colorAt(x: $0.lowerBound + 1, y: 18) }
    #expect(Set(colors).count == 10)
    let remainder = try #require(colors.last?.usingColorSpace(.deviceRGB))
    #expect(remainder.saturationComponent < 0.1)
    let legendColors = Set(
      (36..<bitmap.pixelsHigh).flatMap { y in
        (0..<bitmap.pixelsWide).compactMap { bitmap.colorAt(x: $0, y: y) }
      })
    #expect(legendColors.isSuperset(of: colors))
  }

  @MainActor
  @Test(arguments: [
    (#"<line values="180,195,210"/>"#, false),
    (#"<area values="180,195,210"/>"#, false),
    (#"<column values="180,195,210"/>"#, true),
    (#"<column values="180,195,210"/><line values="195,200,205"/>"#, true),
  ])
  func plotDomainPadsTrendsAndIncludesZeroForColumns(marks: String, includesZero: Bool) throws {
    let (parsed, _) = try #require(chart("<chart labels=\"A,B,C\">\(marks)</chart>"))
    var lower: Double?
    var upper: Double?
    let view = NativeChart(chart: parsed, pending: false)
      .chartOverlay { proxy in
        lower = proxy.value(atY: proxy.plotSize.height, as: Double.self)
        upper = proxy.value(atY: 0, as: Double.self)
        return Color.clear
      }
      .frame(width: 350)
    try #require(ImageRenderer(content: view).cgImage != nil)
    let low = try #require(lower)
    let high = try #require(upper)
    #expect(low < 180 && high > 210)
    if includesZero {
      #expect(low <= 0)
    } else {
      #expect(low > 175 && high < 215)
    }
  }

  @Test(arguments: [
    ([5001.0, 5001.5, 5002, 5002.5, 5003], 0.22, ["5.001k", "5.0015k", "5.002k", "5.0025k", "5.003k"]),
    ([2000.0, 4000, 6000], 800.0, ["2k", "4k", "6k"]),
    ([1.00001, 1.00002, 1.00003], 0.00001, ["1.00001", "1.00002", "1.00003"]),
  ])
  func axisLabelsDistinguishAdjacentTicks(values: [Double], minimumSpacing: Double, expected: [String]) {
    #expect(values.map { WicketApp.Chart.compact($0, minimumSpacing: minimumSpacing) } == expected)
  }

  @Test func chartsNeverContributeTargets() {
    let body = """
      <row title="Before" copy="before"/>
      <chart title="Plain" open="https://example.com" copy="secret" ask="ask" run="first" target="hack">
      <bar label="One" value="1" open="https://example.com" copy="secret" ask="do" run="second" target="hack"/>
      </chart>
      <chart title="Invalid">
      <row title="Hidden" run="third"/>
      ```sh
      printf hi
      ```
      </chart>
      <row title="After" run="fourth"/>
      ```
      code
      ```
      """
    for runs in [true, false] {
      let page = Page(body: body, runs: runs)
      #expect(page.targets.map(\.title) == (runs ? ["Before", "After", "Code"] : ["Before", "Code"]))
      #expect(page.targets.map(\.id) == (runs ? ["#0", "#1", "#2"] : ["#0", "#1"]))

      let blocks = page.blocks
      #expect(blocks.filter { if case .chart = $0 { true } else { false } }.count == 2)
      #expect(!blocks.map(\.renderedText).joined().contains("Hidden"))
      #expect(blocks.last == .code("code", target: runs ? "#2" : "#1"))
    }
  }

  @Test func longChartTagsAndOrdinaryLimit() throws {
    let labels = (1...100).map { "Category \($0)" }.joined(separator: ",")
    let points = (1...100).map { "\($0).123456789" }.joined(separator: ",")
    let (parsed, _) = try #require(chart("<chart labels=\"\(labels)\"><line values=\"\(points)\"/></chart>"))
    #expect(!parsed.invalid && parsed.labels.last == "Category 100")
    #expect(parsed.series.first?.points.last.flatMap { $0 }?.text == "100.123456789")
    let row = #"<row title="Keep" copy=""# + String(repeating: "x", count: 4100) + #""/>"#
    #expect(Page(body: row, runs: false).targets.isEmpty)
    let tooMany = Array(repeating: "A", count: 201).joined(separator: ",")
    #expect(chart("<chart labels=\"\(tooMany)\"><line values=\"1\"/></chart>")?.0.invalid == true)
    let oversized = Array(repeating: "1.12345678901234567890", count: 200).joined(separator: ",")
    #expect(chart("<chart labels=\"A\"><line values=\"\(oversized)\"/></chart>")?.0.invalid == true)
    let oversizedTitle = String(repeating: "x", count: 4_096)
    let (fallback, _) = try #require(
      chart(
        "<chart title=\"\(oversizedTitle)\"><bar label=\"Readable\" value=\"1\"/></chart>"))
    #expect(fallback.invalid && fallback.title.isEmpty && fallback.marks.first?.label == "Readable")
  }

  @Test func malformedChartKeepsJSONItemsReachable() throws {
    let body = #"<chart><bar label="Readable" value="1"/><chart>"#
    let item = Row(id: "after", title: "After", actions: [.copy("after")])
    let page = Page(body: body, items: [item], runs: true)
    let blocks = page.blocks
    #expect(page.targets.map(\.id) == ["after"])
    #expect(blocks.count == 2 && blocks.last?.holds("after") == true)
  }

  @Test func chartsInsideLayoutContainersAndCode() {
    let chart = #"<chart><bar label="A" value="2"/></chart>"#
    let boxes = document("<columns>\n<card>\n## Example\n\(chart)\n</card>\n\(chart)\n</columns>").blocks
    #expect(boxes.first?.children.last == boxes.first?.children.first?.children.last)
    let code = document("Example: `\(chart)`\n\n```html\n\(chart)\n```").blocks
    #expect(code.map(\.renderedText) == ["Example: " + chart, chart])
  }
}

/// Hardware-matched accents have their own `AppleAccentColor` indices; their hue still picks the skip.
@Test(arguments: [
  (211.0, 1.0, "4"), (348.0, 0.5, "0"), (30.0, 0.9, "1"), (130.0, 0.8, "3"), (280.0, 0.7, "5"),
  (330.0, 0.8, "6"), (5.0, 0.9, "0"), (60.0, 0.9, "2"), (200.0, 0.05, ""),
])
func accentHueFamiliesMatchTheSkippedSystemColour(hue: Double, saturation: Double, family: String) {
  #expect(Ink.accentFamily(hue: hue, saturation: saturation) == family)
}

@Test func tinySharesKeepTheLargerSharesInProportion() {
  let weights: [CGFloat] = [210] + Array(repeating: 10, count: 9) + Array(repeating: 0.001, count: 14)
  let widths = NativeChart.shareWidths(weights.map { $0 / 210 }, in: 100, minimum: 2)
  #expect(widths[10...].allSatisfy { $0 == 2 })
  #expect(abs(widths[0] / widths[1] - 21) < 0.001)
  #expect(abs(widths.reduce(0, +) - 100) < 0.001)
}
