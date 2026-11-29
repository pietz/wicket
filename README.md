# Wicket

**Your own agent, one keystroke away, answering in UI instead of text.**

Press ⌥Space for apps, files, Calculator, Convert, Windows, Quicklinks, Shell, Clipboard, and on-device voice input. Ask your installed coding agent (Claude Code or Codex) anything and get a page built for the launcher. Ask it to keep an answer as a command and it writes an extension that answers without the model.

> **Alpha.** Wicket is at 0.x: expect rough edges and settings that change between versions. Bug reports are welcome as GitHub issues.

## Install

```sh
brew install --cask pietz/wicket/wicket
```

Or download `Wicket-<version>.dmg` from the [latest release](https://github.com/pietz/wicket/releases/latest) and drag Wicket to Applications. Wicket checks for updates through Sparkle every six hours by default. When an update is available, a dot appears on the menu bar icon and the next time you open the launcher, **Update Wicket to …** appears above the empty search results. Press Return to read the release notes and choose when to install, or use ⌘K ▸ **Dismiss** to hide the launcher notice until you quit Wicket. You can still open the update from the menu bar or check in Settings ▸ General.

**Requirements:** Apple silicon Mac, macOS 27. For the agent, install and sign in to [Claude Code](https://claude.com/claude-code) (`claude auth login`) or [Codex](https://github.com/openai/codex) (`codex login`).

Upgrading from 0.0.x: old settings and extensions do not carry over; Wicket never reads or deletes 0.0.x files.

## Using it

| Key | Does |
| --- | --- |
| ⌥Space | Open or close Wicket (change in Settings ▸ General) |
| ↑ ↓ or ⌃N ⌃P | Select a result |
| Return | Run the selected result |
| ⌘Return | Ask the agent what you typed (or about what is on screen when empty) |
| ⌘, | Open Settings in the launcher |
| ⌘K | All actions on the selected row (same as right-click) |
| Tab / ⇧Tab | Move into and between a command's fields |
| Escape | Go back one step: stop voice, cancel answer, leave command/conversation, clear, close |

Exact keyword + space + text matches come first (longest keyword wins), then pattern results (Calculator, Convert), then name matches. Name matches rank in three tiers, from exact matches to prefixes to looser matches. File and folder names that start with the query share the prefix tier, including exact names. Within each tier, usage for the same query breaks ties, and files and folders come last when usage is equal. When nothing matches strongly, **Ask agent** leads so Return sends your question.

Click selects; double-click runs. At the root, type a keyword and its text in the same bar, as in `weather Berlin` or `yt cats`. Return runs the selection and ⌘Return asks the agent with the full text. When the selected command or item has just one editable text field, Tab opens it with that field focused and any typed argument filled in. When there are multiple editable fields or an editable number field, Tab and ⇧Tab move between the root input and the field slots. Inside a command whose bar says “Ask about …”, Return with nothing selected asks the agent about that view.

Turn on **Only show results when typing** in Settings ▸ General (`"resultsOnlyWhenTyping": true` in `config.json`) to start with just the search field. Typing, pasting, dictating text or pressing ↓ reveals the results card. Clearing the field folds it again. An available update has its own row in the empty launcher. Press ↓ to show the full list. While folded, listening and problems are shown in the search pill. Return still runs the selected result, and a kept conversation reopens with its own card.

**Files** uses Spotlight from two characters. Each typed word starts a word in the file name. Desktop, Documents, Downloads, iCloud Drive, and `~/Library/CloudStorage` have a separate pool of matches from other visible home folders and mounted volumes. Wicket skips hidden, Library, build, dependency, and cache folders. The best filename matches make the shortlist. Ties favor files opened most recently, using the date added when no last-opened date is available, then shorter names without their file extensions. Return opens and ⌘K reveals. Scripts and installers only reveal.

**Calculator** answers inline as you type arithmetic (`12*7`, `200 + 10%`). Prefix `=` for functions (`sqrt`, `abs`, `sin`, `cos`, `log`, `round`, `mod(a; b)`), constants (`pi`, `e`), scientific notation, or `of` (`=10% of 200`, `=sqrt(9) + 2^3`). Calculator uses base-10 `log`, radians for trigonometry, and signed remainder for `mod`. Bare phone and date shapes stay in search (`=555-1234` or spaces around `-` subtract). Use ⌘Return for spoken math (“12 times 7”). Results follow your locale, mark rounding with `≈`, and copy at shown precision without grouping. ⌘K adds **Paste Result**, **Use Result** (continues at root), and **Copy Machine Number** (ASCII dot, when locale decimal ≠ `.`). Configure input format, output format, and precision in Settings ▸ Extensions ▸ Calculator. With locale input, `1,000` is a thousand only where the comma groups thousands.

**Convert** answers inline for length, mass, volume, speed, and temperature (`10 km in mi`) and for currency (`100 usd to eur`). Unit conversions work offline and currency uses Frankfurter rates. Return copies the number. Settings ▸ Extensions ▸ Convert lets you set the home currency, decimal places, and whether to copy the unit or currency code.

**Weather** shows current conditions and today's high and low when you type `weather Berlin`. Press Return for the full forecast.

**Calendar** opens to a seven-day agenda from the calendars on this Mac (Calendar.app accounts), with the next meeting or live call summarized beside the view picker. Type `calendar` or bind a hotkey. In unfiltered Agenda, Return with nothing selected joins a Google Meet, Zoom, Teams, or Webex call that is on or starts within ten minutes. Switch to **Week** for timed events on a grid. Search for **Calendar Week** at the root or bind it to a hotkey. Type to filter the current view by title, place, or calendar. Return on an Agenda event with a join link opens the call, and ⌘K shows its details. Other events, and calls whose link is too long for a row, open their details on Return; such a link's Join is in ⌘K. The first use asks for Calendar access. Hide calendars or all-day events in Settings ▸ Extensions ▸ Calendar, or ask the agent, which can also read your agenda.

**Quicklinks** opens your bookmarks and site searches. Add them in Settings ▸ Extensions ▸ Quicklinks ▸ Bookmarks or Site Searches, or ask the agent. Type `links` to browse, or a saved keyword with a query, such as `yt cats` after adding YouTube. Website icons appear after you first open their links. Sites without a cached icon show a globe. See the [Quicklinks recipe](Sources/WicketApp/Resources/extension-contract.md#quicklinks) for examples and hotkeys.

**Windows** moves the focused window with Left Half, Right Half, Maximize, Center (keeping its size), Next Display, or Restore. Type a move name or `window`. Wicket closes for the move and reports failures or partial moves, which Restore can undo. If Accessibility is missing, choose **Allow Accessibility for Wicket**.

Run **Left Half** or **Right Half** again to cycle widths. A full-height window already at half width on that side goes to two-thirds, then one-third, then back to half. **Restore** undoes the whole cycle in one step. When an app limits the window size, Wicket positions the size it accepts using the move's anchor.

Set the gap in Settings ▸ Extensions ▸ Windows and add moves under **Saved Moves**. Each move has an anchor, width and height percentages, and an optional keyword. **Save Current Window…** opens the same form with the nearest anchor and rounded sizes filled in.

**Shell** opens commands in your home folder. Type `> git status` and press Return. Choose the terminal in Settings ▸ Extensions ▸ Shell.

**Caffeinate** keeps your Mac and its display awake. Type `caff 2` and press Return for two hours, or `caff` and Tab to set minutes and seconds. With no duration, it stays awake until you turn it off. Open Caffeinate to see until when, and choose **Turn Off** to stop it. Running it again replaces the timer, which continues even after Wicket quits.

**Clipboard** is off by default; enable it in Settings ▸ Extensions, then type `clip` to search copied texts and images (Return pastes, requiring Accessibility). Keeps 500 entries for 30 days on-device outside the agent’s working folder, skipping items password managers mark concealed. Settings ▸ Extensions ▸ Clipboard shows storage and usage and lets you clear the saved history after confirmation.

**Command hotkeys.** Press ⌘K ▸ **Set Hotkey…** on an openable command like Weather, an item with a distinct action like Left Half, Settings, Agent History, or Clipboard. Calculator, Convert, and Shell answer from root patterns. Hidden actions, copy, paste, open, and reveal run without showing Wicket. Other supported actions open directly on their screen. None are set by default.

## Voice

**Listen when Wicket opens** is on by default in Settings ▸ Voice (`voice.enabled` in `config.json`). Check microphone access there or open the macOS Microphone privacy pane. Click the microphone to dictate whenever the screen accepts speech, even with automatic listening off. Wicket fills the search field without submitting. Any key takes over. If Wicket detects no speech within 3 seconds of audio reaching the speech analyzer, it stops listening. If the input sent only digital silence, Wicket shows a “No sound” hint. Transcription is Apple on-device speech with no audio saved. If the default mic is Bluetooth, Wicket uses another hardware mic for automatic listening when available to preserve playback quality. If Bluetooth is the only option, click the mic to start.

## The agent

If an extension, hotkey, permission, or voice fails, ask the agent why. It can read Wicket's diagnosis.

Runs your local `claude` or `codex` CLI with your config and MCP servers—Wicket stores no credentials. Configure agent, model, effort, permission mode, speed, and streaming (on by default) in Settings ▸ Agent. Changes apply on the next turn. Switching agents starts a new conversation. On permission prompts, ⌘Return allows once and Escape declines.

Replies render as keyboard-driven pages (rows, tiles, cards, charts, timelines, details, copyable code blocks). Asking from inside a command (⌘Return) passes its visible state as context.

While the agent works, a light sweeps along the divider above the footer and dims as the reply starts streaming. With Reduce Motion, it stays in place and pulses. After three seconds, elapsed time appears in the footer's left corner.

**Return to search after** in Settings ▸ Agent controls how long an idle conversation stays when you hide Wicket. Choose Immediately, 30 s, 1 min (default), 3 min, 5 min, 10 min, 15 min, or Never. In `config.json`, set `agent.answerRetentionSeconds` to `0`, `30`, `60`, `180`, `300`, `600`, `900`, or `-1` for Never.

A running turn, a pending permission, or an unseen answer always brings you back to the conversation. The menu bar icon shows a dot for a pending permission or unseen answer while the launcher is hidden. Once you've seen the answer, the next hide starts a fresh retention window. Press Escape to leave the conversation.

**Agent History** (`history`) keeps the last 100 runs for 30 days outside the working folder. To delete them, use **Clear History…** in Settings ▸ Agent and confirm. Reopening a run resumes its CLI session when available (or starts fresh with a notice); runs from the non-active agent resume read-only (Claude `plan`, Codex `read-only`) with that agent's default model. The wire log at `~/Library/Logs/Wicket/agent.log` can include prompts, replies, and tool traffic.

Customize standing instructions in `instructions.md` inside `~/.config/wicket/`. Pages follow Appearance, Transparency and Blur in Settings ▸ General, and the macOS accent colour.

## Extensions

An extension is a folder in `~/.config/wicket/extensions/` with `wicket.json` and an optional program (or static items only). Wicket discovers and enables it live with no restart or approval; enabled extensions run with your access. Toggle extensions in Settings ▸ Extensions. Manifest and item icons accept SF Symbol names and local PNG or SVG files. Extensions needing Accessibility or Calendar declare them in `permissions`, and Wicket gates access using its own macOS grant. See `extension-contract.md` in the working folder ([source](Sources/WicketApp/Resources/extension-contract.md)).

Settings ▸ Extensions shows each extension's description, settings, and hotkeys. Local extensions have **Show in Finder** and **Move to Trash**. Ask the agent to customize a built-in. Settings marks an active override and shows both versions when the copy is based on an older built-in. **Use Built-in** moves an active copy to the Trash. **Ask Agent to Merge** drafts a request to carry your changes onto the current built-in, including when the copy needs repair. Open a personal list and press Return on an entry to edit it. Use ⌘K on an entry to set its hotkey or delete it. Deleting asks for confirmation and removes its hotkey with the entry. Personal lists and settings live in `config.json`.

Optional examples (`agenda`, `canvas-controls`) live in `examples/`. Copy one into `extensions/` to enable. Older examples still work. Disable any overlapping entries in Settings ▸ Extensions.

Deep links open screens from other apps: `wicket://weather?input=berlin`, `wicket://settings`, `wicket://history`, `wicket://clipboard`.

Test extensions headlessly against a temporary config folder:

```sh
WICKET_CONFIG_DIR=/tmp/wicket-test /Applications/Wicket.app/Contents/MacOS/Wicket --extension units --input '10 km in mi'
WICKET_CONFIG_DIR=/tmp/wicket-test /Applications/Wicket.app/Contents/MacOS/Wicket --query '10 km in mi'
```

## Configuration

Press ⌘, while Wicket is open, choose **Settings…** from the Wicket menu bar icon, or type `settings` in launcher search. The shortcut and menu keep the current page when Settings is already open. Type on a Settings page to filter it, or type the full name of a common setting such as `blur` or `model` at the launcher root. Return opens the matching page with the setting selected. Esc restores the previous page and selection. On an extension, app, file, or Clipboard result, open ⌘K ▸ **Settings…** to jump to its settings. When a Settings row opens System Settings or Finder, reopen Wicket to return to the same page, selection, and scroll position.

Settings live in `~/.config/wicket/config.json` and reload live; invalid edits keep the last good config and show the error (if broken at startup, the default hotkey opens Wicket on the error and extensions/hotkeys stay off until fixed). Global shortcuts require ⌘, ⌃, or ⌥ (or an F-key); letters with ⌘ or ⌘⇧ alone also need ⌃ or ⌥. Launch at login is in Settings ▸ General.

New `config.json` files store overrides. Settings removes an override when you return that setting to its default and keeps unrelated keys during an edit. Run `Wicket --settings` to see effective values.

## Build from source

Requires Xcode 26 or later (Swift 6.2).

```sh
git clone https://github.com/pietz/wicket
cd wicket
Scripts/build-app.sh          # builds build/Wicket Dev.app
open "build/Wicket Dev.app"
```

Wicket Dev runs beside an installed Wicket using ⌃⌥Space, `~/.config/wicket-dev`, and no updater. Contributors: see [AGENTS.md](AGENTS.md) and [docs/release.md](docs/release.md).
