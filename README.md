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

- **Your own agent, built in.** Wicket runs the `claude` or `codex` CLI already on your Mac, with its existing sign-in, settings, and MCP servers. No new account, no keys stored in Wicket, and no model runs until you ask.
- **Answers in UI, not text.** Replies arrive as native pages: figures, charts, and rows you can act on with the keyboard.
- **Ask for it, it's done.** Settings, hotkeys, and extensions are plain files, so the agent can change any of them. An extension it writes answers on its own afterwards, without the model.
- **A full launcher on day one.** Apps, Files, Calculator, Convert, Weather, Calendar, Windows, Quicklinks, Shell, Caffeinate, and an opt-in Clipboard history.
- **Or just say it.** Voice input is transcribed on your Mac; no audio is saved.
- **Small and native.** A 5 MB download in Swift and AppKit with the system's own Liquid Glass, as clear or as frosted as you like.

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

An extension is a folder in `~/.config/wicket/extensions/` with a `wicket.json` manifest and an optional program, by default JavaScript run by the bundled `wicket-js`. Wicket picks up new folders live, with no build, restart, or approval step. Usually you just ask the agent ("Make an extension for my open pull requests"); to write one yourself, see the [extension contract](Sources/WicketApp/Resources/extension-contract.md).

## Build from source

Requires Xcode with Swift 6.4 and the macOS 27 SDK.

```sh
git clone https://github.com/pietz/wicket
cd wicket
Scripts/build-app.sh          # builds build/Wicket Dev.app
open "build/Wicket Dev.app"
```

Wicket Dev runs beside an installed Wicket using ⌃⌥Space, `~/.config/wicket-dev`, and no updater. Contributors: see [AGENTS.md](AGENTS.md) and [docs/release.md](docs/release.md).
