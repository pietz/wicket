# Known issues

Open problems only, with user impact and next step. Delete items once fixed (git keeps history). Planned work is in [ROADMAP.md](ROADMAP.md); manual checks are in [docs/manual-checks.md](docs/manual-checks.md).

## Product

- **First calculation after an update can lag.** macOS checks a new binary on first execution (40–700 ms measured for Calculator), exceeding the 30 ms root pattern hold, so the first `12*7` can briefly show a list before the result arrives (Ask agent and untouched Return wait for it). Accepted for now (once per binary per update). If it matters: a Gatekeeper assessment (`SecAssessmentCreate`) absorbs the cost without running the binary (160 → 42 ms measured); running extensions to warm them is unsafe, and treating the verdict as a health check gave false alarms.
- **Examples go stale.** `examples/` copies only when absent, so updated apps can leave older examples on disk. Next: move examples to the catalog (ROADMAP step 5).
- **Pattern runs are invisible.** Enabled `match` extensions run unsandboxed on matching keystrokes with no indicator, so an agent that writes to `extensions/` gains unsandboxed execution on a later keystroke regardless of its permission mode. This is the agreed trust model ([AGENTS.md](AGENTS.md)). Next: show one root notice for newly enabled extensions (ROADMAP step 5).
- **Root items per extension cap at 20 by fuzzy score alone**, before tier and usage, so a frequently used item in a large list can be excluded on short queries.
- **A prompted form loses edits to a second hotkey.** If `promptIfEmpty` opens a canvas form, editing it and pressing another item's hotkey for the same command drops those values without checking overrides (`Navigator.commandState`). No extension combines both today. Next: decouple canvas form state from `promptedRun` when one does.
- **Code examples in a row's detail can leak rows.** Two layouts the parser doesn't recognize as code: an indented code block whose first line is `</row>`, and a fenced block that opens right after a row tag inside a `>` quote. The first can expose a `<row>` from the example as a target; the second swallows the rest of the reply. Agents rarely write either, and a row the agent could write anyway gains nothing. Next: lay out a row's body for code detection with its indentation and quote prefix kept.
- **Extension Settings slow down with long lists.** Each saved entry costs about 0.3 ms to build (hotkey resolution and row grouping), so opening Quicklinks Settings takes about 55 ms with 200 bookmarks and 0.6 s with 2,000. Next, if someone has that many: resolve entry hotkeys from one lookup and build each card's rows in one pass.
- **Model picker offers only curated tiers**, so a newly advertised model outside them requires editing `config.json`.
- **Claude can deliver most of an answer in one burst after a tool call.** With Stream answers on, Wicket shows text as Claude Code emits it. Sonnet 5.5 can hold text upstream until most of the reply is ready. Track the [Claude Code report](https://github.com/anthropics/claude-code/issues/96439).
- **Homebrew cask `zap` misses current data:** `Casks/wicket.rb` trashes the 0.0.x `Application Support/Wicket` folder but not `Application Support/app.wicket.Wicket` (clipboard and agent history). Next: owner decides what uninstall should remove, then update at the next release.
- **Direct edits to `config.json` can race a Wicket save.** Wicket serializes its own writers and retries on change, but an external editor without the lock can still write between the last check and replacement.
- **A changed `config.json` symlink target needs a restart.** While a link dangles, Wicket keeps the launcher hotkey and disables extensions; when the target returns (e.g. a late-mounting volume) or the link is pointed at another file, nothing reloads, and `--diagnose` reports the reload as pending until restart. Next: watch the link's parent as well as the target and resubscribe when the link changes.
- **`--diagnose` reports hotkeys as registered while Set Hotkey… records**, since recording releases registrations without updating the runtime record. Next: record the pause and report `paused`.
- **Convert accepts ASCII digits only.** Non-ASCII digits (e.g. Arabic-Indic) yield no row. Next: normalize digits in Convert's parser and regex if requested.
- **Calculator input assumes groups of three digits.** It can reject lakh-grouped input such as `1,00,000 + 1`.
- **Page rows have no right-click menu or hotkey label,** although the contract promises right-click on items; list rows have both. Next: one row view for list and page rows (ROADMAP, To decide).
- **Dragging a slider in a live command starts and kills a process per tick** (e.g. the `canvas-controls` example): preview reruns cancel the one in flight. Next: keep only the latest pending change while a preview runs, as submissions already coalesce.
- **An extension row whose ID starts with `permission:`** is treated as Wicket's permission gate on a submit page and can take Return. Next: mark the gate in the command outcome (ROADMAP, To decide).
- **Headless refuses a static list that the panel shows** when the extension's program lacks a permission (`Headless` checks permissions before `staticView`). Next: one dispatch decision (ROADMAP, To decide).
- **A body-tag `run="action?…"` drops everything after an unescaped `#`** and accepts malformed queries instead of refusing them (`Page` action parsing).
- **`itemList.empty` rows skip ID validation**, and Calendar accepts event URLs only with a lowercase `https` scheme.
- **Convert's `match` admits trailing arithmetic it never answers** (`10 km + 5`), starting a process on such keystrokes.
- **Image icons written to an extension's data folder don't refresh while shown.** Only edits in the extension folder (and Quicklinks' own favicons) refresh visible rows; reopening picks the change up. Next: watch data-folder assets of visible rows if an extension needs it.

## Files

- **Spotlight caps each search group at 500 hits before Wicket filters or ranks them.** Personal locations have their own cap. Broad prefixes can still miss the best filename within either group.
- **Loose files directly in `~` are excluded**: Spotlight scopes must be folders.
- **Files on FAT/exFAT volumes** typically have the executable bit set, so Wicket only reveals them.

## Process I/O

- **No backpressure on slow consumers.** Pipe readers stop at their byte cap but yield into an unbounded `AsyncStream`, allowing fast writers under the cap to queue read-ahead.
- **Settings sign-in check is time-bounded (8 s), not byte-bounded:** `claude auth status` and `codex login status` stdout is read in full.
- **Cancelling an agent turn can end as a failure.** If the CLI closes its pipes on interrupt before a terminal event, the session reports a problem and marks the hidden result unseen. Next: cancellation wins over transport closure during the grace period (with ROADMAP step 9).
- **The agent wire log can outgrow its rotation size within one tool-heavy turn**: rotation runs only at the next question, and the per-line cap counts characters after measuring bytes. Next: a byte budget during writes (with ROADMAP step 9's off-by-default switch).
- **Agent stderr reads are uncapped.** Only the last 4 KiB is retained, but unread chunks can pile up if the consumer lags. Next: fold into transport cleanup (ROADMAP step 9).

## Code

- **A successful pattern drops text typed into a command's field** when its row is replaced. Next: preserve the selected command row and field values across ranking.
- **Some tests are timing-sensitive:** a voice timing test failed once in a full run and passed on rerun, and long `panelCapture` runs occasionally miss expected text in Vision OCR though the captures are correct. Next: name the voice test when it recurs; capture states in smaller batches.
