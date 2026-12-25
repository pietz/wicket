<p align="center">
  <img src="site/assets/icon.webp" width="128" height="128" alt="Wicket icon: a small open door with blue light behind it">
</p>

<h1 align="center">Wicket</h1>

<p align="center">
  <strong>Small launcher. Wide open.</strong><br>
  A native macOS launcher with your own AI agent built in.<br>
  It answers in native UI instead of text, and writes new extensions when you ask for them.
</p>

<p align="center">
  <a href="https://github.com/pietz/wicket/releases"><img src="https://img.shields.io/github/v/release/pietz/wicket?include_prereleases&label=release&color=2f6fed" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-27-1f2a44" alt="macOS 27">
  <img src="https://img.shields.io/badge/Apple%20silicon-native-1f2a44" alt="Apple silicon">
</p>

<p align="center">
  <a href="https://pietz.github.io/wicket/">Website</a> ·
  <a href="https://github.com/pietz/wicket/releases">Download</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="site/assets/readme-dark.gif">
    <img src="site/assets/readme-light.gif" width="960" alt="Wicket converts minutes to hours, charts disk usage and opens the Berlin forecast. The agent builds a Stocks extension, which Wicket opens to chart AAPL and NVDA. The demo then shows Calendar’s agenda and week views and adjusts panel opacity to 40% and then 60%.">
  </picture>
</p>

> [!NOTE]
> **Beta.** Wicket is at 0.x: expect rough edges and settings that change between versions. [Ask a question, suggest an idea, or report a bug](https://github.com/pietz/wicket/issues).

## Install

```sh
brew install --cask pietz/wicket/wicket
```

Or download the DMG from the [releases page](https://github.com/pietz/wicket/releases) and drag Wicket to Applications. It updates itself through Sparkle.

You need an Apple silicon Mac with macOS 27. For the agent, install and sign in to [Claude Code](https://claude.com/claude-code), [Codex](https://github.com/openai/codex), or an [ACP](https://agentclientprotocol.com) agent (Antigravity, OpenCode, or Pi via `pi-acp`).

## Why Wicket

### Hackable to the core

Almost everything in Wicket is an extension, the official ones included: a plain folder you can add, write, or change. Your launcher becomes exactly what you make it.

### Your agent at the center

Bring your own agent (BYOA): Wicket runs the Claude Code, Codex, or ACP agent (Antigravity, OpenCode, Pi) you already use and lets it work on Wicket itself, finding out what's wrong, writing and fixing extensions, changing settings and hotkeys. Its answers arrive as native pages, not chat bubbles.

### Small, fast, native

About 3 MB of native Swift, no Electron, light on memory. Typing never starts a model, so search keeps up with you.

Apps and Files work out of the box, Clipboard history is opt-in, and Setup offers the [official extension catalog](docs/extensions/README.md#in-the-catalog). You can reopen Setup from Settings › Setup.

## Keys

In search, click the action beside the selected result or press Return. Longer action names appear in the footer. Press ⌘K for other actions.

| Key | Does |
| --- | --- |
| ⌥Space | Open or close Wicket |
| Return | Run the selected result |
| ⌘Return | Ask the agent what you typed or about what is on screen. Opens Settings › Agent if the CLI for that question is missing or known to be signed out. |
| ⌘, | Open Settings in the launcher |
| ⌘K | All actions on the selected row |
| Tab | Move into a command's fields |
| Escape | Go back one step. While the agent works, return to search and leave it running. On a permission prompt, decline the request. |
| ⌘. | Cancel the turn in the open conversation |

Clear search to see the current question first. Return resumes the same turn, opens a permission request for review, or reads the answer. Review never grants permission by itself. Typing or dictating a search gives Return to the search results. Use ⌘K on the question to cancel with confirmation or dismiss a finished answer. You can start a new question as soon as the answer is ready. The earlier answer stays in Agent History. If the turn failed or has an unsent follow-up, open or dismiss it first.

Type a keyword and its text in one go, as in `weather Berlin`, `100 usd to eur`, or `> git status`. Not sure how something works? Press ⌘Return and ask: the agent knows Wicket's settings, extensions, and diagnosis.

Give a command or saved item a shortcut in search with **⌘K › Set Alias…**. Try `cb` for Clipboard, `ag` for Calendar, or `gh` for a GitHub site search. Type `gh swift` to put that search first with “swift” filled in. Return runs the usual action. In **Settings › Aliases**, select an alias to edit it or clear the field and save to remove it.

## Extensions

Install official extensions from **Settings › Extensions › Get Extensions…**, including Calculator, Convert, Weather, Calendar, Windows, Quicklinks, [Emoji](docs/extensions/emoji.md), Shell, Caffeinate, and [System](docs/extensions/system.md), which adds searchable actions like Mute Audio and Eject Disks.

Your extensions live in `~/.config/wicket/extensions/`, one folder each. Usually you just ask the agent to write one; to write it yourself, see the [extension contract](Sources/WicketApp/Resources/extension-contract.md), which covers manifests, pages, actions, the bundled `wicket-js` runner, and headless testing.

An enabled extension runs with your access, with no sandbox and no approval step, like any script you run yourself. Official extensions come from a signed catalog. A folder placed in `~/.config/wicket/extensions/` is enabled at once, so read anything else before you put it there. [SECURITY.md](SECURITY.md) has the full trust model and how to report a vulnerability.

## Build from source

Requires Xcode with Swift 6.4 and the macOS 27 SDK.

```sh
git clone https://github.com/pietz/wicket
cd wicket
Scripts/build-app.sh          # builds build/Wicket Dev.app
open "build/Wicket Dev.app"
```

Wicket Dev runs beside an installed Wicket using ⌃⌥Space, `~/.config/wicket-dev`, and no updater. To contribute, see [CONTRIBUTING.md](CONTRIBUTING.md).

## License

Copyright © 2026 Paul-Louis Pröve. Wicket and its official extensions are licensed under [GPL-3.0-only](LICENSE). The extension contract and examples use the [MIT License](Sources/WicketApp/Resources/LICENSE-MIT.txt), so you can choose the license for extensions you or your agent write. The Wicket name and icon are excluded from these licenses, so forks should use their own.
