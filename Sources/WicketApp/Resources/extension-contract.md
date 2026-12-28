# Wicket extension contract 3

Put `wicket.json`, any program, and assets in `extensions/<folder>/`. Start with `wicket-js` for programs. The contract and examples use the [MIT License](LICENSE-MIT.txt).

## Manifest

```json
{"contract":3,"name":"Echo","keyword":"echo","icon":"waveform","color":"#2563EB","command":["wicket-js","main.js"],"fields":[{"name":"text","type":"text","label":"Text to echo"}]}
```

Require a nonempty `name` and a `command`, `items`, or list setting with an `item`. Folder names `agent`, `settings`, `clipboard`, `history`, and `onboarding` are reserved. Optional metadata is `description`, `keyword`, `icon`, `color`, and semantic `version`. Declare `features` if you depend on named additions to the contract. Wicket refuses unavailable features.

`command` is literal argv. Use `wicket-js`, an executable on Wicket's PATH, or an executable path (relative paths start in the extension folder). Script files executed directly need a shebang and execute permission.

- `mode:"live"` (default with a command) reruns on search-bar edits. `mode:"submit"` sends `submit` on Return in the search bar. Both use a declared text field. Without one, the bar drafts a question about the view.
- `mode:"items"` filters manifest items and indexed list entries locally. This is the only mode without a program. An empty list offers **Add {itemName}…** for each editable list that can be added to.
- Set `"recentItems":true` only for grids with stable, non-sensitive item IDs. On empty input Wicket moves up to one row of recently used items to a **Recent** section. Search keeps the order you return. Wicket uses its private usage history, stores no query for these picks and sends no history to the extension. Headless output stays in the original order.
- Declare up to three search-bar fields, all `text` or `number`. The first text field takes the main input and keyword argument. Tab reaches the other fields. Set `submitFields:true` to send `submit` when Return runs your root command with a filled field. Empty fields still open the command. Use this only for actions that need no review.
- A pattern-only command has no named command row. An exact keyword with an argument sends `submit` for programs with a text field. Indexed item keywords fill the first editable text field of the item's run.
- `match` is an ICU regex on raw root text and the only trigger that starts a process during root typing. Use anchored patterns. Limits are 512 UTF-8 bytes for the pattern, 4,096 for the text, and 5 ms at progress callbacks. New typing cancels the last run. Items appear directly. Return runs the visible row immediately unless a named run action comes from a previous input. In that case Return waits for that extension’s updated match and uses its fresh input and fields only if the same item ID still leads with the same action and destination. A hint without actions can declare that destination in `pendingRun` (e.g. `{"action":"go"}`) to handle Return immediately after typing. The hint itself never runs. Stale menu picks are ignored. A body shows one Show Details row that opens a view. A prominent pattern item can take the keyword row's place if both run the same action and fields.
- `fallback:true` offers a `submit` row for a nonempty root query with no strong or pending pattern match.
- Declare `permissions:["accessibility"]` or `["calendar"]` for grants Wicket holds. Wicket asks for these when you turn on or install the extension in the panel and checks again before a program runs. Missing grants skip root matches and leave indexed browsing available.

Top-level `color` sets the tile behind SF Symbols in root results. Use only a six-digit sRGB string such as `"#2563EB"` (case-insensitive). Omit it or use `null` for a stable color derived from the extension ID. Invalid values, including color names, produce a warning and use the same automatic color. Wicket chooses a light or dark symbol for contrast. File icons and PNG/SVG artwork keep their own colors.

Wicket discovers new folders and symlinks live. Replace manifests atomically. Icons are SF Symbols, a single emoji, or readable PNG/SVG files up to 256 KiB inside the extension or its data directory (use `data:` for the latter). Wicket resolves symlinks before checking boundaries.

## Requests

One process per request. Wicket writes one UTF-8 JSON line to stdin and closes it.

```json
{"contract":3,"event":"action","action":"submit","fields":{"text":"Hello"},"settings":{},"locale":{"decimal":".","grouping":",","groupingSize":"3","secondaryGroupingSize":"3"}}
```

| Event | When it arrives |
|---|---|
| `match` | Root typing matched the regex. `input` is the raw root text. |
| `view` | Opening from a command row, link, or command hotkey, live typing, manual or [automatic refresh](#automatic-refresh), control preview, or going back to a parent screen. |
| `action` | A named run, a form or named control commit, or the reserved `submit` from Return, a keyword argument or fallback. |

`input` also carries the text for commands without a text field. Otherwise the main text travels only in `fields`, a string map from the bar, page and action. `settings` contains declared scalars and lists. The locale grouping sizes are strings giving the rightmost and subsequent group lengths. An empty grouping mark means ungrouped.

Change something only when `event == "action"` and you recognize the action. Validate its values and answer unknown names with an error view or nonzero exit. Every program with a text field accepts `submit`, rendering a view if it has no effect to perform. Put effects that need review on labelled targets the user must choose. Bounded caches may update on a view or match.

Exit within 10 seconds. Wicket stops the process tree on completion, cancellation, timeout, or quit. Stdout is capped at 1 MiB and stderr at 256 KiB. Keep diagnostics free of secrets. Nonzero exit reports an error with the stderr tail.

## Responses

- **List:** `{"items":[{"id":"result","title":"42","actions":[{"type":"copy","text":"42"}]}]}`. An empty array is valid.
- **Collection:** `{"layout":"grid","items":[…]}` shows items as a [list or grid](#collections).
- **Page:** `body` gives Markdown and `fields` gives controls. Either is sufficient. Plain Markdown stdout is shorthand for `body`. Place JSON items and controls as described in the [page component reference](page-components.md).
- **Form:** `{"form":{"action":"save-chart","title":"Save","values":{"name":"Weekly"}},"fields":[{"name":"name","type":"text","label":"Name"}]}`. All controls are drafts. Return sends every value after host validation. Escape discards the drafts. Return a form to show a validation error in its body and keep the drafts. A different view closes the form and replaces its parent. A failed process leaves the form open.
- **Save:** `{"save":{"setting":"moves","values":{"title":"Left Half"}}}` answers an action and opens the native editor for review.
- **Home:** A successful foreground action can return `{"home":true,"items":[]}` to return to empty search. For a running activity, include one item with a stable ID and a named action. Declare an empty-input pattern such as `"match":"\\A\\z"` and return the same home response on `match` so Wicket can restore the activity. The first item is pinned above suggestions only on empty input. Return an empty list when finished. Errors and validation hints should use a normal view.
- **Done:** Empty stdout after a successful action closes the panel. View and match requests need something to show.

When a request fails but you can still show a useful view, include one optional top-level code, e.g. `{"items":[],"diagnostic":"timeout"}`. Report a failed attempt once, even if you show cached data. Omit it on cache hits, suppressed retries, invalid input, no matches and cancellation. Never include request data or error text. Wicket 0.14.2 recognizes `timeout`, `offline`, `connection`, `rateLimited`, `httpClient`, `httpServer`, `invalidResponse`, `storage`, `launch`, `systemAction`, `diskScan`, `eject` and `accessibility`. Unknown codes are ignored.

Views can set `title`, header `actions`, and arrival `focus`. Use `item:<id>` (`row:<id>` is an alias) or `field:<name>`. With no selection, a live page uses its first header action. Pending live results delay Return and drop it if the selected item or action changes. ⌘Return asks the agent.

### Collections

Set `layout` to `"list"` or `"grid"` to keep items a collection that can carry a filter. Selection, Return, ⌘K and the context menu work as in any list. Omit it for a plain list.

```json
{"layout":"grid","fields":[{"name":"group","type":"choice","options":["All","Animals"],"value":"All"}],"items":[{"id":"cat","icon":"🐱","title":"Cat","section":"Animals","actions":[{"type":"copy","text":"🐱"}]}]}
```

- `fields` can hold one `choice`, shown above the items. Changing it sends a request with its value and the typed text, or its named `action`. Return the current choice as `value`. ↑ from the first items and Tab reach it, and ←/→ change it. Without `layout`, fields make a page.
- `section` on an item starts a heading over it and the items after it, up to the next `section`. Send items already grouped. A view without `layout` ignores it.
- A grid shows only each item's `icon`. The title appears in the footer and tooltip and is read by VoiceOver, so keep it short and specific. Subtitles, values and `detail` are not shown.
- In a grid, arrow keys move between cells even with a query typed. ⌥ and ⌘ with ←/→ still edit the query. Declare a text field so that typing filters. The first match is selected in `live` mode.
- A grid and a list with sections keep your order. Other lists rank by match quality.
- `layout` needs `items` and cannot be combined with `body`, `form` or other fields. Wicket ignores an invalid `layout` with a warning. Root results ignore it too.

### Automatic refresh

A view can ask Wicket to read it once more, for example to follow CPU load or a running job.

```json
{"body":"<progress label=\"Download\" value=\"4 of 10 MB\" percent=\"40\"/>","refreshAfterMs":1000}
```

- Wicket waits that long after the response, then sends one `view` request with the current input and fields. Include `refreshAfterMs` in each response to continue and omit it to stop. Use a positive integer in milliseconds. Wicket clamps the delay to 100–86,400,000 ms (one tenth of a second to one day). Invalid values produce a warning and no refresh.
- The response to a named action can include it. The action itself never repeats, so start work only on the action and return its current snapshot on each `view`. Requests still end within 10 seconds. A longer job needs a detached worker that saves its progress to `WICKET_DATA_DIR`. Start it in its own session with stdin, stdout and stderr on `/dev/null`, or Wicket stops it with the request. The extension is responsible for ending it.
- Only the open view refreshes. Wicket waits while the action panel, a detail or a question covers it, or the user is editing. Leaving the view, an error or a missing permission stops it. Ordinary root matches, forms and headless commands never repeat a request.
- A home activity with `refreshAfterMs` repeats its empty `match` while home is visible, at most once per second. It stops on an empty response, failure, a new search or dismissal. Only an action may start or stop the underlying work.
- With `mode:"items"`, a refresh reaches the program that returned the view instead of the item list.
- Keep item IDs and field names stable to preserve the selection. If the selected item disappears or its action changes, Return waits for a new choice. This also applies to a changed header action.

Each refresh starts a process. Use the longest useful interval. See `examples/live-progress`.

### Items and actions

An item needs a stable unique `id` and a `title`. Optional keys are `subtitle`, `value`, `icon`, `section` (in a [collection](#collections)), `keywords`, `prominent`, `tone:"destructive"`, Markdown `detail`, and `actions`, which defaults to `[]`. In a command list with a detail preview, the subtitle appears below the title. Keep it short and use `value` for trailing text. Return on a page item with detail opens it first.

Set `prominent: true` for an inline answer. When it leads the results, Wicket gives its title more space. Keep the essential context in `subtitle`. Use optional `metrics` for extra facts that can disappear together when space is tight. For example, Weather adds `[{"label":"Wind","value":"6 km/h","icon":"wind"}]`. Wicket considers the first four entries. Each needs a single-line nonempty `label` and `value`, and can include an SF Symbol name in `icon`. Keep each string within 64 UTF-8 bytes. Older hosts still show the title and subtitle.

Every action has a `type` and can provide a display `title` and `tone:"destructive"`.

- `run` targets its own command or an `extension` folder. Omit `action` to open a view. Supply `input`, `fields`, or `focus` as needed. Fields merge in place (`""` clears). Cross-extension and pushed runs start with their supplied fields. `push:true` takes a new screen and Escape restores and refreshes the parent. With a named action, `background:true` hides the panel until there is something to show, and never pushes, not even to prompt. `require:["query"]` prompts in the panel for blank slots before executing. Headless `--action` runs without the prompt.
- `open` and `reveal` take a `url`. Use `file://` for local files in JSON. Reveal selects an existing file in Finder. See the [link rules](page-components.md) for what Wicket opens.
- `copy`, `paste`, and `ask` take `text`. Copy and paste accept `concealed:true` to keep text local and out of Clipboard. Paste sends ⌘V in the previous app and requires Accessibility. Trailing newlines can execute commands in a terminal. Ask drafts a question.
- `save` takes the name of a local list as `setting` and a string map as `values`. The user reviews the native entry form before it writes.

### Fields and settings

Use a unique `name`, a `type` (`text`, `number`, `bool`, or `choice`), and a display `label`. Optional `description` explains the field and `placeholder` hints at a value. Choice `options` are strings or objects with `value` and `label`. Numbers can use inclusive `min`/`max`, positive `step`, and `suggestions` in option syntax. Page and settings `value`/`default` accept strings or matching JSON bools and numbers. Requests use string values.

- **Page fields.** A named `action` fires on commit. A slider previews using `view`. Outside forms, all actionless edits send `view`. Text commits on Return or blur. Bounded numbers with up to 100 steps and no suggestions draw as sliders. Other numbers use text entry. Choices use segments or a pop-up. `optional:true` adds an Unset choice.
- **Scalar settings.** Declare them in the manifest. Wicket reads overrides from `config.json` under `extensions.<folder>`, otherwise uses defaults. A choice can use `requiresApp` (bundle ID) to appear only when installed. Saved values remain readable.
- **List settings.** Declare `type:"list"`, a slash-free `name`, `description`, and scalar `fields`. Reserve `id` for the entry's stable ID. A field can be `optional` or `hidden`. A text field can declare `validation:{pattern,message}`, matched against the entire value. Invalid entries stay in config for repair. `editable:false` hides Add. Programs read valid entries at `settings.<name>`. For local browsing and root indexing provide an `item` template. Wicket expands `{field}` in string values and fills the item ID. See `examples/saved-items`.
- **List icons.** `data:` filenames percent-encode template values. After a successful primary HTTP(S) open, `"icon":{"path":"data:bookmarks/{id}.png","refreshOnOpen":"refresh-icon"}` sends the named action in the background with `url`, `list`, and `id`.

## JavaScript and storage

```js
function main({ fields }) {
  const value = fields.text ?? "";
  return { items: value ? [{ id: "echo", title: value, actions: [{ type: "copy", text: value }] }] : [] };
}
```

`wicket-js` takes one relative script path. Define synchronous `main(request)` in JavaScriptCore and return JSON, Markdown, or `undefined` for silence. Console logs go to stderr. Node, browser, npm, and timer APIs are unavailable.

- `wicket.fetch(url[, {method, headers, body, timeoutMs}])` takes HTTP(S), string headers/body, and defaults to GET and 5,000 ms. Returns `{status, headers, body}` (lowercase headers, UTF-8 body, including HTTP errors). Throws on network failure, timeout, body >1 MiB, or >5 redirects.
- `wicket.run(argv[, {input, timeoutMs, maxBytes}])` uses literal argv. Returns `{status, signal, stdout, stderr}`, with either status or signal and the other null. Defaults are 2,000 ms and 256 KiB combined, capped at 5,000 ms and 1 MiB. Exceeding either kills the child and throws.

Both APIs throw on `match` and share the request deadline. `WICKET_DATA_DIR` is private writable storage scoped to folder and edition. JS `wicket.read(name)` returns UTF-8 text or null for a missing file. `wicket.write(name, text)` replaces atomically. Both take one filename, files ≤1 MiB, and no symlinks or special files. Keep settings in config and secrets in Keychain.

## Hotkeys

In `config.json`, `hotkey` opens Wicket and `hotkeys` binds addresses, for example `{"keys":"ctrl+option+e","address":"wicket://echo?input=hello"}`. Add `?item=<id>` for a manifest item's primary action or `?entry=<list>/<id>` for a saved entry's primary action. These selectors identify items in hotkeys and aliases. Opening a URL still only opens a view. A command hotkey and unnamed item run open a view. Preserve other bindings. Use `--diagnose hotkeys` for conflicts.

## Search aliases

In `config.json`, `aliases` maps single words to command or item addresses without preset input. For example, `{"aliases":{"cb":"wicket://clipboard","ag":"wicket://calendar","lh":"wicket://window?item=left","gh":"wicket://links-search?entry=searches/github"}}` uses an existing Quicklinks site search with ID `github`. Keep other bindings. Each address and each case-insensitive alias must be unique.

An exact alias outranks keywords, patterns and names. With a space and text, it applies only when the row can take a keyword argument. The original keywords and actions still work. Missing or switched-off targets stay in Settings › Aliases and do not match. Deleting a list entry in Settings removes its alias and hotkey. Check the first row with `--query "gh swift"`.

## Migration

Contract 1 programs and contract 2 manifests need updating before they can run. Items-only contract 1 manifests may omit the version. For an older program, start with typed fields and settings, then migrate to the current wire format.

- Set `"contract":3`. Use `mode:"submit"` or `mode:"items"` for former `submit` and `itemList` manifests, and move manifest hiding onto named run actions with `background:true`.
- Read `event` and `action`. Replace checks for `rootMatch` and `submitted`, and read the first text value from `fields`. Name runs that perform effects, including `submit` where appropriate. Replace action `hidden` with `background`, `promptIfEmpty` with `require`, and `agent` with `ask`.
- Declare forms explicitly. Replace `back` with a pushed run where the user needs a parent screen. Replace empty-view save actions with `save` responses, `action:true` with named actions, and `run=` tags with placed JSON items. Programs render their own list entries from settings.

Keep the folder, settings, choice values, and stable item IDs so existing addresses and config keep working. If source is available, ask the agent to migrate it. An official extension can be updated from the catalog. Keep a copy of local edits before restoring an official original.

## Testing and repair

Copy a bundled example from `examples/` into `extensions/` before editing. Set `WICKET_CONFIG_DIR` for scratch state. Test empty, valid and invalid input, using inert fixtures for effects.

- `Wicket --extension ID [--input TEXT] [--fields JSON_OBJECT] [--action NAME]` runs even if disabled and returns JSON for the view or save, `{}` for silent success, or `{"error":…}` with exit 1. `--action submit` sends the reserved action. The command prints authoring warnings on stderr.
- `Wicket --query TEXT` returns the root items and whether Ask Agent was offered. `--diagnose extensions` reports discovery and authoring problems.

To customize an official Swift extension, compile its installed sources with `swiftc -swift-version 6 -O *.swift -o main` and verify with `--extension`. Editing the extension marks it **Edited** and stops automatic updates. Finish with a row opening the extension, or a root query for a pattern-only extension.
