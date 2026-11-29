# Roadmap

Agreed upcoming work in order; unresolved items sit under **To decide**. Open problems live in [ISSUES.md](ISSUES.md). Delete each step when it ships and update affected comments, README, contract, and agent instructions.

**Core model:** the building blocks and how to check new work against them live in [docs/design.md](docs/design.md). The **path** for installs and settings is the catalog service and single `config.json` writer, exposed through headless commands and the Settings pages in the panel. Onboarding walks through some of those pages.

## 1. Agent timing diagnostics

Record per question, without query text: CLI startup, time to first token, total time and turns, so slow answers can be traced to the CLI, the model or Wicket. Speed findings so far: Wicket adds nothing measurable; Opus adds about 1 s and the CLI's default effort about 0.6 s over Sonnet at low effort; Codex spends about 2 s warming up its session on every turn.

## 2. Convenience features

Clipboard on by default, Emoji, ⌘K actions, System commands, Snippets, and Processes & Ports.

## 3. Extension catalog

Users install only the extensions they choose. The headless catalog exists (`Catalog`): each release build ships the index `extensions.json` inside the signed, notarized app, which is what makes it trustworthy, and the extension zips it pins by SHA-256 are assets of the app's GitHub release. On launch an unchanged install is replaced when the index has a newer manifest `version`. `Wicket --catalog`, `--install` and `--remove` use the one service that onboarding and Settings will use. Next:

- **Unbundle.** Bundled extensions become catalog-only entries (still Swift). The release copies existing users' bundled extensions into their working folder as catalog installs first (verified on a real 0.4.0 folder), uses `releasedCopies` to recognize retired copies during that migration and then retires it, and runs each newly installed binary once to absorb macOS's first-run check. `examples/` move to catalog entries. In that release, remove the one-time list migration (`ListMigration.swift` and its hooks), the legacy `user-item` hotkey spelling, and the config readers for `compactOnOpen` and old transparency values.
- Any executable following the contract works; manifest `requires` (e.g. `python3`) names prerequisites. Official entries must run on a clean Mac without extra installs.
- Own and third-party extensions install from local folders (marked unreviewed; local folders left untouched). URL installs wait for a real need.
- Any newly enabled extension (via UI, agent, or file copy into `extensions/`) shows one notice at the root.
- One catalog screen: a canvas grid using canvas fields whose switches install/enable/disable (off keeps files; removal is a named action). It shows a changed install as "Based on 1.4 · Changed". Settings ▸ Extensions links to it rather than adding a second UI.

## 4. Onboarding

A thin guided walk over the Settings pages, run on first launch: catalog grid, agent and model picker, permissions declared by chosen extensions (especially Accessibility, which cannot prompt inline—each with a System Settings button and live granted check), and appearance sliders that preview live and save on release. When offline or the catalog is unreachable, skip the grid cleanly and offer it later.

Give onboarding a calm frame with a title, page and Continue button (the minimal frame forms already use), and verify focus over real glass on screen.

## 5. Drafts

One-off extensions written for an answer live in `drafts/<runID>/<name>/` and open via `wicket://draft/<name>`. They follow their Agent History run's lifecycle (delete, clear, expiry; orphans swept at launch) and get no hotkeys or ⌘K entry. Asking the agent to keep one moves it into `extensions/`.

## 6. Live extension results inside agent answers

Let the agent invoke enabled extensions as tools during a turn and embed their live results in the answer (following the clean-room MCP tool bridge design; replaces the earlier decision against MCP Apps and a tool flag). Answer streaming stays as shipped.

## 7. Diagnostics cuts

In order:
1. Put the bounded private agent wire log behind an off-by-default switch.
2. Give agent transport one close path with a bounded final drain and one missing-outcome diagnostic.
3. Remove redundant checks within uninterrupted actor turns; simplify failed session resume; simplify final process escalation while keeping process regression checks.

## 8. Agent Client Protocol as the only agent connection

Wicket implements an ACP v1 client in Swift (reusing `JSONLines`; no Node, no new dependency) and connects every harness through it, Claude and Codex included, chosen from one dropdown in Settings. A harness that needs a connector shows a one-line `brew` or `npm` command to copy; Wicket then verifies it works (initialize and a test session) before enabling it. Wicket ships and downloads no connectors. Claude moves first via `claude-agent-acp`; Codex via `codex-acp` on the user's own Node. Each keeps its direct integration until its connector passes agent instructions, resume after the process exits, and approvals, then that integration is deleted. Estimate: about the same code size as today (installer excluded), with fewer tests.

## Also agreed

Unordered; scheduled after the steps above:

- Add a **Run agent** entry in ⌘K, available even with no selection.
- Share an extension as a link (a folder or gist) and install from one; the agent reads the code before it is enabled.
- Add **Allow for this conversation** as a third agent permission option alongside Allow once and Don't allow.
- Build a reusable verification harness for an unlocked Mac: launch Wicket Dev with a scratch config, open panel, drive keys, capture screenshots over light/dark/busy backgrounds, and quit cleanly.
- Add a theme option to join the search pill and card into one glass shape (`tools/glass-lab`, ⌘J); separate stays default.
- Add a Weather **Source** setting (Open-Meteo by default; MET Norway as the first alternative) so users can switch forecast providers.
- Add **Current location** to Weather: Wicket holds the macOS location permission (asked once when the user picks it) and passes a city-level location with Weather requests; the default city stays as the fallback.
- Add an inline rich root-row primitive (a bounded native strip of labeled values + SF Symbols inside a `prominent: true` root item, inspired by Raycast macOS v2.12's inline Weather card) to unlock glanceable inline Weather, Time Zones, and System Monitor results in the root list.

## Throughout

Optimize only what users feel or see; re-run the speed check against the ~270 ms cold-launch and ~50 ms show/hide baselines and hold or beat them.

UI cleanup leftovers, done only when a change already touches that code and only if they leave it smaller (the reviewed cleanup stopped once steps no longer shrank the code; Wicket's own action kinds stay typed, since string-named runs made the code bigger):

- Quicklinks special cases move into the extension; settle then whether `itemList` and `promptIfEmpty` go or Windows moves onto `itemList`.
- One row view for list and page rows (see the page-row entry in ISSUES.md).
- Visits become one stack where Escape always pops, if onboarding would otherwise need another host-only navigation flag.
- Delete the unused `window` `capture` action.

## To decide

- **macOS 26:** whether to support macOS 26 as well as 27, and what that costs in older APIs.
- **Detailed permission prompts:** show what an agent's request will do (the command, file or change) before Allow.
