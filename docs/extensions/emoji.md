# Emoji

Type `emoji` and press Return to browse, or add a search such as `emoji thumbs up`. Return pastes the selected emoji into the previous app. **⌘K** offers the other action.

Search uses official names and everyday words, so `lol`, `tada`, `+1`, `:tada:` and `idk` all work. Flags also match their two-letter country codes, such as `de`. The most common emoji for a word comes first, then matches in the name, then related words. Words can be incomplete and in any order.

With nothing typed, emoji appear by category in Unicode order, after the ones you used recently.

In Settings ▸ Extensions ▸ Emoji, **Return** (`returnAction`, default `paste`) chooses between **Paste into previous app** and **Copy to clipboard**. Pasting needs Accessibility access for Wicket. Copying works without it.

The collection is built in, so searches never use the network. It covers Emoji 17 without skin tone variants.

## Headless

Run `Wicket --extension emoji --input 'party'` and read each item's `icon` and `title`. Without `--input` it returns the whole collection.

## Data and license

Order and categories come from Unicode's `emoji-test.txt`. English names and keywords come from the Unicode CLDR. Both are © Unicode, Inc. under the Unicode License v3, included in full in `EmojiData.swift` beside this extension. Wicket adds a short list of common search words. To update the data, edit and run [`.generate.py`](https://github.com/pietz/wicket/blob/main/Sources/Extensions/emoji/.generate.py) in the repository.
