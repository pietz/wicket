# Roadmap

Agreed upcoming work in order; unresolved items sit under **To decide**. Open problems live in [ISSUES.md](ISSUES.md). Delete each step when it ships and update affected comments, README, contract, and agent instructions.

**Core model:** the building blocks and how to check new work against them live in [docs/design.md](docs/design.md). The **path** for installs and settings is the catalog service and single `config.json` writer, exposed through headless commands, Settings, and first-run setup.

## 1. Agent timing diagnostics

Record per question, without query text: CLI startup, time to first token, total time and turns, so slow answers can be traced to the CLI, the model or Wicket. Speed findings so far: Wicket adds nothing measurable; Opus adds about 1 s and the CLI's default effort about 0.6 s over Sonnet at low effort; Codex spends about 2 s warming up its session on every turn.

## 2. Convenience features

- **Pinning and app aliases.** Add Pin and Unpin to ⌘K for apps, commands and saved items. Show pins first only when search is empty. Extend Set Alias and Edit Alias to apps, keeping exact alias matching.
  - Share target identifiers between pins and aliases. Keep `wicket://` addresses for commands and saved items and use `app:<bundle-id>` for apps. Resolve app identifiers during the existing scan, with a consistent choice for duplicate installations. Keep missing targets saved but inactive until they return.
- **Snippets.** Optional extension for named multiline text. Reuse scoped and global search, copy, paste, aliases and hotkeys. Address multiline editing and accidental disclosure before shipping. Storage remains [undecided](#to-decide).
- Other ⌘K actions.

## 3. Extension catalog

Users choose which official extensions to install. The [release runbook](docs/release.md#publishing-extensions-without-an-app-release) covers publishing extension updates on their own. Next:

- `ListMigration` and `releasedCopies` run only during catalog adoption. Remove them in a later release once direct upgrades from the bundled releases no longer need support.
- Run each newly installed binary once, off the typing path, to absorb macOS's first-run check.
- Port the Agenda and Canvas Controls examples from Python to `wicket-js`.
- Any executable following the contract works; manifest `requires` (e.g. `python3`) names prerequisites. Official entries must run on a clean Mac without extra installs.
- Own and third-party extensions install from local folders (marked unreviewed; local folders left untouched). URL installs wait for a real need.
- Any newly enabled extension (via UI, agent, or file copy into `extensions/`) shows one notice at the root.

## 4. One navigation core

Before the next screen-shaped feature (Drafts, live results), in this order:
1. One stack of root, command visit, agent and detail entries replaces the fixed slots, `backSteps`, `AgentScreen.Back`, staged pushes and turn-matched details. Push appends, Escape pops, and the entry records why it was opened and whether the screen below refreshes; forms and filters are pushed visits of the same command.
2. Each command visit owns its running request and queue (named actions in order, reruns latest-wins). Leaving a visit finishes its committed text saves and cancels the rest. Background runs share the foreground execution path and differ only in delivery.
3. One origin value made at the entry point (typed, link, activation, hotkey, back, data changed, permission granted) replaces the request booleans derived at call sites.

The navigation tests pin today's behavior and must keep passing.

## 5. Settings through one path

- The agent changes settings through the same headless writer as the panel, not by editing `config.json` itself.

## 6. Drafts

One-off extensions written for an answer live in `drafts/<runID>/<name>/` and open via `wicket://draft/<name>`. They follow their Agent History run's lifecycle (delete, clear, expiry; orphans swept at launch) and get no hotkeys or ⌘K entry. Asking the agent to keep one moves it into `extensions/`.

## 7. Live extension results inside agent answers

Let the agent invoke enabled extensions as tools during a turn and embed their live results in the answer (following the clean-room MCP tool bridge design; replaces the earlier decision against MCP Apps and a tool flag). Answer streaming stays as shipped.

## 8. Diagnostics cuts

In order:
1. Give agent transport one close path with a bounded final drain and one missing-outcome diagnostic.
2. Remove redundant checks within uninterrupted actor turns; simplify failed session resume; simplify final process escalation while keeping process regression checks.

## 9. Agent Client Protocol as the only agent connection

Wicket connects ACP v1 agents (Antigravity, OpenCode, Pi) through its built-in Swift ACP translator (reusing `JSONLines`; no Node, no new dependency). Claude and Codex keep their direct translators until each CLI speaks ACP natively with no extra adapter and no slower turns; once a CLI does, its direct translator can be deleted and its descriptor switched to `.acp`. Optional custom ACP commands can follow on top of the open `AgentID` design when needed.

## Also agreed

Unordered; scheduled after the steps above:

- Add a **Run agent** entry in ⌘K, available even with no selection.
- Share an extension as a link (a folder or gist) and install from one; the agent reads the code before it is enabled.
- Add **Allow for this conversation** as a third agent permission option alongside Allow once and Don't allow.
- Build a reusable verification harness for an unlocked Mac: launch Wicket Dev with a scratch config, open panel, drive keys, capture screenshots over light/dark/busy backgrounds, and quit cleanly.
- Add a theme option to join the search pill and card into one glass shape; separate stays default.
- Add a Weather **Source** setting (Open-Meteo by default; MET Norway as the first alternative) so users can switch forecast providers.
- Add **Current location** to Weather: Wicket holds the macOS location permission (asked once when the user picks it) and passes a city-level location with Weather requests; the default city stays as the fallback. Generalize Calendar's ask-in-place permission flow in `Navigator` for it instead of adding a second copy.
- Localize Wicket beyond English: the app, Settings, first-run setup and official extensions in the system language, using String Catalogs. Voice input already follows the system languages.
- Use the inline metrics supported by Weather and Convert for Time Zones and System Monitor when those extensions are added.

## Throughout

Optimize only what users feel or see; re-run the speed check against the ~270 ms cold-launch and ~50 ms show/hide baselines and hold or beat them.

UI cleanup leftovers, done only when a change already touches that code and only if they leave it smaller (the reviewed cleanup stopped once steps no longer shrank the code; Wicket's own action kinds stay typed, since string-named runs made the code bigger):

- One row view for list and page rows (see the page-row entry in ISSUES.md).
- Delete the unused `window` `capture` action.
- Parse Settings sections once into an enum, and derive root Settings search from the built pages instead of the hand-kept table.
- Give the Foundation-linking official extensions one shared, symlinked set of Codable wire types; `JSON.swift` stays for Calculator and Shell.

## To decide

- **Snippet storage.** Compare a separate list in the existing extension data directory with a list in `config.json`. Keep bodies out of routine settings output, search results and automatic agent context in either design. Decide before shipping user data.

- **Timers.** Revisit once background activities have a home. A timer extension could handle a spoken request such as “set a timer for two minutes” through the agent and show the remaining time alongside other activities.
- **Agent-generated workflows.** Revisit after trying real requests as ordinary extensions. For example, the agent could build a command to preview and rename downloaded invoices. If running it by hand proves limiting, explore a schedule or folder trigger with explicit opt-in. Defer a separate workflow editor.
- **macOS 26:** whether to support macOS 26 as well as 27, and what that costs in older APIs.
- **Detailed permission prompts:** show what an agent's request will do (the command, file or change) before Allow.
- **File ranking.** Should learned usage apply before file search trims to eight results, so an often-opened file can still rank when eight newer files share its name?
