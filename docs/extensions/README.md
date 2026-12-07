# Official extensions

The individual docs describe each official extension and ship in its catalog zip as `README.md`. They include headless usage. See the [extension contract](../../Sources/WicketApp/Resources/extension-contract.md) for authoring and the [roadmap](../../ROADMAP.md) for Wicket-wide plans.

## In the catalog

The Featured Extensions section in Setup offers the catalog with each extension off until installed. Every folder with a `wicket.json` under [Sources/Extensions](../../Sources/Extensions) ships in the catalog and has a matching SwiftPM executable target. Its manifest supplies the display name and one-line description. Its doc here carries the folder’s name and ships in the zip as `README.md`. See [Convert](units.md), [Quicklinks](links-search.md), [System](system.md), and [Windows](window.md) for examples.

**Tier 2 (not yet specified):** Snippets, Capture, Processes & Ports, Monitor. Clipboard stays in core because it polls the pasteboard continuously.

## Decisions every spec follows

- **Versions.** Bump `version` in `wicket.json` for changes to shipped content, including the README and any shared sources. The catalog build checks changes against the shipped asset’s tag. A newer version triggers catalog updates. A breaking contract change replaces the program runtime and ships with a migration checklist. [Release runbook](../release.md#what-a-build-contains)
- **Builds.** Calculator and Shell avoid Foundation. Quicklinks and Windows use AppKit. Calendar uses EventKit.
- **Existing mechanisms first:** Prefer static items, a named `run` (with `background:true` where the effect is the feedback), fields, and pages. Add a core mechanism only when two real users need it.
- **Inline answers and hotkeys.** Give an extension a keyword and command page when the page adds to the inline answer. Offer hotkeys for openable commands and items with a distinct action.
- Follow the contract’s rules for evolving saved settings, lists, and state. [Compatibility](../../Sources/WicketApp/Resources/extension-contract.md#compatibility)
- **Native pages and trusted extensions:** Follow [AGENTS.md](../../AGENTS.md). A confirmation step for new extensions was considered and left out; it stays an option if real use shows a need.
- **Permissions:**
  - Extensions declare `permissions` and never prompt themselves or build helper apps.
  - Child processes inherit Wicket's Developer ID–signed grant, so updates never re-prompt (unlike ad-hoc helper apps whose cdhash changes on rebuild).
  - Wicket asks for declared grants when you turn on or install an extension in the panel. If a grant is still missing when a command needs it, Wicket shows its permission gate and asks for Calendar access if macOS can still prompt. When Calendar permission resolves, Wicket retries the original request if its visit is still open. Another visible visit waiting on a newly granted Calendar permission refreshes as a view.
  - Three real-Mac checks remain for Calendar: (1) Developer ID update across two releases, (2) agent-written working-folder extension, (3) headless read from inside the agent's sandbox.
- **JavaScript by default for user extensions:** Wicket bundles [`wicket-js`](../wicket-js.md) so the agent can write extensions without Apple developer tools. Official extensions needing macOS APIs stay compiled Swift.

## Shared work

Fixed numbers referenced by the individual specs:

1. **Private data folder per extension:** Shipped (`WICKET_DATA_DIR`).
2. **Tab into an item's fields:** Shipped.
3. **Untrusted text stays inert:** Shipped (unknown tags render literally; `<context>` marked as data).
4. **Patterns compile once:** Shipped.
5. **List settings:** Extensions declare personal lists, Wicket edits them in native Settings, and indexed entries use `?entry=<list>/<id>` hotkeys. Wicket migrates legacy personal items from discovered extensions. Compatible Quicklinks go into their lists, and other items go to My Items. Bindings follow their items and the original files stay on disk. A failed migration can retry when its files change.
7. **`wicket-js`:** Shipped ([docs/wicket-js.md](../wicket-js.md)).
8. **Meeting links:** Accept conferencing URL schemes (`zoommtg:`, `msteams:`) in `open` behind an explicit action.
9. **Saving a page's choices to `config.json`:** Use the shared configuration writer.
10. **Extension catalog:** Shipped.
11. **Keyword, space, text:** Shipped. The root keyword and argument fill the first editable text field and rank first while keeping Ask agent when connected. A lone editable text field uses the main bar. Multiple editable fields or an editable number use slots.
