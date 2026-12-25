import CoreText
import Foundation
import Testing

@testable import WicketApp
@testable import emoji

private struct Reply: Decodable {
  struct Item: Decodable {
    let id: String
    let icon: String
    let title: String
    let section: String?
  }
  let layout: String
  let items: [Item]
}

private func reply(_ query: String, settings: [String: JSON] = [:]) -> String {
  answer(
    .object([
      "event": .string("view"), "fields": .object(["query": .string(query)]), "settings": .object(settings),
    ]))
}

private func items(_ query: String) throws -> [Reply.Item] {
  try JSONDecoder().decode(Reply.self, from: Data(reply(query).utf8)).items
}

@Test func emojiBrowsesTheWholeCollectionByCategory() throws {
  let json = reply("")
  // Well below the host's 1 MiB output limit.
  #expect(json.utf8.count < 300_000)
  let view = try JSONDecoder().decode(Reply.self, from: Data(json.utf8))
  #expect(view.layout == "grid" && view.items.count > 1_900)
  #expect(Set(view.items.map(\.id)).count == view.items.count)
  #expect(view.items.allSatisfy { $0.icon.count == 1 && !$0.title.isEmpty })
  // Each category is named once, on its first item.
  #expect(
    view.items.compactMap(\.section) == [
      "Smileys & Emotion", "People & Body", "Animals & Nature", "Food & Drink", "Travel & Places",
      "Activities", "Objects", "Symbols", "Flags",
    ])
  #expect(view.items.first?.section != nil && view.items.first?.title == "Grinning face")
}

@Test func emojiDrawsWithTheSystemFont() throws {
  let font = CTFontCreateWithName("AppleColorEmoji" as CFString, 32, nil)
  let missing = try items("").filter { item in
    let text = NSAttributedString(
      string: item.icon, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
    let runs = CTLineGetGlyphRuns(CTLineCreateWithAttributedString(text)) as! [CTRun]
    return runs.contains { run in
      var glyphs = [CGGlyph](repeating: 0, count: CTRunGetGlyphCount(run))
      CTRunGetGlyphs(run, CFRange(), &glyphs)
      return glyphs.contains(0)
    }
  }
  #expect(missing.isEmpty, "\(missing.map(\.title))")
}

@Test(arguments: [
  ("heart", "❤️"), ("❤", "❤️"), ("❤︎", "❤️"), ("❤️", "❤️"), ("Fire", "🔥"), (" fire ", "🔥"), ("lol", "😂"),
  (":tada:", "🎉"), ("thumbs_up", "👍"),
  ("+1", "👍"), ("-1", "👎"), ("?", "❓"), ("100", "💯"), ("idk", "🤷"), ("car", "🚗"), ("cat", "🐈"),
  ("t-shirt", "👕"), ("coffee", "☕"), ("woman tech", "👩‍💻"), ("tech woman", "👩‍💻"), ("flag ger", "🇩🇪"),
  ("us", "🇺🇸"), ("åland", "🇦🇽"), ("turkiye", "🇹🇷"), ("👍", "👍"),
])
func emojiSearchLeadsWithTheExpectedEmoji(_ query: String, _ expected: String) throws {
  #expect(try items(query).first?.icon == expected)
}

@Test func emojiSearchRanksNamesBeforeRelatedWords() throws {
  let hearts = try items("heart").map(\.icon)
  // A name with the word comes before an emoji only tagged with it, and before a longer word.
  let named = try #require(hearts.firstIndex(of: "💘"))
  let tagged = try #require(hearts.firstIndex(of: "🥰"))
  #expect(named < tagged)
  let suns = try items("sun").map(\.icon)
  #expect(try #require(suns.firstIndex(of: "🌞")) < #require(suns.firstIndex(of: "🌻")))
  #expect(try items("berry").map(\.icon) == ["🍓", "🫐"])
  #expect(try items("heart").allSatisfy { $0.section == nil })
  #expect(try items("zzzz").isEmpty && items(":").isEmpty)
}

@Test func emojiReturnActionFollowsTheSetting() throws {
  func kinds(_ settings: [String: JSON]) throws -> [RowAction.Kind]? {
    let view = try JSONDecoder().decode(ProviderView.self, from: Data(reply("tada", settings: settings).utf8))
    return view.items.first?.actions.map(\.kind)
  }
  #expect(try kinds([:]) == [.paste("🎉"), .copy("🎉")])
  #expect(try kinds(["returnAction": .string("paste")]) == [.paste("🎉"), .copy("🎉")])
  #expect(try kinds(["returnAction": .string("copy")]) == [.copy("🎉"), .paste("🎉")])
}

@Test func emojiSubmitSearchesAndUnknownActionsDoNot() {
  func submitted(_ action: String) -> String {
    answer(
      .object([
        "event": .string("action"), "action": .string(action), "fields": .object(["query": .string("tada")]),
      ]))
  }
  #expect(submitted("submit") == reply("tada"))
  #expect(submitted("other").contains("Unknown Emoji action."))
  #expect(answer(nil) == reply(""))
}

@MainActor @Test func emojiKeywordOpensTheGridAndCopyNeedsNoPermission() async throws {
  let root = try scratch()
  defer { try? FileManager.default.removeItem(at: root) }
  let model = LauncherModel.testing(in: root, official: true)
  model.store.start(watching: false)
  model.store.change { try $0.set("returnAction", to: "copy", forExtension: "emoji") }
  model.extensions.permissions = Permissions(
    status: { _ in .denied }, request: { _ in Issue.record("Unexpected permission request") })
  await model.extensions.reload()
  let surface = RecordingSurface()
  let nav = model.navigator
  nav.surface = surface
  nav.input = "emoji heart"
  await nav.settled()
  try #require(nav.selected?.provider == "extension:emoji")
  nav.run()
  await nav.settled()
  #expect(nav.collection?.isGrid == true)
  #expect(nav.input == "heart")
  #expect(nav.returnAction == .copy("❤️"))
  #expect(nav.selected?.row.actions.count == 2)
  await model.finish()
}
