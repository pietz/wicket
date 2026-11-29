<p align="center">
  <img src="site/assets/icon.webp" width="128" height="128" alt="Wicket icon: a small open door with blue light behind it">
</p>

<h1 align="center">Wicket</h1>

<p align="center">
  <strong>Small launcher. Wide open.</strong><br>
  A native macOS launcher with your own coding agent built in.<br>
  It answers in native UI instead of text, and writes new extensions when you ask for them.
</p>

<p align="center">
  <a href="https://github.com/pietz/wicket/releases/latest"><img src="https://img.shields.io/github/v/release/pietz/wicket?include_prereleases&label=release&color=2f6fed" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-27-1f2a44" alt="macOS 27">
  <img src="https://img.shields.io/badge/Apple%20silicon-native-1f2a44" alt="Apple silicon">
</p>

<p align="center">
  <a href="https://pietz.github.io/wicket/">Website</a> ·
  <a href="https://github.com/pietz/wicket/releases/latest">Download</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="site/assets/readme-dark.gif">
    <img src="site/assets/readme-light.gif" width="960" alt="Wicket converting 100 USD to EUR, answering what takes up space on the Mac with a disk chart, showing the Berlin forecast, and writing a Stocks extension that then shows AAPL with a monthly chart">
  </picture>
</p>

> [!NOTE]
> **Alpha.** Wicket is at 0.x: expect rough edges and settings that change between versions. Bug reports are welcome as [issues](https://github.com/pietz/wicket/issues).

## Install

```sh
brew install --cask pietz/wicket/wicket
```

Or download the DMG from the [latest release](https://github.com/pietz/wicket/releases/latest) and drag Wicket to Applications. It updates itself through Sparkle.

You need an Apple silicon Mac with macOS 27. For the agent, install and sign in to [Claude Code](https://claude.com/claude-code) or [Codex](https://github.com/openai/codex).

## Why Wicket

A few principles shape every part of Wicket:

- **Your agent, not another subscription.** Wicket runs the `claude` or `codex` CLI already on your Mac, with its sign-in, settings, MCP servers, and permission modes. No new account, no keys stored in Wicket, and nothing runs between questions.
- **Typing never waits for a model.** No model runs while you type; the agent starts only when you ask. Results rank by how well they match, and what you picked often and recently breaks ties, so the top row stays predictable.
- **Answers you can act on.** Replies arrive as native pages with figures, charts, and rows you run from the keyboard, not a wall of text. Ask from inside a command and the agent can see what is on screen.
- **Ask once, keep it.** Ask for something you check often, like your open pull requests, and the agent writes an extension for it. From then on it answers on its own, without the model.
- **Everything is a plain file.** Settings, hotkeys, and your own extensions live in one folder you can read, edit, and version. The agent changes them on the same path as Settings, so "put Left Half on ⌃⌥←" just works.
- **Extensions without a store.** An extension is a folder with a `wicket.json` and, when it needs one, a program: JavaScript by default or any executable. Wicket loads it live with no build, restart, or approval step; enabled extensions run with your access.
- **One meaning per key.** Return runs, ⌘Return asks, Tab moves into fields, and Escape steps back, everywhere.
- **Small and native.** About 5 MB of Swift and AppKit with the system's own Liquid Glass. Voice is transcribed on your Mac, and no audio is saved.

Built in from day one: Apps, Files, Calculator, Convert, Weather, Calendar, Windows, Quicklinks, Shell, Caffeinate, and an opt-in Clipboard history.

## Keys

| Key | Does |
| --- | --- |
| ⌥Space | Open or close Wicket |
| Return | Run the selected result |
| ⌘Return | Ask the agent what you typed, or about what is on screen |
| ⌘, | Open Settings in the launcher |
| ⌘K | All actions on the selected row |
| Tab | Move into a command's fields |
| Escape | Go back one step |

Type a keyword and its text in one go, as in `weather Berlin`, `100 usd to eur`, or `> git status`. Not sure how something works? Press ⌘Return and ask: the agent knows Wicket's settings, extensions, and diagnosis.

## Extensions

Your extensions live in `~/.config/wicket/extensions/`, one folder each. Usually you just ask the agent to write one; to write it yourself, see the [extension contract](Sources/WicketApp/Resources/extension-contract.md), which covers manifests, pages, actions, the bundled `wicket-js` runner, and headless testing.

## Build from source

Requires Xcode with Swift 6.4 and the macOS 27 SDK.

```sh
git clone https://github.com/pietz/wicket
cd wicket
Scripts/build-app.sh          # builds build/Wicket Dev.app
open "build/Wicket Dev.app"
```

Wicket Dev runs beside an installed Wicket using ⌃⌥Space, `~/.config/wicket-dev`, and no updater. Contributors: see [AGENTS.md](AGENTS.md) and [docs/release.md](docs/release.md).
