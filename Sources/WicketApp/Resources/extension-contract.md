# Wicket extension contract

Put `wicket.json`, any program, and assets under `extensions/<folder>/`. Start with `wicket-js` for programs. The contract and examples use the [MIT License](LICENSE-MIT.txt).

[Manifest and triggers](#manifest) · [Request and process](#request-and-process) · [Views and actions](#views-and-actions) · [Fields, settings, and forms](#fields-and-settings) · [JavaScript and storage](#javascript-and-storage) · [Hotkeys](#hotkeys) · [Compatibility](#compatibility) · [Testing](#testing-and-repair)

## Manifest

```json
{"contract":2,"name":"Echo","keyword":"echo","command":["wicket-js","main.js"],"fields":[{"name":"text","type":"text","description":"Text to echo"}]}
```

Require nonempty `name` and at least one of `command`, `items`, or a list setting with an `item`. Reserve `agent`, `settings`, `clipboard`, `history`, and `onboarding` as folder names.

`command` is nonempty literal argv. Use `wicket-js`, a bare executable on Wicket's PATH (including Homebrew and local bin), a relative executable in the extension folder (executable bit and script shebang), or an absolute executable such as `["/usr/bin/python3","main.py"]`.

Programs require `"contract":2`. Items-only manifests may omit it (default 1). Optional keys are `description`, `keyword`, `icon`, `fields`, `itemList`, `settings`, and semantic `version` (optional for local extensions). `match`, `fallback`, `submit`, `hidden`, and `permissions` require a command. The booleans default to false. `hidden:true` requires `submit:true`. Unknown top-level keys produce a repair row.

Wicket discovers and enables new extensions live, including symlinks. Programs run with the owner's access. Replace manifests atomically. Manifest, indexed item, and repair state changes refresh the affected command.

### Root search and static items

- **Name and keyword.** A pattern command without a keyword has no named command row. Without a pattern, the name can open it. An exact keyword plus a space fills the first editable text field, including for indexed items whose primary action runs an enabled command. Return submits.
- **`match`.** ICU regex on raw root text, before selection. Use anchored patterns. Limits are 512 UTF-8 bytes for the pattern, 4,096 for the input, and a 5 ms deadline at progress callbacks. New typing cancels the last run. A nonempty result is a strong match. A body yields one Show Details row even with items. Choosing it or a pattern error reruns unsubmitted. Match empty input to supply initial results. A prominent pattern item can take its command's keyword row if both submit the same request.
- **`fallback:true`.** With a nonempty query and no strong or pending pattern match, shows after Ask Agent if present. Choosing it submits the root query.
- **`items`.** Static items use the response item schema. Up to 20 fuzzy matches per extension are indexed by title and keywords, plus exact keyword matches with arguments. Root subtitles default to the extension name. Without a program, the command lists the items, filterable with a text field. With a program, set `"itemList":{}` to open on indexed items and `itemList.empty` for an empty-state row. Pattern runs, named actions, and extra fields still reach the program. A program's browse list includes indexed list entries.

Only `match` starts a process during root typing. Root order is exact keywords with arguments (longest keyword first), nonempty pattern groups (by extension name), then regular name matches. Pattern rows sort by match tier, usage, then returned order. Command lists sort by tier and returned order.

### Icons

Manifest and JSON item icons take SF Symbols or local `.png`/`.svg` paths (case-insensitive, readable, correct image type, ≤256 KiB). Paths resolve inside the extension, or inside `WICKET_DATA_DIR` if absolute or prefixed with `data:`. Boundaries apply after resolving symlinks. Fallback is the manifest icon, then `app`. Local files get native icons unless the item supplies an image path. Panel submissions refresh visible icon files.

### Permissions

Supported grants are Accessibility and full EventKit access. Declare `permissions:["accessibility"]` or `["calendar"]`. Wicket holds these grants for extensions and agent subprocesses. Let Wicket handle prompts. An explicit open or submission requests undecided Calendar access once per visit. Denied Calendar or missing Accessibility links to System Settings. Missing grants skip program matches and return a headless error. Static views still work.

## Request and process

Wicket runs one process in the extension folder per request and sends one UTF-8 JSON line to stdin, then closes it.

- `input` and the first declared text field carry the main text. `fields` is a string map from search-bar fields, canvas fields, and actions. `settings` contains declared scalars and lists.
- `rootMatch:true` marks a root pattern run (otherwise omitted). `locale` contains strings: `decimal`, `grouping` (empty if ungrouped), `groupingSize` (rightmost whole-number group), and `secondaryGroupingSize` (groups to its left, e.g. 3 and 2 for `1,00,000`; assume 3 if omitted).
- `submitted:true` comes from command or fallback activation, a run action, Return in a submit command, a named canvas commit, or headless `--submitted`. Typing, refreshes, pattern runs, and links are unsubmitted. Live commands rerun on edits. Return waits for a pending rerun and is dropped if it fails or the item disappears. With `submit:true`, edits wait for Return or an action. Return with no selection submits current values, silently if `hidden:true` and there is nothing to show.
- `action` is the optional one-shot name from a run, canvas commit, or headless `--action`. Command activation and plain search-bar submission omit it.

Gate user-visible effects on `submitted:true`. Bounded local caches can update on any request. Show proposed effects that need review (delete, deploy, send) on entry. Put each effect on a labelled target the user must explicitly choose. Keep these effects out of the page's default Return action. Require submission and the exact action name, and validate the values used, including headless and action-supplied values.

Exit 0 within 10 seconds. Wicket stops the process tree on completion, cancellation, timeout, or quit. Stdout limit is 1 MiB. Stderr limit is 256 KiB (last 4 KiB can appear on error). Send diagnostics to stderr without secrets or user input. Stdout starting with `{` after whitespace must be a JSON view. Other nonempty output is a Markdown body. In the panel, only hidden runs may succeed silently.

## Views and actions

A JSON view needs `items` (may be empty), `body`, or a nonempty `fields` array. Optional `title` appears in the page header or list footer.

```json
{"items":[{"id":"result","title":"42","actions":[{"type":"copy","text":"42"}]}]}
```

- **List.** Items alone give a native list and can produce individual root rows on `match`. `detail` previews in command lists and is ignored at the root. List-level actions are used for submitted `save` responses.
- **Page.** `body` or canvas fields open a page, with any JSON items after the body and controls. A header shows one action button or an Actions menu for several. Focus starts at the address target if supplied. Without selection, Return asks the agent if input is unclaimed, otherwise submits (`submit:true`) or uses the first view action (live command). Optional `back` overrides fields for an unsubmitted rerun on Escape (omitted keys stay, `""` clears).
- **Item.** Require a nonempty unique stable `id`, a `title`, and `actions` (may be empty). Optional `subtitle`, `icon`, `keywords`, `prominent:true` (calculator-sized first row), `tone:"destructive"`, and Markdown `detail`. Return normally runs the first action or opens page item detail. ⌘K and right-click show actions. Unknown action types, wrong types, missing required data, and duplicate IDs fail decoding. Extra keys are ignored.

### JSON actions

Each action has a `type`, optional display `title` (defaults to the kind), and optional `tone:"destructive"`. The default run title is Run for self and Open for another extension.

- **`run`** submits to self or `extension` (folder name), with optional `action`, `input`, and `fields`. Fields merge within the current command (omitted keys stay, `""` clears) and start empty elsewhere. The main text field wins over `input`. Visible runs accept address `focus`.
  - `hidden:true` closes the panel and keeps focus in the previous app. A failure or a view with content is shown. Return no view for silent success.
  - `promptIfEmpty:true` opens a prompt for a hidden run if its first text field is blank after supplied fields and any item draft. Return in the prompt submits that hidden run.
- **`save`** takes `setting` (a list in this extension) and `values` (string map). Attach it to a row or use a submitted response such as `{"items":[],"actions":[{"type":"save","setting":"links","values":{"title":"Example","url":"https://example.com"}}]}`. The user reviews the prefilled form before writing to config.
- **`open`** takes `url` under the link rules in the [page component reference](page-components.md). JSON uses existing `file://` URLs for local targets. Opening an app closes Wicket. **`reveal`** takes a local `url`, selects it in Finder, and closes Wicket. Both validate at activation. Headless JSON represents navigation as `open`.
- **`copy`** and **`paste`** take verbatim `text`. Copy closes the panel. Paste restores the previous app and sends ⌘V with Accessibility access. Trailing newlines can execute commands when pasted into a terminal. `concealed:true` keeps text on this Mac and out of Clipboard.
- **`agent`** takes `text` and opens a draft like `wicket://agent`.

### Extension body tags

Use the [page component reference](page-components.md) for Markdown and tags in `body` and `detail`. Pages fetch no remote resources. Extension-specific additions:

- `run="action-name?k=v"` supplies a same-extension action and string fields. Percent-encode names and values. The same one-action limit applies. Use `disclosure="true"` for a named run that opens a subview.
- `<field name="…"/>` places a [canvas field](#canvas-fields) declared in the view JSON.

## Fields and settings

Each array needs unique `name`s and a `type` per field. Manifest fields require `description`. The scalar types are `text`, `number`, `bool`, and `choice`.

- Choice `options` are distinct nonempty strings or `{"value":"metric","label":"Metric units"}` objects. A string is both value and label.
- Numbers must be finite. Optional `min`/`max` are inclusive (`min < max`). Positive `step` starts at `min` or zero. `suggestions` uses choice option syntax with distinct valid numbers. Users can select one or type a value.
- Where allowed, `default` and `value` take strings or matching JSON bools and numbers. Requests use strings, with `"true"`/`"false"` and decimal-point numbers. Text entry is single-line. Search fields replace runs of line breaks with spaces.

### Search-bar fields

Manifest `fields` can expose up to three `text`/`number` inputs. Use `placeholder` for a short label. `bool` and `choice` accept action or headless values. Search fields have no `default`, `optional`, or `hidden`. Empty fields are omitted.

The first text field takes the main command input. Tab reaches other slots. At the root, fields fixed by an item's primary run are skipped. A lone editable text field takes the keyword argument. Tab opens the command focused on it. With a number or multiple editable fields, slots appear for fields the keyword left empty. Return carries fixed and edited values and keeps the original item action.

### Scalar settings

Manifest `settings` can declare scalars for a command. Overrides live in `config.json` under `extensions.<folder>`. Requests receive valid overrides or manifest defaults. Resetting removes the override. JSON numbers are read as decimal text for number or choice fields (the text must match a choice option).

Choice options can declare `requiresApp` (bundle ID) to appear only when installed. Provide an unconditional default. Programs can still receive a saved option for a missing app.

### List settings

Declare `type:"list"`, a slash-free `name`, a section `description`, and a nonempty `fields` array of scalar types. Reserve `id`. Fields can set `optional:true`, `default`, or `hidden:true` (still validated). `save` values override defaults. `itemName` supplies the singular form title. Form labels use `label`, `placeholder`, `description`, or name. `editable:false` hides Add while allowing `save` actions and edits or deletion of existing entries.

Config holds string maps in an array at `extensions.<folder>.<name>`. Each map needs a stable unique nonempty `id` and required fields. Requests receive valid entries (or `[]`) under `settings.<name>`. Invalid entries remain for repair. Preserve other entries and settings. The forms save changes only, preserve concurrent edits to untouched fields, and save on Return. Escape discards the draft, and hiding the launcher keeps it for when it reopens. Deletion also removes the entry's hotkey.

A text field can declare `"validation":{"pattern":"[A-Z]{2}-[0-9]{4}","message":"Use an order code like AB-1234."}`. The entire value must match under the root regex limits. Blank optional fields pass. Invalid entries cannot be saved, indexed, or sent in requests.

An optional `item` template uses the item schema with the entry ID filled in. Wicket substitutes `{field}` in string values once after parsing, with empty text for absent declared fields. Empty keywords disappear. Expanded `open` URLs must be absolute and HTTP(S) needs a host. See `examples/saved-items/wicket.json`.

`data:` icon paths percent-encode substituted values (except ASCII letters, digits, `-`, `.`, `_`, `~`). Write that literal filename. With `"icon":{"path":"data:bookmarks/{id}.png","refreshOnOpen":"refresh-icon"}` and a successful primary HTTP(S) open, Wicket submits a hidden run with the specified action name and the `url`, `list`, and `id` fields to the enabled program.

### Canvas fields

Declare controls in the view's JSON `fields`. Unplaced controls follow the body in declaration order. Use a card to group controls with rows.

```json
{"body":"<field name=\"opacity\"/>","fields":[{"name":"opacity","type":"number","min":0,"max":100,"step":5,"value":75,"action":"set-opacity"}]}
```

Names match `[A-Za-z][A-Za-z0-9_.-]{0,63}`. Wicket drops invalid, duplicate, hidden, and search-field-colliding declarations. A marker places its field once. Controls appear only on command pages.

- `bool` is a switch. A bounded `number` with ≤100 steps and no suggestions is a slider (implicit step 1 with fractional starting values allowed). Other numbers use text entry.
- `choice` shows segments if up to four labels fit, otherwise a pop-up. `optional:true` adds Unset (`""`).
- `text` and numeric text entry take `label`, `placeholder` for the hint, and `description` for help. The description or name can label them. Other controls use label, placeholder, description, or name in order.

Return current `value` with each view. Fallback order is `default`, then blank for text entry, false for a switch, minimum for a slider, or first choice (Unset if optional).

Set `action:true` to submit `set-<name>` on commit, or supply an action name. The new value arrives in `fields[name]`. Live slider drags preview unsubmitted and submit on release. Text with an action commits on Return or blur. Clearing sends its default or `""`. Invalid numbers are unsent. Submitted changes run in order, coalesce queued updates to the same field, and preserve local edits and scroll.

Actionless text entry makes a form, hides the search bar, and focuses the first draft. Values from actionless controls stay local until submission. Give Return a default with a view run action. Invalid numeric drafts block submissions carrying them. Outside a form, actionless edits rerun live commands unsubmitted and stay local for submit commands. Invalid run overrides are rejected. Retries keep the last values and valid explicit overrides win.

## JavaScript and storage

```js
function main({ input }) {
  return { body: input ? `You typed: ${input.replaceAll("<", "&lt;")}` : "Type something." };
}
```

Pass `wicket-js` one relative script path within the extension. Define synchronous `main(request)` in JavaScriptCore. Return a view, Markdown, or `undefined` for silence. Console logs go to stderr. Node, browser, npm, and timer APIs are unavailable.

- `wicket.fetch(url[, {method, headers, body, timeoutMs}])` takes HTTP(S), string headers/body, and defaults to GET and 5,000 ms. Returns `{status, headers, body}` (lowercase headers, UTF-8 body, including HTTP errors). Throws on network failure, timeout, body >1 MiB, or >5 redirects.
- `wicket.run(argv[, {input, timeoutMs, maxBytes}])` uses literal argv and optional stdin text. Returns `{status, signal, stdout, stderr}`, with either status or signal and the other null. Nonzero status is a result. Defaults are 2,000 ms and 256 KiB combined output, capped at 5,000 ms and 1 MiB. Exceeding either kills the child and throws.

Both APIs throw on root pattern runs and share the request deadline. Put slow work behind submission. Encode URL query values and validate user-editable URL templates and their parsed destinations.

`WICKET_DATA_DIR` is private writable storage scoped to folder and edition, including isolated scratch runs. Use it for caches or versioned state and handle missing, unreadable, or newer-format files. Keep user-entered settings and lists in config. JS `wicket.read(name)` returns UTF-8 text or null for a missing file. `wicket.write(name, text)` replaces atomically. Both take one filename, files ≤1 MiB, and no symlinks or non-regular files.

Keep API keys in Keychain under a service such as `wicket.<id>`. Have the user add the key and grant access from their terminal. After submission, use `wicket.run(["/usr/bin/security","find-generic-password","-s","wicket.<id>","-w"])` and use trimmed stdout on status 0.

## Hotkeys

In `config.json`, `hotkey` opens the launcher and `hotkeys` binds addresses. Use the same key syntax for both. To change an address's shortcut, update its existing entry. Duplicate addresses make configuration decoding fail. Preserve other bindings.

```json
{"hotkeys":[{"keys":"ctrl+option+e","address":"wicket://echo?input=hello"}]}
```

Bind a directly openable command to open it unsubmitted. Pattern-only commands have no command hotkey. Append `?item=<id>` for a manifest item's primary action or `?entry=<list>/<id>` for a saved entry's primary action. Those selectors resolve only in hotkeys. Item runs submit the action's fields and any item draft, or retain an open form's values with overrides validated. Hidden run, copy, paste, open, and reveal execute without showing the panel. Save opens the prefilled form. Item hotkeys do not record usage. When bindings share a shortcut, the first wins. Use `--diagnose hotkeys` for conflicts and unavailable targets.

## Compatibility

Contract changes are additive within a version. Older hosts reject new top-level keys and may ignore newer list or icon features. Breaking changes require a new contract version. To migrate contract 1, use typed fields and settings, read `request.fields` and `request.action`, and emit `items` or `body`. Set `"contract":2` and test headlessly. Unsupported contracts produce a repair row.

Keep folder names, keywords and command addresses, setting names, choice values, accepted ranges, list and field names, and item and entry IDs compatible with existing config and links. Add names or widen ranges. Retire a name by omitting it and reserve it for its original meaning. New list fields must let existing entries remain valid. Wicket preserves saved values for undeclared settings.

## Testing and repair

See `examples/agenda` for details and `examples/canvas-controls` for forms. Copy examples into `extensions/` with `LICENSE-MIT.txt` before editing. Wicket refreshes the contract and examples on launch. Fix failures using the repair message and stderr tail.

To repair or customize an installed official Swift extension, read its installed sources, make the change, then run `swiftc -swift-version 6 -O *.swift -o main` in its folder and verify with `--extension`. Editing the extension marks it **Edited** and stops automatic updates.

Use the executable path from your instructions. Set `WICKET_CONFIG_DIR` for scratch state. Test empty, valid, and invalid input, and use inert fixtures for effects.

- `Wicket --extension <folder|extension:name> [--input TEXT] [--fields JSON_OBJECT] [--submitted] [--action NAME]` runs even if disabled. Fields are a string map. Named actions require submission. Returns view JSON without executing its actions, `{}` for silent output, or `{"error":…}` with exit 1. Missing grants include a `permissions` array. Verify that a visible command returns a view.
- `Wicket --query TEXT` returns root `items` (`{provider,row}`) and `askAgent:{shown,reason}`. Failed patterns appear as error rows.

Finish with a row opening `wicket://<folder>?input=…`, or `wicket://?input=…` for a pattern-only extension.
