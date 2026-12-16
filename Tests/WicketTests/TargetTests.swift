import Foundation
import Testing

@testable import WicketApp

@Test func replyRowsBecomeTargetsWhereTheyStand() throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let note = root.appending(path: "note.txt")
  try Data("hi".utf8).write(to: note)
  let reply = """
    Short answer.
    <row title="Swift Testing" subtitle="Apple's guide" open="https://developer.apple.com/documentation/testing"/>
    More text.
    <row title="The note" open="\(note.path)" icon="doc.text"/>
    <row title="Copy it" copy="42" icon="no.such.symbol" target="#9"/>
    <row title="Why?" ask='Why is it 42?' action="Ask why"/>
    `<row title="Literal" copy="no"/>`
    """
  let page = Page(body: reply)
  // Each row stays where it was written, with its id and icon; code stays text.
  let literal = #"<row title="Literal" copy="no"/>"#
  var code = AttributedString(literal)
  code.inlinePresentationIntent = .code
  #expect(
    page.blocks == [
      .paragraph("Short answer."),
      .rows([PageItem(target: "#0", title: "Swift Testing", subtitle: "Apple's guide", icon: "link")]),
      .paragraph("More text."),
      .rows([
        PageItem(target: "#1", title: "The note", icon: "doc.text", file: note),
        PageItem(target: "#2", title: "Copy it", icon: "doc.on.doc"),
        PageItem(target: "#3", title: "Why?", icon: "sparkles"),
      ]),
      .paragraph(PageInline(runs: [.text(code)])),
    ])
  let blocks = page.blocks
  #expect(blocks[1].holds("#0") && blocks[3].holds("#1") && blocks[3].holds("#3"))
  #expect(page.targets.map(\.id) == ["#0", "#1", "#2", "#3"])
  #expect(page.targets.map(\.title) == ["Swift Testing", "The note", "Copy it", "Why?"])
  #expect(page.targets[0].subtitle == "Apple's guide")
  #expect(
    page.targets.map(\.actions) == [
      [.open(URL(string: "https://developer.apple.com/documentation/testing")!)],
      [.open(note)], [.copy("42")], [.agent("Why is it 42?", title: "Ask why")],
    ])
  // A known symbol is kept; an unknown one falls back to the action's own icon.
  #expect(page.targets.map(\.icon) == ["link", "doc.text", "doc.on.doc", "sparkles"])
}

@Test func aReplyWithoutTargetsIsUnchangedAndAnUnfinishedTagWaits() {
  let plain = Page(body: "Plain <b>text</b>")
  #expect(plain.blocks == [.paragraph("Plain <b>text</b>")])
  for streams in [false, true] {
    let page = Page(body: "Text\n<row title=\"Half\" copy=\"x", streaming: streams)
    // Completed, the unfinished tag stays text after "Text"; streaming, it waits unseen.
    let first = page.blocks.first
    #expect(
      page.targets.isEmpty
        && (streams ? first == .paragraph("Text") : first?.renderedText.hasPrefix("Text") == true))
  }
}

@Test func unsafeOrIncompleteTargetsAreDroppedAndRowsWithoutActionsShown() throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let script = root.appending(path: "run.sh")
  try Data("echo hi".utf8).write(to: script)
  let program = root.appending(path: "program")
  try Data("x".utf8).write(to: program)
  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
  let dropped = [
    #"<row title="Script" open="\#(script.path)"/>"#,
    #"<row title="Program" open="\#(program.path)"/>"#,
    #"<row title="Missing" open="/no/such/file.txt"/>"#,
    #"<row title="Script URL" open="javascript:alert(1)"/>"#,
    #"<row title="File URL" open="file://\#(root.path)"/>"#,
    #"<row title="Relative" open="notes.txt"/>"#,
    #"<row title="Two" open="https://example.com" copy="x"/>"#,
    #"<row open="https://example.com"/>"#,
    #"<row title="  " copy="x"/>"#,
    #"<row title="Refused detail" open="\#(script.path)">More</row>"#,
  ]
  for tag in dropped {
    let page = Page(body: "Answer\n" + tag)
    #expect(page.targets.isEmpty && page.blocks == [.paragraph("Answer")], Comment(rawValue: tag))
  }
  let kept = Page(
    body: #"<row title="Home" open="~"/><row title="Mail" open="mailto:a@b.co"/>"#)
  #expect(kept.targets.count == 2)
  #expect(kept.targets[0].actions == [.open(URL(fileURLWithPath: NSHomeDirectory()))])
  // A row with no action and no detail only shows, its unknown icon left out.
  let shown = Page(body: #"<row label="Owner" value="Ada" icon="no.such.symbol"/>"#)
  #expect(
    shown.targets.isEmpty && shown.blocks == [.properties([PageItem(label: "Owner", value: "Ada")])])
  let quiet = Page(body: ##"<row label="9:00" title="Standup" icon="clock" target="#3"/>"##)
  #expect(
    quiet.targets.isEmpty
      && quiet.blocks == [.rows([PageItem(label: "9:00", title: "Standup", icon: "clock")])])
}

@Test func targetsFollowReadingOrderAcrossItemsCodeAndJSONItems() {
  let body = """
    <row title="First" copy="1"/>
    <columns><tile title="Father Carpenter" icon="cup.and.saucer" open="https://maps.apple.com/?q=a" action="Open in Maps">
    Courtyard, filter coffee.
    </tile><tile label="Oslo" title="€3" open="https://maps.apple.com/?q=b"/></columns>
    <card title="Plain" tone="warning" copy="never" icon="no.such.symbol">Only words.</card>
    <card icon="cloud">
    <row title="Inside" copy="2"/>

    ```sh
    ls -la
    ```
    </card>
    """
  let json = [
    Row(id: "#0", title: "Hash", actions: [.copy("h")]), Row(id: "last", title: "Last", actions: []),
  ]
  let page = Page(body: body, items: json)
  #expect(
    page.targets.map(\.title) == ["First", "Father Carpenter", "€3", "Inside", "Code", "Hash", "Last"])
  // A JSON item keeps its id; one that looks like a body id gets another, so they never meet.
  #expect(page.targets.map(\.id) == ["#0", "#1", "#2", "#3", "#4", "##0", "last"])
  #expect(page.targets[1].actions.map(\.label) == ["Show details", "Open in Maps"])
  // A card is only a box: its icon, if it exists, and nothing it names to do.
  // JSON items follow the body as rows, with their own ids resolved.
  #expect(
    page.blocks == [
      .rows([PageItem(target: "#0", title: "First", icon: "doc.on.doc")]),
      .columns([
        .tile(PageItem(target: "#1", title: "Father Carpenter", icon: "cup.and.saucer")),
        .tile(PageItem(target: "#2", label: "Oslo", title: "€3", icon: "link")),
      ]),
      .card(icon: nil, [.paragraph("Only words.")]),
      .card(
        icon: "cloud",
        [
          .rows([PageItem(target: "#3", title: "Inside", icon: "doc.on.doc")]),
          .code("ls -la", target: "#4"),
        ]),
      .rows([
        PageItem(target: "##0", title: "Hash", icon: "app"),
        PageItem(target: "last", title: "Last", icon: "app"),
      ]),
    ])
}

@Test(arguments: ["```", "~~~~"])
func appendedJSONItemsAreOutsideAnUnclosedFence(_ fence: String) {
  let row = Row(id: "after", title: "After code", actions: [.copy("value")])
  let page = Page(body: "\(fence)sh\necho hi", items: [row])
  #expect(page.targets == [row])
  #expect(page.blocks.first == .code("echo hi", target: nil))
  #expect(page.blocks.last?.holds(row.id) == true)
}

@Test func appendedJSONItemsResolveTheirFullIDs() {
  let prefix = String(repeating: "x", count: 300)
  let ids = [prefix, prefix + "suffix", "both ' and \"", "two\nlines", "0", "#0"]
  let rows = ids.enumerated().map { index, id in
    let title = index == 0 ? prefix + #" That's "long""# : "Item \(index)"
    return Row(id: id, title: title, actions: [.copy("Value \(index)")])
  }
  let owner = Page.Owner.command("extension:notes")
  let page = Page(body: #"<row title="Body" copy="body"/>"#, items: rows, owner: owner)
  #expect(page.ownedTargets.allSatisfy { $0.owner == owner })
  let items = page.blocks.flatMap { block -> [PageItem] in
    if case .rows(let items) = block { return items }
    return []
  }
  #expect(items.map(\.title) == ["Body"] + rows.map(\.title))
  #expect(
    items.map(\.target) == ["#0", prefix, prefix + "suffix", "both ' and \"", "two\nlines", "0", "##0"])
  #expect(
    items.map { item in page.targets.first { $0.id == item.target }?.actions.first }
      == [.copy("body")] + rows.map { $0.actions.first })
}

/// A fenced code block copies its text, without the final line break, from a button the host draws; a
/// block still streaming, one in an item's detail and code elsewhere are only shown.
@Test func aCodeBlockIsATargetThatCopiesIt() {
  let body = """
    Run `ls` or:

    ```sh
    du -ah ~ | sort -h
    ```
    <row title="Later" copy="x">
    ```
    in the detail
    ```
    </row>
    > ```
    > quoted
    > ```
    """
  let page = Page(body: body)
  #expect(page.targets.map(\.id) == ["#0", "#1", "#2"])
  #expect(page.targets[0].actions == [.copy("du -ah ~ | sort -h", title: "Copy code")])
  #expect(page.targets[0].icon == "doc.on.doc")
  let blocks = page.blocks
  #expect(blocks.contains(.code("du -ah ~ | sort -h", target: "#0")))
  #expect(blocks.last == .quote([.code("quoted", target: "#2")]) && blocks.last?.holds("#2") == true)
  let withoutCopy = Page(body: body, copies: false).blocks
  #expect(withoutCopy.contains(.code("du -ah ~ | sort -h", target: nil)))
  #expect(withoutCopy.last == .quote([.code("quoted", target: nil)]))
  // Still streaming, a block is no target; beside a list, none is.
  #expect(Page(body: "```sh\ndu -ah").targets.isEmpty)
  #expect(Page(body: "```sh\nls\n```", copies: false).targets.isEmpty)
}

/// What is code is decided by the parse the renderer draws, so a tag in code never becomes a target, a
/// closing tag in code never ends a detail, and a fence written straight after a card's tag keeps its
/// button.
@Test func codeStaysCodeWhereverItIsWritten() {
  let body = """
    <card>
    ```xml
    <tile title="Literal" copy="no"/>
    </card>
    ```
    `<row title="Inline" copy="no"/>`
    </card>
    <tile title="Day" copy="d">
    Close it with `</tile>`.
    </tile>
    """
  let page = Page(body: body)
  #expect(page.targets.map(\.title) == ["Code", "Day"])
  #expect(
    page.targets[0].actions == [.copy("<tile title=\"Literal\" copy=\"no\"/>\n</card>", title: "Copy code")])
  #expect(
    page.targets[1].actions.first?.kind
      == .detail(
        "## Day\n\nClose it with `</tile>`.",
        action: Row(id: "action", title: "Day", icon: "doc.on.doc", actions: [.copy("d")])))
  let blocks = page.blocks
  #expect(blocks.contains { $0.holds("#0") })
  #expect(blocks.map(\.renderedText).joined().contains(#"<row title="Inline" copy="no"/>"#))
}

/// The copy button goes on the block the page made a target, found by where it starts, never by its text.
@Test func aCopyButtonFindsItsBlockByPosition() {
  let page = Page(body: "Indented:\n\n    ls\n\nFenced:\n\n```\nls\n```")
  #expect(page.targets.map(\.id) == ["#0"])
  let blocks = page.blocks
  #expect(blocks[1] == .code("ls", target: nil) && blocks[3] == .code("ls", target: "#0"))
}

/// A fence closes by cmark's own rules, in quotes and lists too; while a reply streams, a closing fence
/// counts only once its line is complete, and a tag being written shows nothing until it is.
@Test func aFenceClosesAsCmarkReadsIt() {
  func copies(_ body: String, streaming: Bool = false) -> Int {
    Page(body: body, streaming: streaming).targets.filter {
      $0.actions.first?.label == "Copy code"
    }.count
  }
  // A quote marker inside an open fence is code, not the end of a quote.
  #expect(copies("```sh\nls\n> ```", streaming: true) == 0 && copies("```sh\nls\n> ```") == 0)
  #expect(copies("> ```\n> ls\n>\t```") == 1 && copies("- ```\n  ls\n  ```") == 1)
  // A quote or list that ends is no closing fence.
  #expect(copies("> ```\n> ls\n\nAfter") == 0 && copies("1. ```\n   ls\n2. ```") == 0)
  #expect(copies("```\nls\n```", streaming: true) == 0 && copies("```\nls\n```\n", streaming: true) == 1)
  #expect(copies("```\nls\n```") == 1 && copies("````\n```\n```") == 0)
  // The same after other blocks, which the check of each fence does not read again.
  #expect(copies("Intro\n\n```\nls\n```\n\n> ```\n> ls\n>\t```\n\n- a\n- ```\n  ls\n  ```") == 3)
  #expect(copies("Intro\n\n```\nls\n```\n\n> ```\n> ls\n\nAfter\n\n1. ```\n   ls\n2. ```") == 1)
  #expect(document("Text\n<tile title=\"A > B", streaming: true).blocks.map(\.renderedText) == ["Text"])
  #expect(document("3 < 4", streaming: true).blocks.map(\.renderedText) == ["3 < 4"])
}

@MainActor @Test func aClosingFenceAtTheEndCountsWhenTheTurnEnds() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let (model, fake) = try await answered("Run:\n\n```sh\nls\n```", root: root)
  #expect(await eventually { model.agent.answer.hasSuffix("```") })
  #expect(model.navigator.results.isEmpty)
  fake.end()
  #expect(await eventually { model.navigator.results.map(\.row.title) == ["Code"] })
  await model.finish()
}

/// Opened from its detail, an item's action is the one it was parsed as, never rebuilt from markup.
@Test func anItemsActionIsTheSameOnItsDetail() throws {
  let long = String(repeating: "a", count: 350) + #" "x""#
  let page = Page(body: #"<tile label="Wed" title="14° 8°" copy='\#(long)'>Dry.</tile>"#)
  guard case .detail(let detail, let action) = page.targets.first?.actions.first?.kind else {
    Issue.record("No detail")
    return
  }
  #expect(detail == "## Wed · 14° 8°\n\nDry.")
  let opened = Page(body: detail, items: action.map { [$0] } ?? [])
  #expect(opened.targets.map(\.actions) == [[.copy(long)]] && opened.targets[0].title == "14° 8°")
}

@Test func aBodyCopyKeepsLongMarkdownAndItsDetail() throws {
  let draft =
    "## Rückblick\n\n" + String(repeating: "A **draft** with café notes.\n\n", count: 50) + """
      ```xml
      </row>
      ```
      """
  #expect(draft.utf8.count > 1024)
  let body = "<row title=\"Report\" copy-body=\"true\" action=\"Copy report\">\n\n\(draft)\n\n</row>"
  let page = Page(body: body)
  let target = try #require(page.targets.first)
  let copy = RowAction.copy(draft, title: "Copy report")
  #expect(page.targets.count == 1)
  #expect(page.blocks == [.rows([PageItem(target: "#0", title: "Report", icon: "doc.on.doc")])])
  #expect(
    target.actions == [
      copy,
      RowAction(
        .detail(
          "## Report\n\n\(draft)",
          action: Row(id: "action", title: "Copy report", icon: "doc.on.doc", actions: [copy]))),
    ])
  #expect(Page(body: String(body.dropLast("</row>".count)), streaming: true).targets.isEmpty)
}

@MainActor @Test func cancellingAnOpenBodyCopyShowsTheDraftWithoutAnAction() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let draft = """
    <row title="Copy draft" copy-body="true">
    ## Draft

    The first **paragraph**.

    <row title="A tag in the draft" target="#0"/>

    The second paragraph.
    """
  let (model, fake) = try await answered(draft, root: root)
  let navigator = model.navigator
  let surface = RecordingSurface()
  navigator.surface = surface
  #expect(await eventually { model.agent.answer == draft })
  #expect(navigator.results.isEmpty)
  #expect(navigator.escape())
  #expect(await eventually { surface.presentation.agent?.busy == false && fake.stopped })
  let page = try #require(surface.presentation.page)
  let blocks = page.blocks
  let text = blocks.map(\.renderedText).joined(separator: "\n")
  #expect(text.contains("Draft") && text.contains("The first paragraph."))
  #expect(text.contains("The second paragraph.") && text.contains("<row title="))
  #expect(page.targets.isEmpty)
  await model.finish()
}

@MainActor @Test func aStreamedBodyCopyWaitsForTheFinalClosingTag() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let opening = #"<row title="Copy draft" copy-body="true">"# + "\n"
  let firstChunk = "Close it with `</row>"
  let (model, fake) = try await answered(opening + firstChunk, root: root)
  let navigator = model.navigator
  let surface = RecordingSurface()
  navigator.surface = surface
  #expect(await eventually { model.agent.answer == opening + firstChunk })
  #expect(navigator.results.isEmpty)

  let draft = firstChunk + "` and check the result."
  fake.text("` and check the result.")
  #expect(await eventually { model.agent.answer == opening + draft })
  #expect(navigator.results.isEmpty)

  let tail = "\n</row>\n" + #"<row title="Follow-up" ask="What comes next?"/>"#
  fake.text(tail)
  #expect(await eventually { model.agent.answer == opening + draft + tail })
  #expect(navigator.results.isEmpty)
  fake.end()
  #expect(await eventually { surface.presentation.rows.map(\.row.title) == ["Copy draft", "Follow-up"] })
  navigator.move(1)
  let target = try #require(navigator.selected)
  navigator.run()
  #expect(surface.count(.run(.copy(draft), from: target)) == 1)
  await model.finish()
}

@Test func aBodyCopyNeedsContentAndCountsAsAnAction() {
  let rejected = [
    #"<row title="Empty" copy-body="true"/>"#,
    "<row title=\"Blank\" copy-body=\"true\">\n </row>",
    #"<row title="Invalid flag" copy-body="false">Draft</row>"#,
    #"<row title="Duplicate" copy-body="true" copy-body="true">Draft</row>"#,
    #"<row title="Two copies" copy-body="true" copy="Other">Draft</row>"#,
    #"<row title="Copy and ask" copy-body="true" ask="Edit this">Draft</row>"#,
  ]
  for tag in rejected {
    let page = Page(body: tag)
    #expect(page.targets.isEmpty && page.blocks.isEmpty, Comment(rawValue: tag))
  }
  let title = String(repeating: "é", count: 2048)
  let oversized = Page(body: "<row title=\"\(title)\" copy-body=\"true\">Draft</row>")
  #expect(oversized.targets.isEmpty)
}

/// Bars and badges only show, and have no detail; every tag keeps only what its kind shows, and only a
/// badge has a tone.
@Test func eachTagKeepsOnlyItsOwnAttributes() {
  let body = """
    <progress label="Disk" value="70%" percent="70" tone="negative" icon="internaldrive" copy="x">Hidden</progress>
    <badge label="Ready" tone="positive" icon="checkmark" title="T">Hidden too</badge> after
    <columns gap="0" icon="cloud"><tile title="A" tone="negative"/></columns>
    """
  let page = Page(body: body)
  #expect(page.targets.isEmpty)
  #expect(
    page.blocks == [
      .progresses([PageItem(label: "Disk", value: "70%", percent: 70)]),
      .paragraph(PageInline(runs: [.badge(PageItem(label: "Ready", tone: "positive")), .text(" after")])),
      .columns([.tile(PageItem(title: "A"))]),
    ])
  // Still streaming, a bar shows and what it holds does not.
  for streams in [false, true] {
    let page = Page(body: "<progress label=\"A\" percent=\"5\">Body", streaming: streams)
    #expect(page.blocks == [.progresses([PageItem(label: "A", percent: 5)])])
  }
}

@Test func placedItemsShareIDsAndKeepTheirActions() throws {
  let view = try JSONDecoder().decode(
    ProviderView.self,
    from: Data(
      #"""
      {"body":"<row item=\"rain\" title=\"Ignored\"/>\n<tile item=\"rain\"/>\n<row item=\"missing\"/>",
       "items":[{"id":"rain","title":"Rain","value":"5 mm",
                 "detail":"Showers","actions":[{"type":"run","action":"show-day"}]},
                {"id":"sun","title":"Sun"}]}
      """#.utf8))
  let page = Page(body: view.body ?? "", items: view.items)
  #expect(page.targets.map(\.id) == ["rain", "sun"])
  let row = try #require(page.blocks.flatMap(\.rows).first)
  #expect(row.title == "Rain" && row.value == "5 mm")
  #expect(page.targets.first?.actions.last == .run(Address(action: "show-day")))
  #expect(page.warnings.count == 3)
}

@Test func aRowsContentIsItsDetail() {
  let body = """
    <row title="Standup" subtitle="09:30 · 15 min" open="https://meet.example.com/a" action="Join in Meet">
    **Agenda**: the release.
    <row title="Notes" copy="notes"/>
    </row>
    After.
    """
  let page = Page(body: body)
  #expect(page.targets.map(\.id) == ["#0"])
  // Closed it is a row: its content, and the rows in it, are not part of the page.
  #expect(
    page.blocks == [
      .rows([
        PageItem(target: "#0", title: "Standup", subtitle: "09:30 · 15 min", disclosure: true, icon: "link")
      ]),
      .paragraph("After."),
    ])
  let actions = page.targets[0].actions
  #expect(actions.first?.label == "Show details" && actions.last?.label == "Join in Meet")
  guard case .detail(let detail, let action) = actions[0].kind else {
    Issue.record("No detail")
    return
  }
  // Its own page: the title as heading, the content, then its action as a row of its own.
  let opened = Page(body: detail, items: action.map { [$0] } ?? [])
  #expect(detail.hasPrefix("## Standup\n\n**Agenda**: the release."))
  #expect(opened.targets.map(\.title) == ["Notes", "Join in Meet"])
  #expect(
    opened.targets[1].actions == [.open(URL(string: "https://meet.example.com/a")!, title: "Join in Meet")])
  // A detail alone is enough for a target; still streaming, it shows but cannot be chosen yet, and
  // what follows is its content, not the page.
  let open = Page(body: "Week\n<row title=\"Tue\" icon=\"cloud.rain\">Rain all day")
  #expect(
    open.targets.isEmpty
      && open.blocks == [.paragraph("Week"), .rows([PageItem(title: "Tue", icon: "cloud.rain")])])
  let closed = Page(body: "Week\n<row title=\"Tue\" icon=\"cloud.rain\">Rain all day</row>")
  #expect(closed.targets.map(\.icon) == ["cloud.rain"] && closed.targets[0].actions.count == 1)
  // Nothing between the tags is no detail: Return opens the row's own action, not an empty page.
  let empty = Page(body: "<row title=\"DB\" open=\"https://www.bahn.de\">\n</row>")
  #expect(empty.targets.first?.actions == [.open(URL(string: "https://www.bahn.de")!, title: nil)])
}

/// A conversation whose answer is `reply`, through the real session and a fake agent.
@MainActor private func answered(_ reply: String, root: URL) async throws -> (LauncherModel, FakeAgent) {
  let model = LauncherModel.testing(in: root)
  let fake = FakeAgent()
  model.agent.connect = { _, _, _ in fake }
  model.navigator.input = "What is on today?"
  model.navigator.send()
  #expect(await eventually { fake.running })
  fake.text(reply)
  return (model, fake)
}

@MainActor @Test func targetsShareOneSelectionAndReturnRunsTheSelectedOne() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let (model, fake) = try await answered(
    "Here.\n<tile title=\"Docs\" open=\"https://example.com\" action=\"Read the docs\"/>\n<row title=\"Next\" ask=\"What about tests?\"/>",
    root: root)
  fake.end()
  #expect(await eventually { !model.agent.busy })
  #expect(model.navigator.results.map(\.provider) == ["answer", "answer"])
  // Return still sends the follow-up until an arrow key selects a target.
  #expect(
    model.navigator.selection == nil && model.navigator.selected == nil
      && model.navigator.returnAction == .send(model.navigator.input))
  model.navigator.move(-1)
  #expect(model.navigator.selectedTarget == "#0" && model.navigator.returnAction?.label == "Read the docs")
  model.navigator.move(1)
  #expect(model.navigator.selected?.row.title == "Next" && model.navigator.selectedTarget == "#1")
  model.navigator.move(1)
  #expect(model.navigator.selected?.row.title == "Next")
  model.navigator.move(-1)
  model.navigator.move(-1)
  #expect(model.navigator.selection == nil && model.navigator.returnAction == .send(model.navigator.input))
  model.navigator.move(1)
  #expect(model.navigator.selected?.row.title == "Docs")
  // Typing goes back to the follow-up.
  model.navigator.editInput("And")
  #expect(model.navigator.selection == nil && model.navigator.returnAction == .send(model.navigator.input))
  // The `<row ask>` action fills the input and sends nothing.
  model.navigator.move(1)
  model.navigator.move(1)
  #expect(model.navigator.selected?.row.actions == [.agent("What about tests?")])
  model.activateReturn()
  #expect(model.navigator.input == "What about tests?" && !model.agent.busy && model.agent.previous.isEmpty)
  #expect(model.navigator.selection == nil && model.navigator.returnAction == .send(model.navigator.input))
  await model.finish()
}

@MainActor @Test func arrowKeysSkipPlainTilesWithinAnAnswerRow() async throws {
  let folder = try scratch()
  defer { removeHeadlessScratch(folder) }
  let model = LauncherModel.testing(in: folder)
  let nav = model.navigator
  let surface = RecordingSurface()
  nav.surface = surface
  try await finishTurn(
    model, "Returns",
    """
    <tile title="Copy" copy="42"/>
    <tile title="42"/>
    <tile title="Ask" ask="Why?"/>
    """)
  surface.tileGrids.record(["#0", nil, "#1"], columns: 3)
  nav.move(1)
  #expect(nav.selectedTarget == "#0")
  #expect(nav.stepField(1))
  #expect(nav.selectedTarget == "#1")
  #expect(nav.stepField(-1))
  #expect(nav.selectedTarget == "#0")
  await model.finish()
}

@MainActor @Test func aSelectionSurvivesStreamingAndAStaleClickIsIgnored() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let (model, fake) = try await answered("<row title=\"One\" copy=\"1\"/>\n", root: root)
  #expect(await eventually { model.navigator.results.count == 1 })
  model.navigator.move(1)
  #expect(model.navigator.selectedTarget == "#0")
  fake.text("<tile title=\"Two\" copy=\"2\">Still writ")
  #expect(await eventually { model.agent.answer.contains("Still") })
  // An unfinished tile is no target yet; the selection stays where it was.
  #expect(model.navigator.results.count == 1 && model.navigator.selectedTarget == "#0")
  fake.text("ing.</tile>\n<row title=\"Three\" copy=\"3\"/>")
  #expect(await eventually { model.navigator.results.count == 3 })
  #expect(model.navigator.selectedTarget == "#0")
  // A click from another page, or on a target this page does not have, does nothing.
  let revision = try #require(model.navigator.page?.targetRevision)
  #expect(
    !model.navigator.clickTarget("#2", revision: "an older answer") && model.navigator.selectedTarget == "#0")
  #expect(!model.navigator.clickTarget("#7", revision: revision) && model.navigator.selectedTarget == "#0")
  #expect(model.navigator.clickTarget("#2", revision: revision) && model.navigator.selectedTarget == "#2")
  #expect(model.navigator.returnAction == .copy("3"))
  fake.end()
  await model.finish()
}

@MainActor @Test func aReplacedStreamingAnswerRequiresAFreshPickOrClick() async throws {
  let folder = try scratch()
  defer { removeHeadlessScratch(folder) }
  let model = LauncherModel.testing(in: folder)
  model.store.update { $0.agent.streamAnswers = true }
  let nav = model.navigator
  let surface = RecordingSurface()
  nav.surface = surface
  let fake = FakeAgent()
  model.agent.connect = { _, _, _ in fake }
  nav.send("Question")
  try #require(await eventually { fake.running })
  fake.text("<row title=\"First\" copy=\"First\"/>\n\n")
  try #require(await eventually { surface.presentation.page?.targets.first?.title == "First" })
  let first = try #require(nav.results.first)
  let revision = try #require(surface.presentation.page?.targetRevision)
  nav.move(1)
  try #require(nav.selection == first.id)

  fake.text("More prose.\n\n<row title=\"Appended\" copy=\"Appended\"/>\n\n")
  try #require(await eventually { surface.presentation.page?.targets.count == 2 })
  #expect(nav.selection == first.id && surface.presentation.page?.targetRevision == revision)

  fake.tool("Checking")
  #expect(nav.selection == nil && surface.presentation.page?.targets.isEmpty == true)
  fake.text("<row title=\"Replacement\" copy=\"Replacement\"/>\n\n", message: "next")
  try #require(await eventually { surface.presentation.page?.targets.first?.title == "Replacement" })
  #expect(nav.results.first?.id == first.id)
  nav.run()
  #expect(!nav.clickTarget(first.row.id, revision: revision))
  #expect(surface.effects.isEmpty)

  let replacement = try #require(surface.presentation.page?.targetRevision)
  #expect(nav.clickTarget(first.row.id, revision: replacement))
  #expect(surface.effects.contains(.run(.copy("Replacement"), from: nav.results.first)))
  await model.finish()
}

@MainActor @Test func aDetailOpensWithoutTheModelAndEscapeReturnsToTheSelection() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let (model, fake) = try await answered(
    "Week\n<row title=\"Mon\" copy=\"m\"/>\n<row title=\"Tue\" subtitle=\"Rain\">Rain until 15:00.\n<row title=\"Radar\" open=\"https://example.com/radar\"/></row>",
    root: root)
  fake.end()
  #expect(await eventually { !model.agent.busy && model.navigator.results.count == 2 })
  let base = model.navigator.pageTurn
  model.navigator.move(1)
  model.navigator.move(1)
  #expect(
    model.navigator.selected?.row.title == "Tue" && model.navigator.returnAction?.label == "Show details")
  #expect(model.activateReturn())
  // Its own page, with nothing selected: the follow-up still has Return. No new question was asked.
  #expect(
    model.navigator.inDetail
      && model.navigator.page?.blocks.prefix(2) == [.heading(2, "Tue"), .paragraph("Rain until 15:00.")])
  #expect(
    model.navigator.pageTurn != base && model.navigator.selection == nil
      && model.navigator.returnAction == .send(model.navigator.input))
  #expect(fake.prompts.count == 1 && model.agent.previous.isEmpty)
  #expect(model.navigator.results.map(\.row.title) == ["Radar"])
  // A click from the page under it no longer counts.
  #expect(!model.navigator.clickTarget("#0", revision: base))
  model.navigator.move(1)
  #expect(model.navigator.returnAction == .open(URL(string: "https://example.com/radar")!))
  // Escape goes back to the answer with the same target selected, and only then ends the conversation.
  #expect(model.navigator.escape())
  #expect(
    !model.navigator.inDetail && model.navigator.pageTurn == base
      && model.navigator.selected?.row.title == "Tue")
  #expect(model.agent.active)
  await model.finish()
}

@MainActor @Test func anExtensionBodyRunsItsOwnCommandWithASubmittedRequest() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  // Logs every request; the day view is a page of its own, the week view holds run targets.
  let script = """
    import json, sys
    request = json.load(sys.stdin)
    open('log.jsonl', 'a').write(json.dumps(request) + '\\n')
    if request.get('action') == 'show-day':
        print(json.dumps({'body': '## ' + request['fields']['day']}))
    else:
        print(json.dumps({'body': '## Week\\n<columns><tile item="rain"/></columns>',
           'items': [{'id': 'rain', 'title': 'Rain', 'label': 'Tue', 'icon': 'cloud.rain',
                     'actions': [{'type': 'run', 'action': 'show-day', 'fields': {'day': 'tue'}}]},
                    {'id': 'radar', 'title': 'Radar', 'actions': [{'type': 'copy', 'text': 'radar'}]}],
          'actions': [{'type': 'copy', 'text': 'week'}]}))
    """
  let folder = try extensionFolder(root, script: "", fields: ["command": ["/usr/bin/python3", "main.py"]])
  try Data(script.utf8).write(to: folder.appending(path: "main.py"))
  let model = LauncherModel.testing(in: root)
  model.store.update { $0.providers = [.init("extension:test")] }
  await model.extensions.reload()
  model.navigator.go(Address(id: "test"))
  await model.navigator.settled()
  #expect(
    model.navigator.results.map(\.row.id) == ["rain", "radar"]
      && model.navigator.results.map(\.row.title) == ["Rain", "Radar"])
  // Nothing selected: Return runs the view's action, as before.
  #expect(model.navigator.returnAction == .copy("week"))
  model.navigator.move(1)
  #expect(model.navigator.returnAction?.label == "Run")
  #expect(model.activateReturn())
  await model.navigator.settled()
  #expect(model.navigator.page?.blocks == [.heading(2, "tue")])
  let log = try String(contentsOf: folder.appending(path: "log.jsonl"), encoding: .utf8)
    .split(separator: "\n").map { try JSONDecoder().decode(ProviderRequest.self, from: Data($0.utf8)) }
  #expect(log.last?.fields == ["day": "tue"] && log.last?.action == "show-day")
  await model.finish()
}

@MainActor @Test func aListNeverTouchesThePage() async throws {
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  let model = LauncherModel.testing(in: folder, official: true)
  let controller = PaletteController(model: model, drawsGlass: false, panel: PalettePanel())
  controller.show(orderFront: false, listen: false)
  for input in ["2+2", "c", ""] {
    model.navigator.input = input
    await model.navigator.settled()
    model.navigator.move(1)
  }
  // Nothing is drawn into the page for the root's list.
  #expect(
    controller.renderer.document == Page() && controller.renderer.renderedTurn.isEmpty
      && model.navigator.page == nil && controller.renderer.selected == nil)
  controller.hide()
  await model.finish()
}
