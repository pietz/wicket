# Calendar

## 1. Summary

Calendar is an official read-only EventKit extension for accounts already configured on the Mac. It shows a seven-day agenda with **Join** for the next meeting, the current week, and a headless agenda read for the agent. Calendar follows the [shared permission model](README.md#decisions-every-spec-follows).

## 2. User experience

- Open **Calendar** by name or hotkey. Agenda groups the next seven local days under Today, Tomorrow, and date headings. Rows show the calendar’s color, the time range for same-day events, title, and physical location. All-day events say All day. An event that began on an earlier day shows Until and its end time or date. The trailing value shows the call service and marks running events with Now. Today stays listed with “Nothing else today” once its events are over. Search filters title, location, and calendar in the selected view.
- On first open, macOS asks for Calendar access as the panel shows **Waiting for Calendar Access**. Allow loads the agenda if that visit is still open. If access is denied, **Allow Calendar for Wicket** opens Calendar privacy settings.
- Switch between **Agenda** and **Week** on the page. Calendar remembers the last choice and starts in Agenda on first use. Escape from a remembered Week leaves Calendar. After switching from Agenda to Week, Escape returns to Agenda for the current visit.
- **Week** starts on the locale’s first weekday. Each day shows its all-day events above the time grid. Blocks use their calendar’s color. Overlapping timed events sit side by side, with a line marking the current time in today’s lane. On clock-change days the axis uses elapsed time from the day’s start.
- In unfiltered Agenda, a live call or one starting within ten minutes makes **Join** the default Return action when no row is selected. Return or click on a joinable Agenda row opens its first meeting link, and ⌘K offers **Show details**. Other rows open details on Return. Long meeting links are available in the event’s details.
- Details show the local interval, calendar, location, and invitation notes as plain text (inert under shared work 3), plus Join (or destination hosts for other links). Agenda ranges, event details, and the headless read include both UTC offsets when those offsets differ.
- Agent questions (“What calls do I have tomorrow?”) use the headless read; ⌘Return inside Calendar sends the last view shown as `<context>`, which after typing a search may still be the unfiltered agenda.

References: [Raycast Calendar](https://manual.raycast.com/calendar) · [Fantastical conference calls](https://flexibits.com/fantastical/help/conference-call-support).

## 3. Design

### Agenda and settings

- Contract 2 manifest: ID/keyword `calendar`, name **Calendar**, icon `calendar`, command `["./main"]`, `"permissions":["calendar"]`, one text field `query`. Reads only on open, search edits, and refresh—never on root typing or idle.
- Swift 6 with EventKit and Foundation ([`Sources/Extensions/calendar`](../../Sources/Extensions/calendar)), installed from the catalog. One `EKEventStore` per run behind a fixture-testable boundary. Uses local calendar boundaries. The agenda reads seven days from today and includes in-progress timed events. Week includes elapsed timed events in the displayed period and shows each all-day event on the days it covers. Both views exclude cancellations and user-declined occurrences, use EventKit recurrence expansion, keep IDs stable across reads (a one-off event's identifier; a repeat adds its original occurrence: the instant for fixed-time events, the local date or date and time for all-day and floating ones), and sort deterministically. Agenda lists up to 100 events and Week shows up to 100 entries. Distinguishes no calendars, all calendars hidden, no events, no search matches, and denied access, each as one row whose action is the fix. Logs counts and timings only.
- Settings in `config.json`: `hiddenCalendars` (comma-separated EventKit IDs; empty shows all so new calendars appear automatically) and `showAllDay` (bool, default true). An in-page calendar chooser waits on shared work 9 ([saving a page's choices](README.md#shared-work)).
- The view picker saves its choice to a versioned `view.json` in `WICKET_DATA_DIR` on a submitted `set-view` action. A valid `view` field takes precedence for that request. The headless `read-agenda` action always reads Agenda.

### Join and headless reads

- Render agenda as canvas rows with details from one snapshot. Make Join the view’s first action for live or imminent Agenda calls.
- Scan event URL, location, and notes (in order) for validated HTTPS links from Meet (meeting codes and `/lookup/` links only), Zoom, Teams, and Webex. Calendar opens the HTTPS link, and the browser hands off to the installed app. Rewriting Zoom/Teams to `zoommtg://` and `msteams://` (preserving join parameters) waits on shared work 8 (meeting links), which also needs a fallback when the app is missing. Offer a choice in details when multiple links match. Escape invitation text. A direct Join must fit in the 4,096-byte item tag.
- `Wicket --extension calendar --submitted --action read-agenda` returns a structured agenda with stable IDs, optional search filter, calendar names/IDs (so the agent can edit `hiddenCalendars`), and invitation notes in details. It stays under 1,000,000 bytes: notes are cut at 4,000 bytes, and past the budget events keep only ID, title, time, and calendar, with the body saying what was cut. No calendars or all hidden returns `items: []` with a one-line reason; denied access exits 1 with the reason on stderr (headless `{"error":…}`).

### Permission and signing

Wicket already carries `com.apple.security.personal-information.calendars` (`Resources/Wicket.entitlements`) and `NSCalendarsFullAccessUsageDescription` (`Resources/Info.plist`); the extension carries neither. `ExtensionRunner` launches child processes through `Process` with normal responsible-process attribution, so the grant follows Wicket's Developer ID identity rather than the extension binary's hash. Separate ad-hoc–signed helper apps re-prompt on every rebuild because their designated requirement is tied to cdhash—never use a helper app.

## 4. What exists today

- The extension lives in [`Sources/Extensions/calendar`](../../Sources/Extensions/calendar): `EventKitReader.swift` is the only EventKit code; `Agenda.swift` renders the views, details, state rows, and `read-agenda` from a snapshot; `MeetingLink.swift` validates join links.
- [CalendarTests.swift](../../Tests/WicketTests/CalendarTests.swift) exercises Agenda and Week on a [recorded week](../../Tests/WicketTests/Fixtures/calendar-week.json) and a [clock change](../../Tests/WicketTests/Fixtures/calendar-clock-change.json) with no EventKit access. It also checks the single root entry, canvas submissions, and saved view. `panelCapture` draws `calendar-agenda`, `calendar-clock-change`, `calendar-week`, `calendar-empty-day`, `calendar-detail`, `calendar-waiting`, and `calendar-denied`.
- Headless reads return a structured refusal when Calendar access is missing ([Headless.swift](../../Sources/WicketApp/Headless.swift)).

## 5. Gaps

- Phase 0 real-Mac checks (section 6) have not run; Calendar access in the agent's sandbox is unverified.
- Native conferencing schemes (shared work 8) and in-page calendar chooser (shared work 9).
- `Permission.swift`'s Accessibility subtitle warns that an older build's grant may stop applying after an update, which conflicts with the expectation that Developer ID updates preserve grants—Phase 0 checks both Calendar and Accessibility together.

## 6. Implementation plan

0. **Owner's real-Mac checks:**
   - **Release-update pair:** Compare `codesign -dr -` across two consecutive Developer ID releases; grant Calendar and Accessibility on the first, update via Sparkle, and verify both still work without resetting.
   - **Agent sandbox:** Run `Wicket --extension calendar --submitted --action read-agenda` from Wicket-launched Claude Code and Codex in each permission mode.
   - **Calendar:** check 7 in [manual checks](../manual-checks.md).
1. **Agenda and Join:** Built (section 4).
2. **Later:** Calendar chooser (shared work 9).

## 7. Open question

Which agent permission modes block `tccd`/Calendar inside the CLI sandbox and therefore need a host route forwarding headless reads to the running Wicket instance of the same edition? Phase 0 settles this.
