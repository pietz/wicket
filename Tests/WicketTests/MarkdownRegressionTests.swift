import Foundation
import Testing

@testable import WicketApp

@Test(arguments: ["\r\n", "\r"]) func crlfFencedCodeDoesNotCrash(newline: String) {
  let blocks = document(
    ["Heading", "", "```swift", "let x = 1", "```", "After"].joined(separator: newline)
  ).blocks
  #expect(blocks.map(\.renderedText) == ["Heading", "let x = 1", "After"])
}
@Test func completedAnswerKeepsUnfinishedTagLikeText() {
  #expect(text("use i<count in loop").contains("i<count in loop"))
  // While streaming, only what can still become a Wicket tag waits.
  #expect(text("use i<count in loop", streaming: true).contains("in loop"))
  #expect(!text("use <row title=\"A", streaming: true).contains("row"))
  #expect(!text("use <ch", streaming: true).contains("ch"))
}
@Test(arguments: [
  (#"Use \<Button>"#, "Use <Button>"),
  (#"Use \<button"#, "Use <button"),
  (
    #"Use \<Button label='**B** <row title="Literal" copy="no"/>'>"#,
    "Use <Button label='**B** <row title=\"Literal\" copy=\"no\"/>'>"
  ),
  ("<!-- <Button> -->", "<!-- <Button> -->"),
  (
    #"Use \<row title="Literal" copy="no"/>"#,
    "Use <row title=\"Literal\" copy=\"no\"/>"
  ),
  (
    #"Use <!-- <row title="Literal" copy="no"/> -->"#,
    "Use <!-- <row title=\"Literal\" copy=\"no\"/> -->"
  ),
  ("Use `<Button>`", "Use <Button>"),
])
func tagsInLiteralMarkdownContextsStayText(input: String, expected: String) {
  for streaming in [false, true] {
    let page = Page(body: input, runs: false, streaming: streaming)
    #expect(page.targets.isEmpty)
    let blocks = page.blocks
    let text = blocks.map(\.renderedText).joined(separator: "\n")
    #expect(text.trimmingCharacters(in: .newlines) == expected)
    // Code spans keep their styling: the tag is shown as code, not as prose.
    if input.contains("`") {
      let code = blocks.flatMap { block -> [String] in
        guard case .paragraph(let inline) = block else { return [] }
        return inline.runs.flatMap { run -> [String] in
          guard case .text(let text) = run else { return [] }
          return text.runs.filter { $0.inlinePresentationIntent == .code }.map {
            String(text[$0.range].characters)
          }
        }
      }
      #expect(code == ["<Button>"])
    }
  }
}
@Test func tagsStillRenderAfterCommentsAndEscapedBackslashes() {
  let input = #"""
    - Use <!-- <badge label="Literal"/> --> <badge label="List"/>

    | Status |
    | --- |
    | \\<badge label="Table"/> |
    """#
  let page = Page(body: input, runs: false)
  let blocks = page.blocks
  #expect(blocks.map(\.renderedText) == [#"Use <!-- <badge label="Literal"/> --> List"#, "Status\n\\Table"])
}
@Test(arguments: [1, 2]) func aFenceAtTheStartOfADetailKeepsItsTagsInert(examples: Int) {
  let example = """
    <row title="Example">```xml
    </row>
    <row title="Example only" copy="demo"/>
    ```
    </row>
    """
  let body =
    Array(repeating: example, count: examples).joined(separator: "\n")
    + "\n<row title=\"Next\" copy=\"next\"/>"
  let page = Page(body: body, runs: false)
  #expect(page.targets.map(\.title) == Array(repeating: "Example", count: examples) + ["Next"])
  #expect(page.targets.last?.actions == [.copy("next")])
  for target in page.targets.dropLast() {
    #expect(
      target.actions.first?.kind
        == .detail(
          "## Example\n\n```xml\n</row>\n<row title=\"Example only\" copy=\"demo\"/>\n```"))
  }
}
@Test(arguments: [#"<row title="Missing" open="notes.txt"/>"#, #"<row copy="x"/>"#])
func aDroppedRowPreservesSurroundingEmphasis(row: String) {
  let page = Page(body: "**Before \(row)after**", runs: false)
  var bold = AttributedString("Before after")
  bold.inlinePresentationIntent = .stronglyEmphasized
  #expect(page.targets.isEmpty)
  #expect(page.blocks == [.paragraph(PageInline(runs: [.text(bold)]))])
}
@Test func largeTagInputHasBoundedProcessingCost() {
  let input =
    "<card" + String(repeating: " ", count: 12_000) + "<\n"
    + String(repeating: "<badge label=\"Ready\"/>", count: 4000)
  let start = ContinuousClock.now
  #expect(text(input).contains("Ready"))
  #expect(ContinuousClock.now - start < .seconds(1))
}

private func text(_ body: String, streaming: Bool = false) -> String {
  document(body, streaming: streaming).blocks.map(\.renderedText).joined(separator: "\n")
}
