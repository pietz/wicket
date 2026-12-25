## Components

**Items** (`row`, `tile`) show only their attributes in five optional slots: `label` (small grey, first), `icon` (SF Symbol), `title` (primary), `subtitle` (grey), `value` (short trailing figure). Put labels and figures in slots, never sentences (`subtitle="Zoom · 15 min"`, joined by ` · `). Fill the same slots across siblings so they align.

An inline item takes at most one action (run on Return, labelled by `action`):

- `open` accepts `http`, `https`, `mailto`, `wicket://`, `x-apple.systempreferences:`, and absolute or `~` paths for apps, folders, and nonexecutable documents. Wicket refuses executables, scripts, workflows, and installers, including symlink targets.
  - Use `wicket://<folder>` for a command, `wicket://?input=…` for the root, or the `agent`, `settings`, `onboarding` (Setup), `clipboard`, or `history` host. A Wicket link opens with a view request with optional `input` and `focus`. It cannot pass `fields` or `action`. Percent-encode query values. Agent links draft the input and open Settings › Agent when the CLI is unavailable or signed out.
  - `focus=field:<name>`, or `item:<id>` (`row:<id>` is an alias) selects and reveals a control, JSON item, or body row/tile. If absent or missing, the view uses its usual selection.
  - Settings accepts `input=general`, `appearance`, `voice`, `agent`, `extensions`, `extension-catalog`, `extension-catalog/<id>`, `extensions/<folder>`, or `<folder>/<list>`. For example, `wicket://settings?input=appearance&focus=field:opacity` selects Opacity.
- `copy`: text to copy.
- `copy-body="true"` copies the nonempty detail’s trimmed Markdown source on Return. Show details stays in ⌘K. Close the tag to enable the action after streaming.
- `ask`: draft text placed in the follow-up field without sending. Each run of line breaks becomes one space in the draft. Name the row for the exact action (`Create event`, never `Yes`) and act only once sent.

Content between opening and closing tags becomes the item's detail screen using the same Markdown and tags. Return opens it with any action at the end. Use `action-first="true"` to run a detail item's action on Return while keeping Show details in ⌘K. Items with an action or detail require a title. Two actions or a refused link drops the item. A titled row or tile with `id` is selectable and can be focused by address. IDs are unique per page, 1–64 ASCII letters, digits, periods, underscores, or hyphens.

Extension pages can place declared JSON items with `<row item="standup"/>`, `<tile item="weather"/>`, or `<span item="meeting" lane="Mon" from="09:00" to="09:30"/>`. A placement uses the item's slots, detail and actions. Other tag attributes are ignored. IDs are shared with inline items and each declared item can be placed once. Missing or repeated references are dropped. Unplaced items follow the body. Place a declared control with `<field name="view"/>`. To put a view switch beside the page title, use `<field name="view" placement="header"/>` at the top level. Only one choice control can go there. Its label stays accessible and appears beside the switch if it differs from the field name ignoring case. Unplaced controls follow the body before unplaced items. For a filter over a plain list or a grid of items, use a [collection](extension-contract.md#collections) instead of a page.

- **`row`** groups with adjacent rows. With only `label` and `value`, it displays a wrapping, selectable property. A titled row supports a leading dot via `color="#6476D9"` and can use `highlighted="true"` for a decorative selection background.
  `<row label="09:30" title="Standup" subtitle="Zoom" value="15 min" open="https://zoom.us/j/123" action="Join in Zoom"/>`
- **Featured row** puts a short link action on the row and shows its `value` as a badge. Use once at the top level, with `open` as the first action and a short action name (up to 24 UTF-8 bytes). In an extension the row can also carry the page’s single matching Open shortcut.
  `<row layout="featured" label="09:30" title="Standup" value="Now" open="https://zoom.us/j/123" action="Join Zoom"/>`
- **Summary tile** gives one short value the most space, with the title and supporting text beside it. Use a standalone summary above a breakdown. It stays separate from adjacent tiles in an agent answer.
  `<tile layout="summary" value="3°" title="Overcast" subtitle="Berlin · Feels like -1° · Wind 6 km/h"/>`
- **`tile`**: box. 1–3 across: label, large title, subtitle, corner icon (options, prices, figures). 4–7 across: centered label, icon, title (forecasts, series). Tiles use native multicolor rendering for SF Symbols. Choose the exact symbol name, such as `cloud.sun.fill` for a filled icon.
  `<tile label="Yearly" icon="calendar" title="€240" subtitle="€20 a month"/>`
- **`progress`**: thin bar (`label`, `value`, `percent` 0–100) for capacity, shares, and progress. Consecutive bars share a line. Self-closing, no detail.
  `<progress label="Disk" value="420 of 600 GB" percent="70"/>`
- Give a row `tone="destructive"` when it leads to a destructive action, such as deleting saved data. It draws in system red.
- **`badge`**: inline capsule (`label`, `tone`), for a state that is good or bad for the user: `positive` a success, `negative` a failure, `warning` a risk they must act on. Self-closing, no detail.
  `<badge label="Overdue" tone="negative"/>`
- **`chart`** is a noninteractive plot. Optional `title`, `unit`, and `highlight="max"` or `"min"` (first extreme bar or column in a single series). Choose one shape:
  - Series use `labels` on the chart and self-closing `line`, `area`, or `column` with comma-separated `values`. Empty or missing positions are gaps. Extra values are dropped. Two or more named series (`name`) get a legend. Columns sharing `stack` stack. Lines support `style="dashed"`. A `rule` marks a threshold by `value` or a category by `at`, with optional `label` and badge `tone`.
  - For horizontal bars or shares, omit `labels` and use only `<bar label="…" value="…"/>` or only `<share label="…" value="…"/>`. A share with `rest="true"` appears last in grey. Shares need a positive total. Shares and stacked values are nonnegative.
  - Limits are eight series, 200 labels or values per series, and 24 bars, shares, or rules. Invalid charts show a table of readable data.

  ```
  <chart title="API latency" unit="ms" labels="13:00,14:00,15:00">
  <area values="135,238,162"/>
  <rule value="200" label="SLA" tone="warning"/>
  </chart>
  ```
- **`timeline`** takes one to seven unique comma-separated `lanes` and up to 100 direct `span` children. A span names its `lane` exactly and takes item slots, actions, detail, and a six-digit sRGB `color`. Overlaps in a lane sit side by side. Use numbers or clock values (`HH:MM` up to `48:00`) throughout. Timed spans need `to > from` and must intersect the axis. Omit both times on a span to put it above the axis. Timeline bounds `from` and `to` default to the timed span range (clock bounds round to hours and try to show at least four), or must be supplied if there are no timed spans. `now` marks the current point and `now-lane` confines the line and highlights the lane. Invalid timelines fall back to rows with actions and details.
  ```
  <timeline lanes="Mon,Tue" from="08:00" to="18:00" now="09:15" now-lane="Mon">
  <span lane="Tue" title="Offsite" label="All day"/>
  <span lane="Mon" from="09:00" to="09:30" title="Standup"/>
  </timeline>
  ```
- **`columns`**: equal-width cells for tiles, cards, or charts. Cells sit side by side and wrap when space runs out. Wrap a comparison in `<columns>` and put each tile on its own line. Adjacent regular top-level tiles in an agent reply also form columns automatically. Prose and other blocks separate tile groups. A lone tile fills its block. Extension pages use `<columns>` for side-by-side tiles.

  ```
  <columns>
  <tile label="Monthly" icon="calendar" title="€25" subtitle="Billed monthly"/>
  <tile label="Yearly" icon="calendar" title="€240" subtitle="€20 a month"/>
  </columns>
  ```
- **`card`**: inset box for one object (record, status, confirmation draft, changed setting). Use a heading when it needs one. Consecutive rows share a platter with separators and subtitles beneath their titles. Rows that open a detail or command have a disclosure chevron. A card can have a corner `icon`. Keep long lists as rows and avoid nesting boxes. Soft breaks in cards and columns become hard breaks.

```
<card icon="calendar.badge.plus">
## Lunch with Ada
<row label="When" value="Thu 19 Nov, 12:30"/>
</card>
<row icon="checkmark" title="Create event" ask="Create this event"/>
```

**Markdown** supports headings, tables (`---:` right-aligns numbers), lists, links, and fenced code blocks. Closed code blocks get a copy button.

**Parser rules:**
- Every tag except `badge` starts its own line. Use double quotes for attributes (`“”` inside).
- Keep each tag including attributes within 4,096 UTF-8 bytes, except chart openings can carry longer category lists. Put longer text in Markdown or detail.
- Use real SF Symbol names (`cloud.rain`, `doc.text`, `airplane`).
- Unsupported tags show literally. Escape `<` in external text as `&lt;` or place that text in code. Skip images and keep the reply outside a code fence.
