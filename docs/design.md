# Design map

Wicket is built from a few building blocks. Every feature should be one of them, or a combination; a feature that needs a new block argues for it openly. Each block names what it is and why it exists. Details stay with their owners ([extension contract](../Sources/WicketApp/Resources/extension-contract.md), [agent instructions](../Sources/WicketApp/Resources/agent-instructions.md), [AGENTS.md](../AGENTS.md)); this page only links.

## Building blocks

1. **Input.** One search field, typed or spoken. An exact user alias puts its existing command or item first, using the same address as a hotkey and the same argument handling as a keyword. Typing never waits on a process or a model, results rank by match quality, and learned usage only breaks ties. Wicket keeps keyed hashes of name picks in its private folder, skips pattern results, and learns only the keyword when it takes an argument. *Why:* a launcher is judged by its first 100 ms.
2. **Extension.** A folder with `wicket.json` and, optionally, a program that answers one request per process. Reached by name, keyword, a `match` pattern, or as a fallback. *Why:* anything that turns input into a screen lives outside the core, in any language, written by the agent.
3. **Field.** A typed, named value (`text`, `number`, `bool`, `choice`) that travels as a string, asked for in the search bar, on a page, or in Settings. *Why:* one way to ask for a value everywhere.
4. **Item.** A row with an id, a title, and actions, from core sources (apps, files, clipboard), a manifest, a list, or a program's view. *Why:* stable ids make rows bindable to hotkeys, selectable across updates, and learnable by usage.
5. **Action.** What an item does: `open`, `reveal`, `copy`, `paste`, `run`, `ask`, `save`. `run` sends a request to an extension. *Why:* effects happen only on a named action request. Effects worth reviewing need an explicit choice. ⌘K shows the source icon and title in the search strip with a Back button. The selected action carries the Return hint. The card keeps a footer only for status, errors or controls. Escape restores the underlying selection and input. Typing starts a fresh edit.
6. **Address.** A `wicket://` link to the root, an extension, an item, the agent, or Settings; it opens a view and never acts. *Why:* hotkeys, links, and the agent's follow-up rows all point at places the same way.
7. **View.** A program returns `items` for the list, `body` for a page, and/or `fields` for interactive page controls. Agent answers use the same page language. Wicket parses Markdown and page tags into native components and selectable prose. Setup shares the shortcut, appearance and agent controls with Settings and offers an extension checklist. Settings › Extensions manages installed sources. Get Extensions lists the official catalog and offers installation on each extension’s detail page. The panel measures the page at its actual width and commits the content and frame together.

Root results reserve a 26-point icon column. Extension symbols use the manifest color or a stable palette choice based on the extension ID. Native file icons and extension artwork appear as supplied.

The app checks the signed official extension index in the background on launch and when the panel opens, at most once an hour. It verifies the signature with the Sparkle public key and uses the highest valid serial from the site, the working folder cache, or the app bundle. Get Extensions, Settings, first-run setup and headless catalog commands share the compatible entries from that index. The index pins each zip by SHA-256. Automatic updates apply only to unchanged installs recorded in `extensions-lock.json`.
8. **Setting.** A persisted value an extension declares: a field or a list of entries. Wicket draws it in Settings, stores it in `config.json`, and sends it with every request. *Why:* the extension declares, Wicket draws and saves.
9. **Hotkey.** Keys bound to an openable command or an item with a distinct action. *Why:* the action is one keystroke away without a running process.
10. **Permission.** Declared by an extension, held by Wicket. *Why:* macOS grants to the app, so only Wicket can hold one; declaring lets it check before launch.
11. **Agent turn.** One run of the user's `claude`, `codex`, or ACP agent (`agy`, `opencode`, `pi-acp`) per question, resuming the session, with Wicket's instructions. Nothing runs between questions. Escape from a working turn puts its question first in empty search. The compact launcher shows just that row. Typing hides it, and status changes never take over the selection or the input. Resume, Review and Read return to the same conversation and draft. A permission still needs a decision. A new question can replace a completed answer in search and starts a fresh session. Agent History keeps the earlier answer. Running turns, failures and unsent drafts stay protected. When the agent becomes available, search ranks its existing matches again without restarting extensions. Cancel or ⌘. stops it in the conversation, and ⌘K on the row asks before cancelling. If resuming fails, the follow-up stays a draft. Return retries the same session unless the agent has lost it or cannot resume it, in which case Wicket warns that Return starts a new session without earlier context. A pulsing orb and elapsed time sit below the question, then move together to the footer as the answer streams. Reduce Motion keeps the orb still. VoiceOver can read the agent's current status. *Why:* the user's own agent, no custom model loop.

## Boundaries

- **Core ↔ extensions:** core owns what must stay alive between keystrokes, hold a macOS permission, or be the frame (panel, input, voice, Settings, agent harness, extension host, and the apps, files, and clipboard sources). Everything that turns input into a screen is an extension.
- **Wicket ↔ extension:** manifest, request, view, actions, a private data folder; enabled means trusted. Details: [extension contract](../Sources/WicketApp/Resources/extension-contract.md).
- **Wicket ↔ agent:** the agent works only through plain files in the working folder and headless commands; it answers in the page language. Details: [agent instructions](../Sources/WicketApp/Resources/agent-instructions.md).
- **Wicket ↔ the user's files:** `config.json` is the only settings store, with one writer that keeps unknown keys; `instructions.md` holds the user's standing instructions; histories and runtime records stay private outside the working folder.

## Checking a new feature

1. Which blocks does it use, and does it need a new one?
2. What does typing wait on? (The answer must be nothing.)
3. Can the agent do it through files or headless commands?
4. What does it delete?
5. What does a command page or keyword add to the inline answer?
