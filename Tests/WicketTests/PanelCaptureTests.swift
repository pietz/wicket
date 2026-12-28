import AppKit
import SwiftUI
import Testing
import Vision

@testable import WicketApp

// Opt-in panel captures. Run with WICKET_CAPTURE_DIR set to a folder:
//
//   WICKET_CAPTURE_DIR=$PWD/docs/screens swift test --filter panelCapture
//
// Set WICKET_CAPTURE_STATES to a comma-separated list to capture just those states.
//
// Two runs draw identical pixels when `SWIFT_DETERMINISTIC_HASHING=1` is set too (an extension's report
// prints its request with unordered keys), so a refactor can be checked by comparing them.
//
// Every state is drawn offscreen in light and dark: no window is ordered front or made key, no
// event is posted, no real agent, microphone or global shortcut is used, and nothing outside
// scratch folders and the capture folder is touched. Surfaces show only their backing, because glass
// does not render offscreen. Native switches draw their inactive tint. The captures prove layout and
// foreground, not glass, focus or shadows. Each
// capture is read back with text recognition and must show the content its state promises.
// Without the variable the capture test is skipped and `scenariosSetUpTheirState` still checks
// the setup of every state without drawing anything. Capture cases run in order to keep just one
// pair of panels and one Vision request in flight.

private let captureDirectory = ProcessInfo.processInfo.environment["WICKET_CAPTURE_DIR"]
private let featuredExtensions = ["calculator", "units", "links-search", "caffeinate"]
private let captureStates = ProcessInfo.processInfo.environment["WICKET_CAPTURE_STATES"]?
  .split(separator: ",").map(String.init)

private let shellText = [
  "shell-root": ["git status --short", "Run in Wicket"],
  "shell-actions": ["Run in Wicket", "Open in Terminal"],
  "shell-output": ["git status --short", "README", "notes.txt"],
  "shell-failed": ["missing-folder", "Exit 1", "No such file or directory", "Open in Terminal"],
  "shell-stopped": ["tail -f build.log", "Stopped after 8 s", "Compiling sources"],
]

private let controlStates = [
  "canvas-text-fields", "canvas-text-invalid", "canvas-form", "canvas-control-details",
]

private let setupText = [
  "setup-root": ["Set up Wicket", "Shortcut", "appearance", "agent", "extensions"],
  "setup": ["Setup", "Shortcut", "Open Wicket", "Appearance", "Opacity", "Agent harness", "Claude Code"],
  "setup-agent-not-installed": ["Setup", "Agent", "Agent harness", "Not installed", "Codex"],
  "setup-extensions": ["Calendar", "Agenda and week view with meeting links", "Turn On"],
]

private let settingsPanelText = [
  "settings-root": ["Search Settings", "General", "Appearance", "Voice", "Extensions"],
  "settings-launcher-alias-actions": ["Calendar", "Set Alias", "Set Hotkey"],
  "settings-launcher-alias-form": ["Calendar", "Alias", "one word", "Save"],
  "settings-launcher-alias-result": ["Calendar", "Weekly Sync"],
  "settings-aliases": ["Aliases", "Calendar", "Clipboard", "Unavailable"],
  "settings-root-search": ["opacity", "Appearance"],
  "settings-launcher-extensions": ["Extensions"],
  "settings-launcher-match": ["Opacity", "Settings", "Appearance"],
  "settings-launcher-landing": ["Appearance", "Opacity"],
  "settings-general-filter": ["launch at login", "General", "Launch at Login"],
  "settings-agent-search-landing": ["Agent History", "Saved runs", "Clear History"],
  "settings-agent-filter-back": ["Agent History", "Saved runs", "Clear History"],
  "settings-general": [
    "General", "Open Wicket", "Launch at Login", "Open Config Folder", "Updates", "Turn Off",
  ],
  "settings-general-recording": ["Press a shortcut", "Esc Cancel", "Launch at Login"],
  "settings-hotkey-conflict": ["General", "Open Wicket", "still opens Wicket"],
  "settings-voice": [
    "Voice", "Listen when Wicket opens", "Permission", "Allowed", "Open Microphone Settings",
  ],
  "settings-voice-returned": ["Voice", "Permission", "Allowed", "Open Microphone Settings"],
  "settings-agent": [
    "Agent", "Claude uses Claude Code", "claude auth login", "Copy Sign-in Command",
    "Model", "Reasoning effort", "Permissions", "Ask", "Edits", "Auto", "Full",
    "Automatically approves or blocks actions", "Speed", "Stream answers",
    "Switching agent starts a new conversation",
  ],
  "settings-agent-codex": [
    "Agent", "ChatGPT uses the Codex CLI", "check sign-in", "Copy Sign-in Command",
    "Permissions", "Ask", "Edits", "Auto", "Full",
    "Can auto-approve access beyond the sandbox",
  ],
  "settings-agent-not-installed": [
    "Agent", "ChatGPT uses the Codex CLI", "installed", "codex login", "Copy Sign-in Command",
  ],
  "settings-agent-acp": [
    "Agent", "OpenCode", "Stream answers", "Loading settings",
    "OpenCode uses the OpenCode CLI, which is installed",
  ],
  "settings-agent-acp-options": [
    "Agent", "OpenCode", "Model", "Claude Opus 5.5", "Thinking", "Medium", "Mode", "Ask", "Auto",
    "Stream answers",
  ],
  "settings-agent-acp-pi": [
    "Agent", "Pi", "Model", "Claude Opus 5.5", "Thinking", "Medium", "Stream answers",
    "permission mode in Wicket",
  ],
  "settings-agent-history": ["Agent History", "Saved runs", "Clear History"],
  "settings-agent-confirm": [
    "Clear agent history", "Deletes every saved run", "Clear History", "Esc Cancel",
  ],
  "settings-appearance": ["Appearance", "Light", "Dark", "Opacity", "Text size"],
  "settings-extensions": [
    "Extensions", "Get Extensions", "Calculator", "Edited", "Update available", "Weather", "Off",
  ],
  "settings-catalog": ["Get Extensions", "Calculator", "Installed", "Quicklinks", "Weather"],
  "settings-catalog-detail": ["System", "Install", "Eject Disks", "Sleep Mac"],
  "settings-catalog-installing": ["System", "Installing", "Eject Disks"],
  "settings-extensions-back": ["Extensions", "Quicklinks", "Weather"],
  "settings-extensions-filter": ["window", "Windows", "Move and resize the focused window"],
  "settings-extension-window": [
    "Windows", "On", "Gap", "Saved Moves", "Coding", "Add Window Move",
    "Add a position and assign a hotkey",
  ],
  "settings-extension-off": ["Windows", "On", "Turn On", "Saved Moves"],
  "settings-extension-broken": ["Site Status", "Needs repair", "Invalid wicket.json"],
  "settings-extension-weather": ["Extensions", "Weather", "Default city", "Remove", "Show in Finder"],
  "settings-extension-trash": ["Weather", "to the Trash?", "Move to Trash", "Cancel"],
  "settings-extension-restore": ["Weather", "Restore Original", "Update available", "Move to Trash"],
  "settings-extension-restore-confirm": ["Weather", "edited catalog files", "Restore Original", "Cancel"],
  "settings-clipboard": ["Clipboard", "Saved clips", "Image storage", "0 KB", "Clear Clipboard History"],
  "settings-quicklinks": [
    "Quicklinks", "Bookmarks", "Wicket Docs", "Swift", "Add Bookmark", "Site Searches", "YouTube",
    "Add Site Search",
  ],
  "settings-quicklinks-add": ["Add Bookmark", "Title", "URL", "Keyword", "Save"],
  "settings-quicklinks-draft-reopened": ["Add Bookmark", "Team Handbook", "URL", "Keyword", "Save"],
  "settings-quicklinks-edit": ["Edit Bookmark", "Wicket Docs", "wicket.app", "Save"],
  "settings-quicklinks-search": ["Add Site Search", "Put {query} where the search text goes", "Save"],
  "settings-quicklinks-bookmark-invalid": ["Add Bookmark", "example.com", "Enter a complete URL", "Save"],
  "settings-quicklinks-search-invalid": [
    "Add Site Search", "example.com", "Use an HTTP or HTTPS URL", "Save",
  ],
  "settings-window-add": ["Add Window Move", "Title", "Anchor", "Center", "Width", "Height", "Save"],
  "settings-window-invalid": ["Add Window Move", "Coding", "Width", "Enter a number from 10 to 100", "Save"],
  "settings-text-editing": ["Windows", "Gap (points)", "Save"],
  "settings-text-invalid": ["Windows", "Gap", "Enter a number from 0 to 200"],
  "settings-config-broken": ["Config needs attention", "Open Config Folder", "Ask agent"],
  "settings-general-larger": ["General", "Open Wicket", "Launch at Login", "Open Config Folder"],
  "settings-window-move-form": ["Add Window Move", "Coding", "Width", "66.67", "Height", "Save"],
  "extension-grouped-card": [
    "Connection Preferences", "Server", "sync.example.com", "Port", "Diagnostics", "certificate expires",
    "another trusted authority",
  ],
]

private let systemText = [
  "system-audio-unmuted": ["Mute Audio"],
  "system-audio-muted": ["Unmute Audio"],
  "system-audio-unsupported": ["The current audio output does not support mute control"],
  "system-hidden-hidden": ["Show Hidden Files", "Hidden now", "relaunches Finder"],
  "system-hidden-showing": ["Hide Hidden Files", "Showing now", "relaunches Finder"],
  "system-eject-result": [
    "Archive, Backup", "Could not eject", "Wicket Installer", "Ejected", "Eject not started",
  ],
]

private let activityText = [
  "activity-compact": ["Summarize open pull requests", "Running", "Resume", "Actions"],
  "activity-suggestions": ["Summarize open pull requests", "Resume", "Calculator", "Calendar", "Chess"],
  "activity-typing": ["cal", "Calculator", "Calendar", "Open"],
  "activity-permission": ["Summarize open pull requests", "Needs permission", "Review"],
  "activity-ready": ["Summarize open pull requests", "Answer ready", "Read"],
  "activity-failed": ["Summarize open pull requests", "Failed", "Read"],
  "activity-cancel": ["Cancel this turn", "Keep Running", "Cancel Turn"],
]

private let states =
  [
    "emoji-browse", "emoji-search", "empty", "apps", "actions", "math", "ask", "answer", "answer-badges",
    "listening",
    "conversation-multi", "conversation-reopen", "conversation-long", "conversation-long-expanded",
    "working", "working-text", "streaming-long", "streaming-tiles",
    "canvas-fields", "permission-routine", "permission-high",
    "answer-opaque", "answer-small", "answer-large", "answer-larger", "apps-larger",
    "permission-routine-larger", "permission-command", "permission-command-selected",
    "permission-command-details",
    "extension-pattern", "extension-list", "extension-quicklinks-empty", "extension-detail", "extension-both",
    "extension-image-icons", "extension-quicklinks-icons",
    "weather-keyword", "weather-root", "weather-root-larger", "weather-page", "weather-default",
    "calculator-percent", "convert-duration", "convert-cached-rate",
    "caffeinate-keyword", "caffeinate-off", "caffeinate-draft", "caffeinate-on",
    "caffeinate-started", "caffeinate-refreshed",
    "calendar-agenda", "calendar-clock-change", "calendar-week", "calendar-empty-day", "calendar-detail",
    "calendar-waiting", "calendar-denied",
    "extension-targets", "extension-form-error", "extension-detail-larger", "asking", "asking-extension",
    "extension-error", "fields-empty", "fields-filled", "fields-command", "fields-open",
    "fields-long", "fields-three", "history", "history-larger", "history-reopened",
    "clipboard", "clipboard-larger", "clipboard-image",
  ] + activityText.keys.sorted() + transitions + ChartFixture.all.keys.sorted() + controlStates
  + settingsPanelText.keys.sorted()
  + setupText.keys.sorted() + systemText.keys.sorted() + shellText.keys.sorted()

/// Draw each transition at its checkpoint so the test catches broken intermediate frames.
private let transitions = [
  "arrival-root-held", "arrival-running", "arrival-page-ready", "arrival-back-held", "arrival-typed",
  "arrival-dictated", "extension-actions", "answer-actions", "extension-nested-detail",
  "extension-copy-actions",
  "extension-actions-back", "answer-actions-back", "asking-running-command", "asking-running-back",
  "history-back", "conversation-back-command", "hotkey-command-error", "hotkey-binding",
]

/// What text recognition must find, so a blank or broken panel fails.
private func expectedText(_ name: String) -> [String] {
  if name == "emoji-browse" { return ["Recent", "Paste"] }
  if name == "emoji-search" { return ["heart", "Paste"] }
  if let text =
    transitionText[name] ?? settingsPanelText[name] ?? setupText[name] ?? systemText[name] ?? shellText[name]
  {
    return text
  }
  if let text = activityText[name] { return text }
  if let chart = ChartFixture.all[name] { return chart.text }
  if name == "answer-badges" {
    return [
      "Release", "Preview", "Ready", "Review", "Blocked",
      "Draft", "Passing", "Delayed", "Failed",
      "Queued", "Synced", "Needs attention", "Offline",
    ]
  }
  if name == "weather-keyword" { return ["weather", "Ask agent"] }
  if name.hasPrefix("weather-root") {
    return ["Berlin", "overcast", "Feels like", "Wind", "Show Forecast", "Ask agent"]
  }
  if name == "calculator-percent" { return ["30%", "120", "36", "Calculator", "Copy"] }
  if name == "convert-duration" {
    return ["90 min", "1\(ProviderRequest.NumberMarks.current.decimal)5 hours", "Copy"]
  }
  if name == "convert-cached-rate" { return ["80 EUR", "Cached rate", "1 USD", "Copy"] }
  if name == "caffeinate-keyword" { return ["caff 2", "Caffeinate", "Minutes", "Seconds"] }
  if name == "caffeinate-off" { return ["Caffeinate", "Keep Awake", "Until you turn it off"] }
  if name == "caffeinate-draft" { return ["Keep Awake for 2 h 30 min", "Until"] }
  if name == "caffeinate-on" { return ["Awake until", "2 h 15 min left", "Turn Off", "Keep Awake"] }
  if name == "caffeinate-started" || name == "caffeinate-refreshed" {
    return ["Awake until", "2 h left", "Turn Off"]
  }
  if name == "calendar-agenda" {
    return [
      "Calendar", "Join", "Agenda", "Week", "Today", "Design review", "13:30", "14:30", "Now", "Zoom",
      "Focus time", "15:00", "17:00", "Tomorrow",
    ]
  }
  if name == "calendar-clock-change" { return ["Today", "Night shift", "UTC+02:00", "UTC+01:00", "Now"] }
  if name == "calendar-week" {
    return ["Agenda", "Week", "Mon 30", "Sun 6", "Team offsite", "Design review", "Focus time", "Climbing"]
  }
  if name == "calendar-empty-day" {
    return ["Agenda", "Week", "Nothing else today", "Tomorrow", "Team offsite"]
  }
  if name == "calendar-detail" {
    return ["Design review", "When", "Mon 30 Nov", "Calendar", "Work", "Join", "Onboarding flow"]
  }
  if name == "calendar-waiting" { return ["Waiting for Calendar Access"] }
  if name == "calendar-denied" { return ["Allow Calendar for Wicket", "Turn on Wicket under Calendars"] }
  if name == "weather-page" || name == "weather-default" {
    return ["Overcast", "Berlin, Germany", "Next hours", "Next days", "Wind"]
  }
  if name == "extension-image-icons" {
    return ["Team Release Notes", "Team Tools", "Team Home", "Team Search", "Quicklinks"]
  }
  if name == "extension-quicklinks-icons" { return ["Quicklinks", "Team Home", "Team Search"] }
  if name == "extension-quicklinks-empty" { return ["Quicklinks", "Add Bookmark", "Add Site Search"] }
  if name.contains("clipboard-image") {
    // Text recognition reads × as x, now and then.
    return ["Clipboard", "Image 1200", "Dimensions", "File size", "50m ago"]
  }
  if name.contains("clipboard") {
    return ["Clipboard", "func greet", "Hello", "2m ago", "Lines", "Characters", "Paste"]
  }
  if name.contains("permission-high") {
    return ["Allow Claude to delete files", "Deletes", "Show details", "Allow deletion"]
  }
  if name.contains("permission-routine") {
    return [
      "Allow Claude to edit files", "Update the weather extension", "main.py", "wicket.json",
      "Don't allow", "Allow once",
    ]
  }
  if name.hasPrefix("permission-command") {
    let rows = [
      "Waiting for permission", "Stock price history", "Allow Claude to run a command", "curl", "python3",
      "Allow once", "Don't allow",
    ]
    return rows
      + (name == "permission-command-details" ? ["Hide details", "regularMarketPrice"] : ["Show details"])
  }
  if name.contains("history-reopened") {
    return ["And for the whole week", "Build something useful", "Continuing conversation"]
  }
  if name.contains("history") {
    return ["Agent History", "How is the launch going", "Claude", "What should I build next", "ChatGPT"]
  }
  if name.contains("conversation-reopen") {
    return ["Could this work offline", "Continuing conversation", "End conversation"]
  }
  if name.contains("conversation-long") {
    return ["Ask a follow-up", "How can I improve", "Show", "Build something useful"]
  }
  if name.contains("conversation") {
    return ["Ask a follow-up", "What should I build next", "Build something useful"]
  }
  if name.contains("working-text") {
    return ["What should I build next", "Build something useful", "Cancel"]
  }
  if name.contains("working") { return ["What should I build next", "Cancel"] }
  if name == "streaming-tiles" {
    return ["1 month", "3 months", "Year to date", "Opening balance", "Closing balance", "Cancel"]
  }
  if name == "streaming-long" { return ["Next steps", "swift build", "Cancel"] }
  if name == "canvas-text-fields" { return ["Connection Preferences", "Server", "sync.example.com", "8443"] }
  if name == "canvas-text-invalid" { return ["Connection Preferences", "Enter a number from 1 to 65535"] }
  if name == "canvas-form" { return ["Add Window Move", "Coding", "Width", "66.67", "Keyword", "Save"] }
  if name == "canvas-control-details" {
    return [
      "Display Preferences", "Brightness", "70", "Standard Display Scaling", "Reset Display Preferences",
    ]
  }
  if name == "canvas-fields" { return ["Display", "Brightness", "Night Shift", "Appearance", "Scale"] }
  if name.contains("listening") { return ["rainbows", "Ask agent", "Listening", "Ask", "Close"] }
  if name.contains("asking-extension") {
    return ["Ask about Extension report", "Claude will see what Extension report shows", "Ask", "Esc Back"]
  }
  if name.contains("asking") { return ["Ask Claude", "Type a question for Claude", "Esc Back"] }
  if name.contains("extension-detail") {
    return [
      "Extension report", "A useful extension", "42", "Local extension", "One JSON view", "Actions",
      "Ask about Extension report",
    ]
  }
  if name.contains("extension-both") {
    return [
      "Extension report", "A useful extension", "Local extension", "Hourly forecast", "Weekly forecast",
      "Actions",
    ]
  }
  if name.contains("actions") {
    return ["Settings", "Actions", "Open", "Set Alias", "Set Hotkey", "esc Back"]
  }
  if name == "extension-form-error" {
    return ["Name Chart", "Title required", "Enter a chart title", "Save"]
  }
  if name.contains("extension-targets") { return ["Berlin this week", "Wed", "Hourly forecast", "Run"] }
  if name.contains("extension-error") {
    return ["Extension report", "Invalid extension view", "REPAIR", "Ask agent"]
  }
  if name.contains("fields-empty") { return ["caff", "Caffeinate", "hours", "minutes"] }
  if name.contains("fields-filled") { return ["caff", "Caffeinate", "12", "30"] }
  if name.contains("fields-open") { return ["Caffeinate", "hours", "minutes"] }
  if name.contains("fields-long") { return ["hours", "minutes", "Awake"] }
  if name.contains("fields-three") { return ["caff", "hours", "minutes", "seconds"] }
  if name.contains("fields-command") { return ["Caffeinate", "12", "30", "Awake for 12 h 30 min"] }
  if name.contains("extension-pattern") {
    return ["6\(ProviderRequest.NumberMarks.current.decimal)21", "Copy value", "Ask agent"]
  }
  if name.contains("extension-list") { return ["Quicklinks", "Search YouTube", "Search Wikipedia"] }
  if name.contains("answer") {
    return ["Ask a follow-up", "A good start", "Extensions", "Done in 12s"]
  }
  if name.contains("math") { return ["200", "28", "Calculator", "Copy", "Ask agent"] }
  if name.contains("ask") { return ["rainbows", "Ask agent"] }
  if name.contains("empty") { return ["Search", "Calculator", "Ask agent", "Open", "Close"] }
  return ["cal", "Calculator", "Calendar", "Ask agent", "Open", "Close"]
}

private let transitionText = [
  "arrival-root-held": ["Calculator", "Calendar", "Mover", "Notes", "esc Close"],
  "arrival-running": ["Slow list", "Running"],
  "arrival-page-ready": ["Weekly report", "Three releases shipped", "Release notes", "Owner"],
  "arrival-back-held": ["Notes", "Groceries", "Ideas"],
  "arrival-typed": ["fin", "Running", "Slow list"],
  "arrival-dictated": ["Finished yet", "Running", "Listening"],
  "extension-actions": ["Weekly report", "Actions", "Copy", "Refresh", "esc Back"],
  "answer-actions": ["Swift Testing", "Actions", "Open", "esc Back"],
  "extension-nested-detail": ["Known issues", "Two open problems remain", "Esc Back"],
  "extension-copy-actions": ["Known issues", "Actions", "Copy", "Show details", "esc Back"],
  "extension-actions-back": ["Weekly report", "Release notes", "Owner"],
  "answer-actions-back": ["Ask a follow-up", "Swift Testing", "Open", "End conversation"],
  "asking-running-command": ["Ask about Slow list", "Esc Back"],
  "asking-running-back": ["Slow list", "Running"],
  "history-back": ["Agent History", "How is the launch going", "What should I build next"],
  "conversation-back-command": ["Notes", "Groceries", "Ideas"],
  "hotkey-command-error": ["Mover", "exited with status 1", "REPAIR: no window to move"],
  "hotkey-binding": ["Slow list", "Left Half", "Windows"],
]

private let launchAnswer =
  "# A good start\nTwelve extensions, all local\n<columns><tile label=\"Extensions\" icon=\"puzzlepiece.extension\" title=\"12\" subtitle=\"3 new this week\"/><tile label=\"Response\" icon=\"bolt\" title=\"42 ms\"/></columns>\n<card icon=\"exclamationmark.triangle\">\n## Restart once\nAfter updating, quit and reopen Wicket.\n</card>\n<row label=\"Owner\" value=\"You\"/>\n<row label=\"Next\" value=\"Build something useful\"/>\n<progress label=\"Disk used\" value=\"420 of 600 GB\" percent=\"70\"/>\n<row label=\"14:30\" title=\"Train departs\" subtitle=\"Platform 6\"/>\n<row label=\"16:05\" title=\"Arrives in Berlin\"/>\n<badge label=\"Healthy\" tone=\"positive\"/> <badge label=\"v2.4\"/>\n<row title=\"Swift Testing\" subtitle=\"Apple guide\" open=\"https://developer.apple.com/documentation/testing\"/>\n<row title=\"Copy the summary\" copy=\"A good start\"/>\n<row title=\"How do I add an extension?\" ask=\"How do I add an extension?\"/>"
private let badgeAnswer = """
  # Release <badge label="Preview"/> <badge label="Ready" tone="positive"/> <badge label="Review" tone="warning"/> <badge label="Blocked" tone="negative"/>

  <badge label="Draft"/> <badge label="Passing" tone="positive"/> <badge label="Delayed" tone="warning"/> <badge label="Failed" tone="negative"/>

  Build <badge label="Queued"/>, notes <badge label="Synced" tone="positive"/>, feed <badge label="Offline" tone="negative"/>. Export <badge label="Needs attention" tone="warning"/>.
  """

// Include two plain tiles outside the grid. A shared nil scroll ID can hide the second one.
private let tileAnswer = """
  Returns
  <tile label="1 month" title="−0.60%" icon="arrow.down.right"/>
  <tile label="3 months" title="+1.41%" icon="arrow.up.right"/>
  <tile label="Year to date" title="+15.97%" icon="arrow.up.right"/>
  Account summary
  <tile label="Opening balance" title="€10,000"/>
  After fees
  <tile label="Closing balance" title="€11,597"/>
  """

private let streamingAnswer =
  launchAnswer
  + "\n\n## Next steps\n"
  + (1...6).map {
    "Step \($0) keeps the change small, checks it on a real Mac, and writes down what it learned."
  }
  .joined(separator: "\n\n") + "\n\n```sh\nswift build\nswift test --filter"
private let nextAnswer =
  "## Build something useful\nStart with a small weather extension. Put the current temperature in its result row, with the full forecast one step away.\n\nKeep it **local**, quick and easy to change."

/// A picture to copy: a sky, a sun and a hill, 1200×800 pixels.
@MainActor private func captureImage() -> Data {
  let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 800, bitsPerSample: 8, samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
  NSGradient(starting: .systemTeal, ending: .systemIndigo)!.draw(
    in: NSRect(x: 0, y: 0, width: 1200, height: 800), angle: 90)
  NSColor.systemYellow.setFill()
  NSBezierPath(ovalIn: NSRect(x: 780, y: 470, width: 200, height: 200)).fill()
  NSColor.systemGreen.setFill()
  NSBezierPath(ovalIn: NSRect(x: -300, y: -900, width: 1800, height: 1300)).fill()
  NSGraphicsContext.restoreGraphicsState()
  return bitmap.representation(using: .png, properties: [:])!
}

/// A panel that can never become key, so nothing here can take focus even by accident.
@MainActor final class CapturePanel: PalettePanel {
  override var canBecomeKey: Bool { false }
  override func orderFrontRegardless() {}
}

@MainActor private final class FixedApps {
  /// Answers only when cancelled, so a switch back to the root waits for its list.
  var held = false
  private let index = SearchIndex(
    ["Calendar", "Calculator", "Chess"].map { name in
      Row(
        id: name.lowercased(), title: name, subtitle: "Application",
        actions: [.open(URL(fileURLWithPath: "/System/Applications/" + name + ".app"))])
    })
  func search(_ input: String) async -> SearchIndex {
    if held { try? await Task.sleep(for: .seconds(60)) }
    return index
  }
}

/// This run's own scratch storage: runs in other clones at the same time never share a folder.
private let captureRun = FileManager.default.temporaryDirectory.appending(
  path: "wicket-capture-" + UUID().uuidString)

/// A scratch folder of this run, by name.
private func captureFolder(_ name: String) throws -> URL {
  let folder = captureRun.appending(path: name)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  return folder
}

/// Extensions whose failure report a capture draws (`extension-error`, `hotkey-command-error`): the
/// report shows the extension's folder, so these are the model's extensions at a path that is the same
/// in every run. Every run writes the same files and none removes them, so runs at the same time cannot
/// break each other.
private func reportedExtensions() throws -> URL {
  let root = FileManager.default.temporaryDirectory.appending(path: "wicket-capture-fixtures")
  func install(_ id: String, _ manifest: [String: Any], program: String, file: String = "main.sh") throws {
    let folder = root.appending(path: id)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: manifest, options: .sortedKeys).write(
      to: folder.appending(path: "wicket.json"), options: .atomic)
    try Data(program.utf8).write(to: folder.appending(path: file), options: .atomic)
  }
  try install(
    "demo",
    [
      "contract": 3, "name": "Extension report", "keyword": "demo",
      "command": ["/usr/bin/python3", "main.py"],
      "icon": "doc.text",
    ],
    program:
      "import json,sys; json.load(sys.stdin); sys.stderr.write('REPAIR: missing closing brace in main.py\\n'); print('{broken')",
    file: "main.py")
  try install(
    "mover",
    [
      "contract": 3, "name": "Mover", "keyword": "mover", "icon": "macwindow",
      "command": ["/bin/sh", "main.sh"],
      "items": [
        [
          "id": "left", "title": "Left half",
          "actions": [["type": "run", "action": "left", "background": true]],
        ]
      ],
    ], program: Scenario.moverProgram)
  return root
}

/// One state, fully set up and ready to draw. The view lives in a window that is never shown.
@MainActor private final class Scenario {
  let model: LauncherModel
  let controller: PaletteController?
  let view: NSView
  let folder: URL
  private var keep: [AnyObject] = []
  private var finishWork: (() async -> Void)?
  init(model: LauncherModel, controller: PaletteController?, view: NSView, folder: URL) {
    self.model = model
    self.controller = controller
    self.view = view
    self.folder = folder
  }
  func finish() async {
    await finishWork?()
    if let controller {
      controller.recorder.stop()
      await controller.finish()
    } else {
      await model.finish()
    }
    try? FileManager.default.removeItem(at: folder)
  }

  private static func textSize(_ state: String) -> (name: String, size: Configuration.TextSize) {
    for (suffix, size) in [
      ("-larger", Configuration.TextSize.larger), ("-large", .large), ("-small", .small),
    ] where state.hasSuffix(suffix) {
      return (String(state.dropLast(suffix.count)), size)
    }
    return (state, .medium)
  }

  /// `folder` names the scratch folder, so paths a capture draws (an extension's report) repeat; nil is a
  /// unique one.
  static func make(
    _ state: String, dark: Bool, folder name: String? = nil, drawsGlass: Bool = false,
    turn: (question: String, reply: String) = ("How is the launch going?", launchAnswer)
  ) async throws -> Scenario {
    _ = NSApplication.shared
    // Reproduce the glass's inherited colours for this prose regression even without its backdrop.
    let appearance = NSAppearance(
      named: state == "prose-headline" ? (dark ? .vibrantDark : .vibrantLight) : (dark ? .darkAqua : .aqua))
    let folder = try name.map(captureFolder) ?? scratch()
    if setupText[state] != nil {
      return try await setupPanel(state, folder: folder, appearance: appearance)
    }
    if settingsPanelText[state] != nil, state != "extension-grouped-card",
      state != "settings-window-move-form"
    {
      return try await settingsPanel(state, folder: folder, appearance: appearance, draw: name != nil)
    }

    let (name, size) = textSize(state)
    let transcriber = FakeTranscriber()
    let runs = AgentHistory(url: folder.appending(path: "agent-history.json"))
    let clipboard =
      name.hasPrefix("clipboard")
      ? ClipboardHistory(
        url: folder.appending(path: "private/clipboard-history.json"), pasteboard: FakePasteboard(),
        interval: nil) : nil
    let apps = FixedApps()
    if ["extension-error", "hotkey-command-error"].contains(name) {
      // Linked as a whole, so the reported folders resolve to the same path in every run.
      try FileManager.default.createSymbolicLink(
        at: folder.appending(path: "extensions"), withDestinationURL: try reportedExtensions())
    } else {
      linkOfficialExtensions(into: folder)
    }
    let model = LauncherModel(
      apps: apps.search, clipboard: clipboard, agentHistory: runs,
      history: UsageHistory(url: folder.appending(path: "usage.json")), folder: folder)
    model.store.update {
      $0.voice.listenOnOpen = name == "listening" || name == "arrival-dictated"
      $0.textSize = size
      if activityText[name] != nil { $0.resultsOnlyWhenTyping = name != "activity-suggestions" }
      $0.agent.streamAnswers = ["working-text", "chart-pending", "streaming-long", "streaming-tiles"]
        .contains(name)
      if name == "answer-opaque" { $0.opacity = 1 }
    }
    let panel = CapturePanel()
    panel.appearance = appearance
    let controller = PaletteController(
      model: model, drawsGlass: drawsGlass, panel: panel,
      frozenTurnElapsed: activityText[name] == nil ? 4.4 : 24.2,
      transcriber: { transcriber })
    let scenario = Scenario(
      model: model, controller: controller, view: panel.contentView!, folder: folder)
    scenario.keep.append(transcriber)
    scenario.keep.append(apps)

    if name == "answer-badges" {
      try await finishTurn(model, "What is the release status?", badgeAnswer)
    } else if name.hasPrefix("answer") || (name.hasPrefix("conversation") && !transitions.contains(name)) {
      try await finishTurn(model, turn.question, turn.reply, elapsed: 12.75)
    }
    if transitions.contains(name) {
      try await transition(name, scenario, apps: apps, transcriber: transcriber, runs: runs)
      return scenario
    }
    switch name {
    case _ where activityText[name] != nil:
      let agent = FakeAgent()
      scenario.keep.append(agent)
      model.agent.connect = { _, _, _ in agent }
      model.navigator.send("Summarize open pull requests")
      try #require(await eventually { agent.running })
      try #require(model.navigator.escape())
      switch name {
      case "activity-permission": agent.ask()
      case "activity-ready":
        agent.text(nextAnswer)
        agent.end()
      case "activity-failed": agent.onEvent(.failed("The agent stopped."))
      case "activity-typing": model.navigator.editInput("cal")
      case "activity-cancel": model.navigator.cancelTurn()
      default: break
      }
    case "emoji-browse", "emoji-search":
      await model.extensions.reload()
      let nav = model.navigator
      nav.go(Address(id: "extension:emoji"))
      await nav.settled()
      if name == "emoji-search" {
        nav.input = "heart"
      } else {
        for glyph in ["🎉", "🙌", "😍", "🤔", "🥳", "✨", "🚀", "😅", "🔥", "👍", "😂", "❤️"] {
          if let item = nav.results.first(where: { $0.row.icon == glyph }) { nav.record(item) }
        }
        nav.refresh()
      }
      await nav.settled()
    case "apps": model.navigator.input = "cal"
    case "math", "calculator-percent", "convert-duration":
      await model.extensions.reload()
      model.navigator.input =
        switch name {
        case "calculator-percent": "30% of 120"
        case "convert-duration": "90 min in hours"
        default: "200*10%+2^3"
        }
      await model.navigator.settled()
    case "convert-cached-rate":
      let runner = ExtensionRunner(dataDirectory: folder.appending(path: "extension-data"))
      try await seedRecordedUSDToEUR(in: runner, stale: true)
      await model.extensions.reload()
      model.navigator.input = "100 usd to eur"
      await model.navigator.settled()
      try #require(model.navigator.selected?.row.subtitle == "Cached rate · Copy value")
    case "weather-keyword", "weather-root", "weather-page", "weather-default":
      let runner = ExtensionRunner(dataDirectory: folder.appending(path: "extension-data"))
      try await seedRecordedWeather(in: runner.dataDirectory(for: "extension:weather"))
      await model.extensions.reload()
      if name == "weather-default" {
        model.store.update { $0.extensions["weather"] = .object("defaultCity", .string("Berlin")) }
        model.navigator.go(Address(id: "extension:weather", link: true))
        await model.navigator.settled()
      } else {
        model.navigator.input = name == "weather-keyword" ? "weather " : "weather Berlin"
        await model.navigator.settled()
        try #require(model.navigator.selected?.row.id == (name == "weather-keyword" ? "command" : "weather"))
        if name == "weather-page" {
          try #require(model.activateReturn())
          await model.navigator.settled()
        }
      }
    case "caffeinate-started", "caffeinate-refreshed":
      var manifest = try #require(
        JSONSerialization.jsonObject(
          with: Data(contentsOf: officialExtensions.appending(path: "caffeinate/wicket.json")))
          as? [String: Any])
      manifest["command"] = nil
      let views = try recordedCaffeinateViews()
      let script = """
        case "$(cat)" in
          *'"event":"action"'*'"action":"stop"'*|*'"action":"stop"'*'"event":"action"'*)
            echo '{"home":true,"items":[]}'
            ;;
          *'"event":"action"'*|*'"event":"match"'*) cat <<'CONFIRMATION'
        \(views.confirmation)
        CONFIRMATION
            ;;
          *) cat <<'PREVIEW'
        \(views.preview)
        PREVIEW
            ;;
        esac
        """
      _ = try extensionFolder(folder, name: "caffeinate", script: script, fields: manifest)
      await model.extensions.reload()
      // Use the recorded keeper for both the submit and the empty home match.
      controller.show(orderFront: false, listen: false)
      if name == "caffeinate-refreshed" {
        model.navigator.go(Address(id: "extension:caffeinate", input: "2", link: true))
      } else {
        model.navigator.input = "caff"
        await model.navigator.settled()
        try #require(model.navigator.moveFocus(1))
        model.navigator.setField("hours", to: "2")
      }
      await model.navigator.settled()
      if name == "caffeinate-refreshed" {
        try #require(model.navigator.selected?.row.title == "Keep Awake for 2 h")
      }
      model.navigator.run()
      await model.navigator.settled()
      return scenario
    case "caffeinate-keyword", "caffeinate-off", "caffeinate-draft", "caffeinate-on":
      if name == "caffeinate-on" {
        // A record of a live process in place of a running keeper: this test process, which no run
        // here asks to stop.
        let data = ExtensionRunner(dataDirectory: folder.appending(path: "extension-data"))
          .dataDirectory(for: "extension:caffeinate")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let start = try #require(ProcessTree.startTime(of: getpid()))
        let until = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + 8100 * 1_000_000_000
        try "\(getpid()) \(start) \(until)\n".write(
          to: data.appending(path: "awake"), atomically: true, encoding: .utf8)
      }
      await model.extensions.reload()
      model.navigator.input = name == "caffeinate-keyword" ? "caff 2" : "caff"
      await model.navigator.settled()
      if name != "caffeinate-keyword" {
        try #require(model.activateReturn())
        await model.navigator.settled()
      }
      if name == "caffeinate-draft" {
        model.navigator.editInput("2")
        model.navigator.setField("minutes", to: "30")
        await model.navigator.settled()
      }
    case "ask": model.navigator.input = "How do rainbows form?"
    case "listening":
      controller.input.arm()
      transcriber.feeds[0].yield(.audio(.now))
      transcriber.feeds[0].yield(.transcript("How do rainbows form?"))
      #expect(await eventually { model.navigator.input == "How do rainbows form?" })
    case "conversation-reopen":
      model.navigator.input = "Could this work offline?"
      model.navigator.dismiss()
      model.reopen()
    case _ where name.hasPrefix("conversation") || name.hasPrefix("permission") || name.hasPrefix("working"):
      let agent = FakeAgent()
      scenario.keep.append(agent)
      model.agent.connect = { _, _, _ in agent }
      let question =
        name.hasPrefix("conversation-long")
        ? String(
          repeating: "How can I improve this launcher while keeping the experience calm and native? ",
          count: 5)
        : (name.hasPrefix("permission-command")
          ? "Stock price history"
          : (name.hasPrefix("permission") ? "Update the weather extension" : "What should I build next?"))
      model.navigator.send(question)
      #expect(await eventually { agent.running })
      if name.hasPrefix("permission") {
        agent.onEvent(.permission(permissionRequest(name, folder: folder)))
        #expect(await eventually { !model.agent.permissions.isEmpty })
        if name == "permission-command-selected" { model.navigator.move(1) }
        if name == "permission-command-details" {
          model.navigator.move(1)
          model.navigator.move(1)
          model.navigator.run()
        }
      } else if name == "working-text" {
        agent.text(nextAnswer)
        #expect(await eventually { !model.agent.answer.isEmpty })
      } else if name != "working" {
        agent.text(nextAnswer)
        agent.end()
        #expect(await eventually { !model.agent.busy })
      }
      if name == "conversation-long-expanded" { model.navigator.toggleQuestion() }
    case "chart-nested":
      try await configureExtension(name, model)
    case "streaming-long", "streaming-tiles":
      // Mount the page as the reply arrives, as it would be during a real turn.
      controller.show(orderFront: false, listen: false)
      let agent = FakeAgent()
      scenario.keep.append(agent)
      model.agent.connect = { _, _, _ in agent }
      model.navigator.send("How is the launch going?")
      #expect(await eventually { agent.running })
      // In pieces, as a reply arrives, each drawn before the next.
      var sent = ""
      let answer = name == "streaming-tiles" ? tileAnswer : streamingAnswer
      for piece in answer.split(separator: "\n", omittingEmptySubsequences: false) {
        let delta = (sent.isEmpty ? "" : "\n") + piece
        sent += delta
        agent.text(delta)
        #expect(await eventually { model.agent.answer == sent })
        scenario.view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(50))
      }
      return scenario
    case _
    where controlStates.contains(state) || state == "extension-grouped-card"
      || state == "settings-window-move-form":
      let response = try Data(contentsOf: fixtureURL("capture-page-controls.json"))
      let views = try JSONDecoder().decode([String: ProviderView].self, from: response)
      var recorded = try #require(views[state == "settings-window-move-form" ? "canvas-form" : state])
      if state == "settings-window-move-form" {
        let manifest = try JSONDecoder().decode(
          ExtensionManifest.self,
          from: Data(contentsOf: officialExtensions.appending(path: "window/wicket.json")))
        let list = try #require(manifest.settings.compactMap(\.list).first)
        let fields = list.editableFields.map { field in
          var field = field
          field.value = field.name == "width" ? "66.67" : codingMove[field.name]
          return field
        }
        let form = recorded.form
        recorded = ProviderView(fields: fields, title: recorded.title)
        recorded.form = form
      }
      let wire = String(decoding: try JSONEncoder().encode(recorded), as: UTF8.self)
      _ = try extensionFolder(
        folder, name: "controls", script: "cat >/dev/null\ncat <<'PAGE'\n\(wire)\nPAGE",
        fields: ["name": state == "settings-window-move-form" ? "Windows" : "Canvas Controls", "fields": []])
      await model.extensions.reload()
      let navigator = model.navigator
      navigator.go(Address(id: "controls"))
      await navigator.settled()
      if state == "canvas-text-invalid" {
        let turn = navigator.pageTurn
        navigator.focusPageText("port", turn: turn)
        navigator.editPageText("port", to: "70000", turn: turn)
        navigator.run()
      }
      if state == "canvas-control-details" { navigator.move(1) }
    case "canvas-fields":
      let view = ProviderView(
        body: """
          ## Display
          Changes apply as you make them.
          <field name="brightness"/>
          <field name="nightShift"/>
          <field name="appearance"/>
          <field name="scale"/>
          <row title="Open Displays Settings" icon="display" open="https://apple.com"/>
          """,
        fields: [
          .init(
            name: "brightness", type: .number, description: "Brightness", min: 0, max: 100, step: 5,
            value: "70"),
          .init(name: "nightShift", type: .bool, description: "Night Shift", value: "true"),
          .init(
            name: "appearance", type: .choice, description: "Appearance",
            options: [
              .init("light", label: "Light"), .init("dark", label: "Dark"), .init("auto", label: "Auto"),
            ],
            value: "auto"),
          .init(
            name: "scale", type: .choice, description: "Scale",
            options: ["Default", "More Space", "Larger Text", "Largest", "Smallest", "Custom"].map {
              .init($0)
            }),
        ])
      _ = try extensionFolder(
        folder, name: "display",
        script:
          "cat >/dev/null\nprintf '%s' '\(String(decoding: try JSONEncoder().encode(view), as: UTF8.self))'",
        fields: ["name": "Display", "fields": []])
      await model.extensions.reload()
      model.navigator.go(Address(id: "display"))
      await model.navigator.settled()
      model.navigator.move(1)
    case "chart-pending":
      let fixture = try #require(ChartFixture.all[state])
      let agent = FakeAgent()
      scenario.keep.append(agent)
      model.agent.connect = { _, _, _ in agent }
      model.navigator.send(fixture.question)
      #expect(await eventually { agent.running })
      agent.text(fixture.body)
      #expect(await eventually { model.agent.answer == fixture.body })
    case _ where ChartFixture.all[state] != nil:
      let fixture = try #require(ChartFixture.all[state])
      try await finishTurn(model, fixture.question, fixture.body)
    case "clipboard", "clipboard-image":
      let clips = try #require(clipboard)
      model.store.update { $0.providers = [.init("clipboard")] }
      let minute: TimeInterval = 60
      await clips.capture(image: captureImage(), now: Date() - 50 * minute)
      clips.capture("https://wicket.app/docs/extensions", now: Date() - 20 * minute)
      clips.capture("Launch review moved to 15:00, room 2", now: Date() - 9 * minute)
      clips.capture(
        "func greet(_ name: String) -> String {\n  // Say hello.\n  \"Hello, \\(name)!\"\n}",
        now: Date() - 2 * minute)
      model.navigator.go(Address(extensionName: "clipboard"))
      if name == "clipboard-image" { model.navigator.move(3) }
    case "actions":
      model.navigator.input = "settings"
      await model.navigator.settled()
      model.navigator.toggleActions()
    case "extension-image-icons", "extension-quicklinks-icons":
      let tools = try extensionFolder(
        folder, name: "team-tools",
        fields: [
          "name": "Team Tools", "icon": "hammer",
          "items": [
            ["id": "release", "title": "Team Release Notes", "icon": "release.png", "actions": []]
          ],
        ])
      let home = "https://team.example"
      model.store.update {
        $0.extensions["links-search"] = .object([
          "links": .array([
            .object(["id": .string("home"), "title": .string("Team Home"), "url": .string(home)])
          ]),
          "searches": .array([
            .object([
              "id": .string("search"), "title": .string("Team Search"), "keyword": .string("ts"),
              "url": .string("https://search.example/?q={query}"),
            ])
          ]),
        ])
      }
      let data = ExtensionRunner(dataDirectory: folder.appending(path: "extension-data"))
        .dataDirectory(for: "extension:links-search")
      let icons = data.appending(path: "links")
      try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
      try FileManager.default.copyItem(
        at: fixtureURL("image-icons/favicon.png"), to: icons.appending(path: "home.png"))
      try FileManager.default.copyItem(
        at: fixtureURL("image-icons/release.png"), to: tools.appending(path: "release.png"))
      await model.extensions.reload()
      if name == "extension-image-icons" {
        model.navigator.input = "team"
      } else {
        model.navigator.go(Address(id: "extension:links-search", link: true))
      }
    case _ where shellText[name] != nil:
      try await configureShell(name, model, controller: controller)
      return scenario
    case _ where systemText[name] != nil:
      try await configureSystem(name, model)
    case _ where name.hasPrefix("extension-"): try await configureExtension(name, model)
    case _ where name.hasPrefix("calendar-"):
      try await configureCalendar(name, scenario)
      if name == "calendar-waiting" { return scenario }
    case "asking": model.navigator.askAgent()
    case "asking-extension":
      try await configureExtension("extension-detail", model)
      model.navigator.askAgent()
    case _ where name.hasPrefix("fields-"): try await configureFields(name, model)
    case "history", "history-reopened":
      let hour: TimeInterval = 3600
      runs.save(
        .init(
          id: "older", agent: .codex, session: "t", used: Date().addingTimeInterval(-26 * hour), source: nil,
          turns: [.init(question: "What should I build next?", answer: nextAnswer)]))
      runs.save(
        .init(
          id: "newer", agent: .claude, session: "s", used: Date().addingTimeInterval(-2 * hour),
          source: nil,
          turns: [
            .init(question: "How is the launch going?", answer: launchAnswer),
            .init(question: "And for the whole week?", answer: nextAnswer),
          ]))
      model.navigator.go(Address(extensionName: "history"))
      await model.navigator.settled()
      if name == "history-reopened" { model.activateReturn() }
    default: break
    }
    controller.show(orderFront: false, listen: false)
    await model.navigator.settled()
    if name == "system-eject-result" {
      try #require(model.navigator.selected?.row.id == "item:eject")
      try #require(model.activateReturn())
      await model.navigator.settled()
    }
    if name == "calendar-detail" { try await openCalendarDetail(model) }
    return scenario
  }

  /// Sets a transition up from the panel as it is shown, and stops at its checkpoint. Its work may still
  /// be running, held by an extension that never answers or apps that answer only when cancelled.
  private static func transition(
    _ name: String, _ scenario: Scenario, apps: FixedApps, transcriber: FakeTranscriber, runs: AgentHistory
  ) async throws {
    let model = scenario.model
    let controller = try #require(scenario.controller)
    // The hotkey's failing program is in `reportedExtensions`.
    // The binding fixture uses the official Windows item, so it only shows one Left Half.
    try installTransitionExtensions(
      model.agent.folder, mover: !["hotkey-command-error", "hotkey-binding"].contains(name))
    model.extensions.onCatalogChange = nil
    await model.extensions.reload()
    controller.show(orderFront: false, listen: false)
    await model.navigator.settled()
    // Held: the switch waits for content that does not come while the capture is drawn.
    model.navigator.arrivalDeadline = .seconds(60)
    // A running command is drawn as it looks once its busy state shows.
    model.navigator.busyDelay = .zero
    switch name {
    case "arrival-root-held": model.navigator.go(Address(id: "slow"), submitted: true)
    case "arrival-running", "asking-running-command", "asking-running-back":
      model.navigator.arrivalDeadline = .milliseconds(1)
      model.navigator.go(Address(id: "slow"), submitted: true)
      #expect(await eventually { model.navigator.command?.busy == true })
      if name != "arrival-running" { model.navigator.askAgent() }
      if name == "asking-running-back" { #expect(model.navigator.escape()) }
    case "arrival-page-ready", "extension-actions", "extension-nested-detail", "extension-copy-actions",
      "extension-actions-back":
      model.navigator.go(Address(id: "report"), submitted: true)
      await model.navigator.settled()
      switch name {
      case "extension-actions": model.navigator.toggleActions()
      case "extension-nested-detail", "extension-copy-actions":
        // Release notes, then Known issues inside its detail.
        model.navigator.move(1)
        model.activateReturn()
        model.navigator.move(1)
        model.navigator.toggleActions()
        if name == "extension-nested-detail" {
          model.navigator.move(1)
          model.activateReturn()
        }
      case "extension-actions-back":
        model.navigator.move(1)
        model.navigator.toggleActions()
        #expect(model.navigator.escape())
      default: break
      }
    case "arrival-back-held":
      model.navigator.go(Address(id: "notes"), submitted: true)
      apps.held = true
      #expect(model.navigator.escape())
    case "arrival-typed":
      model.navigator.go(Address(id: "slow"), submitted: true)
      model.navigator.editInput("fin")
    case "arrival-dictated":
      let input = try #require(scenario.controller?.input)
      input.arm()
      transcriber.feeds[0].yield(.audio(.now))
      #expect(await eventually { input.voice?.state == .listening })
      model.navigator.go(Address(id: "slow"), submitted: true)
      transcriber.feeds[0].yield(.transcript("Finished yet?"))
      #expect(await eventually { model.navigator.command != nil })
    case "answer-actions", "answer-actions-back":
      model.navigator.move(1)
      model.navigator.toggleActions()
      if name == "answer-actions-back" { #expect(model.navigator.escape()) }
    case "history-back":
      runs.save(
        .init(
          id: "older", agent: .codex, session: "t", used: Date().addingTimeInterval(-26 * 3600), source: nil,
          turns: [.init(question: "What should I build next?", answer: nextAnswer)]))
      runs.save(
        .init(
          id: "newer", agent: .claude, session: "s", used: Date().addingTimeInterval(-2 * 3600), source: nil,
          turns: [.init(question: "How is the launch going?", answer: launchAnswer)]))
      model.navigator.go(Address(extensionName: "history"))
      model.activateReturn()
      #expect(model.agent.continuing && model.navigator.escape())
      await model.navigator.settled()
    case "conversation-back-command":
      let agent = FakeAgent()
      scenario.keep.append(agent)
      model.agent.connect = { _, _, _ in agent }
      model.navigator.go(Address(id: "notes"), submitted: true)
      model.navigator.editInput("Which note is oldest?")
      model.navigator.askAgent()
      #expect(await eventually { agent.running })
      agent.text(nextAnswer)
      agent.end()
      #expect(await eventually { !model.agent.busy })
      #expect(model.navigator.escape())
      await model.navigator.settled()
    case "hotkey-command-error":
      controller.hide()
      let surface = RecordingSurface(wrapping: controller)
      surface.showing = { controller.show(orderFront: false, listen: false, arriving: $0) }
      scenario.keep.append(surface)
      model.navigator.surface = surface
      model.press(HotkeyTarget(target: "extension:mover", item: "left"))
      await model.navigator.settled()
    case "hotkey-binding":
      model.store.bind(try Shortcut("ctrl+option+s"), to: HotkeyTarget(target: "extension:slow"))
      model.store.bind(
        try Shortcut("ctrl+option+left"), to: HotkeyTarget(target: "extension:window", item: "left"))
      model.navigator.input = "l"
      await model.navigator.settled()
    default: Issue.record("No transition named \(name)")
    }
    if ["arrival-running", "asking-running-back", "arrival-typed", "arrival-dictated"].contains(name) {
      #expect(await eventually { model.navigator.showsBusy })
    }
  }

  /// The commands the transitions switch between: a list that answers only once released (never, in a
  /// capture), a page with a nested detail and actions, items from the manifest, and a hotkey's program
  /// that fails.
  private static func installTransitionExtensions(_ folder: URL, mover: Bool) throws {
    func install(_ id: String, _ manifest: [String: Any], script: String? = nil, view: ProviderView? = nil)
      throws
    {
      let extensionFolder = folder.appending(path: "extensions/" + id)
      try FileManager.default.createDirectory(at: extensionFolder, withIntermediateDirectories: true)
      var manifest = manifest
      if script != nil || view != nil {
        manifest["contract"] = 3
        manifest["command"] = ["/bin/sh", "main.sh"]
      }
      try JSONSerialization.data(withJSONObject: manifest, options: .sortedKeys).write(
        to: extensionFolder.appending(path: "wicket.json"))
      if let view { try JSONEncoder().encode(view).write(to: extensionFolder.appending(path: "view.json")) }
      let program = script ?? "cat >/dev/null\ncat view.json"
      try Data(program.utf8).write(to: extensionFolder.appending(path: "main.sh"))
    }
    try install(
      "slow", ["name": "Slow list", "keyword": "slow", "icon": "hourglass"],
      script: """
        cat >/dev/null
        while [ ! -e release ]; do sleep 0.02; done
        printf '%s' '{"items":[{"id":"done","title":"Finished","actions":[]}]}'
        """)
    try install(
      "report", ["name": "Weekly report", "keyword": "report", "icon": "doc.text"],
      view: ProviderView(
        body: """
          ## Weekly report
          Three releases shipped, one is waiting for review.
          <row title="Release notes" subtitle="0.4 beta" copy="0.4 beta">
          Two features landed and one fix.
          <row title="Known issues" copy-body="true">Two open problems remain before the release.</row>
          </row>
          <row label="Owner" value="You"/>
          """,
        actions: [.copy("3 releases"), .run(Address(action: "refresh"), title: "Refresh")]))
    try install(
      "notes",
      [
        "name": "Notes", "keyword": "notes", "icon": "note.text",
        "items": ["Groceries", "Ideas"].map {
          ["id": $0.lowercased(), "title": $0, "actions": [["type": "copy", "text": $0]]]
        },
      ])
    guard mover else { return }
    try install(
      "mover",
      [
        "name": "Mover", "keyword": "mover", "icon": "macwindow",
        "items": [
          [
            "id": "left", "title": "Left half",
            "actions": [["type": "run", "action": "left", "background": true]],
          ]
        ],
      ],
      script: moverProgram)
  }
  nonisolated static let moverProgram = "cat >/dev/null\necho 'REPAIR: no window to move' >&2\nexit 1"

  private static func permissionRequest(_ name: String, folder: URL) -> AgentPermission {
    if name.hasPrefix("permission-command") {
      let command =
        #"curl -s "https://market.example.com/chart/EXAMPLE?range=1y&interval=1mo" | python3 -c "import json,sys,datetime;r=json.load(sys.stdin)['chart']['result'][0];t=r['timestamp'];c=r['indicators']['quote'][0]['close'];m=r['meta'];print(m.get('regularMarketPrice'));print([(datetime.date.fromtimestamp(a),round(b,2)) for a,b in zip(t,c)])""#
      let input = JSONValue.object("command", .string(command))
      return AgentPermission(
        id: .number(1), title: ClaudeTranslator.title("Bash", input), kind: .execute, command: command,
        raw: .object("tool_name", .string("Bash"), "input", input))
    }
    let high = name == "permission-high"
    let paths =
      high
      ? ["/Users/example/Documents/old-weather.json"]
      : [
        folder.appending(path: "extensions/weather/main.py").path,
        folder.appending(path: "extensions/weather/wicket.json").path,
      ]
    return AgentPermission(
      id: .number(1), title: high ? "Delete the old weather data" : "Update the weather extension",
      kind: high ? .delete : .edit, paths: paths,
      raw: .object(
        "command", .string(high ? "rm ~/Documents/old-weather.json" : "Update weather sources and manifest")))
  }

  private static func configureExtension(_ state: String, _ model: LauncherModel) async throws {
    let folder = model.agent.folder
    let host = model.extensions
    try ExtensionHost.installFiles(in: folder)
    host.onCatalogChange = nil
    if state == "extension-targets" {
      // A body whose days run the extension again, then its JSON items as rows; the third day selected.
      let demo = folder.appending(path: "extensions/demo")
      try FileManager.default.createDirectory(at: demo, withIntermediateDirectories: true)
      try JSONSerialization.data(withJSONObject: [
        "contract": 3, "name": "Weather", "keyword": "demo", "command": ["/usr/bin/python3", "main.py"],
        "icon": "cloud.sun",
      ]).write(to: demo.appending(path: "wicket.json"))
      let labels = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
      let icons = [
        "cloud", "cloud.rain", "cloud.heavyrain", "cloud.sun.rain", "cloud.sun", "sun.max", "sun.max",
      ]
      let days = zip(labels, icons).enumerated().map { index, day in
        var item = Row(
          id: day.0.lowercased(), title: "\(12 - index % 4)° \(5 + index % 3)°", icon: day.1,
          actions: [.run(Address(fields: ["day": day.0.lowercased()], action: "day"))])
        item.subtitle = day.0
        return item
      }
      let tiles = days.map { #"<tile item="\#($0.id)"/>"# }.joined()
      let view = ProviderView(
        body: "## Berlin this week\nMild and wet, dry at the weekend.\n<columns>\(tiles)</columns>",
        items: days + [
          Row(
            id: "hourly", title: "Hourly forecast", subtitle: "Next 24 hours", icon: "clock",
            actions: [.run(Address(fields: ["view": "hourly"]))]),
          Row(
            id: "radar", title: "Rain radar", subtitle: "Deutscher Wetterdienst", icon: "map",
            actions: [.open(URL(string: "https://www.dwd.de")!, title: "Open radar")]),
        ], actions: [.copy("12°")])
      try JSONEncoder().encode(view).write(to: demo.appending(path: "view.json"))
      try Data("import json,sys; json.load(sys.stdin); sys.stdout.write(open('view.json').read())".utf8)
        .write(
          to: demo.appending(path: "main.py"))
      await host.reload()
      model.navigator.input = "demo"
      await model.navigator.settled()
      _ = model.activateReturn()
      await model.navigator.settled()
      for _ in 0..<3 { model.navigator.move(1) }
    } else if state == "extension-form-error" {
      let demo = folder.appending(path: "extensions/canvas-controls")
      try FileManager.default.copyItem(at: folder.appending(path: "examples/canvas-controls"), to: demo)
      await host.reload()
      model.navigator.go(Address(id: "canvas-controls"))
      await model.navigator.settled()
      let edit = try #require(model.navigator.results.first { $0.row.id == "name-chart" })
      model.navigator.runRow(edit)
      await model.navigator.settled()
      model.navigator.run()
      await model.navigator.settled()
    } else if state == "extension-error" {
      // Its extension is in `reportedExtensions`.
      await host.reload()
      model.navigator.input = "demo"
      await model.navigator.settled()
      _ = model.activateReturn()
      await model.navigator.settled()
    } else if ["extension-detail", "extension-both", "chart-nested"].contains(state) {
      let demo = folder.appending(path: "extensions/demo")
      try FileManager.default.createDirectory(at: demo, withIntermediateDirectories: true)
      try JSONSerialization.data(withJSONObject: [
        "contract": 3, "name": "Extension report", "keyword": "demo",
        "command": ["/usr/bin/python3", "main.py"],
        "icon": "doc.text",
        "fields": [["name": "query", "type": "text", "description": "Search"]],
      ]).write(to: demo.appending(path: "wicket.json"))
      let both = state == "extension-both"
      let view = ProviderView(
        body: ChartFixture.all[state]?.body
          ?? "## A useful extension\n<tile label=\"Total\" title=\"42\"/>\n<card>Written by a program, displayed by Wicket.</card>\n<row label=\"Source\" value=\"Local extension\"/>\n<row label=\"Format\" value=\"One JSON view\"/>",
        items: both
          ? [
            Row(
              id: "hourly", title: "Hourly forecast", subtitle: "Next 24 hours", icon: "clock",
              actions: [.run(Address(fields: ["view": "hourly"]), title: "Hourly")]),
            Row(
              id: "weekly", title: "Weekly forecast", subtitle: "Next 7 days", icon: "calendar",
              actions: [.run(Address(fields: ["view": "weekly"]), title: "Weekly")]),
          ] : [],
        actions: [
          .copy("42"), .run(Address(action: "refresh"), title: "Refresh"),
          .agent("Explain this report"),
        ])
      try JSONEncoder().encode(view).write(to: demo.appending(path: "view.json"))
      try Data("import json,sys; json.load(sys.stdin); sys.stdout.write(open('view.json').read())".utf8)
        .write(to: demo.appending(path: "main.py"))
      await host.reload()
      model.navigator.input = "demo"
      await model.navigator.settled()
      _ = model.activateReturn()
      await model.navigator.settled()
    } else {
      if state == "extension-list" {
        try writeQuicklinks(in: model.agent.folder)
        model.store.load()
      }
      await host.reload()
      switch state {
      case "extension-list", "extension-quicklinks-empty":
        model.navigator.go(Address(id: "extension:links-search", link: true))
      default: model.navigator.input = "10 km in mi"
      }
      await model.navigator.settled()
    }
  }

  /// Use the real System manifest with recorded audio, preference and eject responses.
  private static func configureSystem(_ state: String, _ model: LauncherModel) async throws {
    let manifest = try official("system").folder.appending(path: "wicket.json")
    let fields = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
    let script = #"""
      request=$(cat)
      case "$request" in
      *'"event":"match"'*) cat root.json ;;
      *'"event":"action"'*) case "$request" in
        *'"action":"eject"'*) cat eject-result.json ;;
        esac ;;
      *) exit 1 ;;
      esac
      """#
    let folder = try extensionFolder(
      model.agent.folder, name: "system", script: script,
      fields: fields.merging(["command": ["/bin/sh", "main.sh"]]) { _, fixture in fixture })
    if state == "system-eject-result" {
      try FileManager.default.copyItem(
        at: fixtureURL("system/system-eject-result.json"), to: folder.appending(path: "eject-result.json"))
    } else {
      try FileManager.default.copyItem(
        at: fixtureURL("system/\(state).json"), to: folder.appending(path: "root.json"))
    }

    await model.extensions.reload()
    let nav = model.navigator
    switch state {
    case "system-audio-unmuted": nav.input = "unmute audio"
    case "system-audio-muted": nav.input = "mute audio"
    case "system-audio-unsupported": nav.input = "audio"
    case "system-hidden-hidden": nav.input = "hide hidden files"
    case "system-hidden-showing": nav.input = "show hidden files"
    case "system-eject-result": nav.input = "eject"
    default: break
    }
  }

  /// The official Calendar's manifest, in place of the linked extension, printing what its program prints
  /// for the Calendar fixtures, including an Agenda event spanning a clock change.
  private static func configureCalendar(_ state: String, _ scenario: Scenario) async throws {
    let model = scenario.model
    let fixture = state == "calendar-clock-change" ? "calendar-clock-change.json" : "calendar-week.json"
    try installCalendarFixture(
      CalendarWeek.recorded(fixture), in: model.agent.folder,
      minutes: state == "calendar-empty-day" ? 4 * 60 : 0)
    let address = Address(id: "extension:calendar", link: true)
    if state == "calendar-waiting" {
      let (dialog, answer) = AsyncStream<Void>.makeStream()
      model.extensions.permissions = Permissions(
        status: { _ in .askable }, request: { _ in for await _ in dialog {} })
      scenario.finishWork = {
        answer.finish()
        await model.navigator.settled()
      }
      await model.extensions.reload()
      scenario.controller?.show(orderFront: false, listen: false) { model.navigator.go(address) }
      return
    }
    let granted = state != "calendar-denied"
    model.extensions.permissions = Permissions(
      status: { _ in granted ? .granted : .denied }, request: { _ in })
    await model.extensions.reload()
    model.navigator.go(address)
    await model.navigator.settled()
    if state == "calendar-week" {
      model.navigator.changeField(
        .init(name: "view", value: "week", phase: .commit), turn: model.navigator.pageTurn)
      await model.navigator.settled()
    }
  }

  /// Opens the live call's detail, once the panel shows the agenda.
  private static func openCalendarDetail(_ model: LauncherModel) async throws {
    for _ in 0..<3 where model.navigator.selected?.row.title != "Design review" { model.navigator.move(1) }
    try #require(model.navigator.selected?.row.title == "Design review")
    model.navigator.toggleActions()
    model.navigator.move(1)
    try #require(model.navigator.selected?.row.title == "Show details")
    try #require(model.activateReturn())
    await model.navigator.settled()
  }

  private static func configureShell(
    _ state: String, _ model: LauncherModel, controller: PaletteController
  ) async throws {
    let data = try Data(contentsOf: fixtureURL("capture-shell.json"))
    let views = try JSONDecoder().decode([String: ProviderView].self, from: data)
    let command = try #require(
      views[state == "shell-root" || state == "shell-actions" ? "shell-output" : state]?.title)
    if let view = views[state] {
      let wire = String(decoding: try JSONEncoder().encode(view), as: UTF8.self)
      let official = officialExtensions.appending(path: "shell")
      var manifest = try #require(
        JSONSerialization.jsonObject(with: Data(contentsOf: official.appending(path: "wicket.json")))
          as? [String: Any])
      manifest["keyword"] = NSNull()
      manifest["command"] = ["/bin/sh", "main.sh", official.appending(path: "main").path]
      let script = """
        request=$(cat)
        case "$request" in
          *'"event":"action"'*) cat <<'PAGE'
        \(wire)
        PAGE
            ;;
          *) printf '%s' "$request" | "$1" ;;
        esac
        """
      _ = try extensionFolder(model.agent.folder, name: "shell", script: script, fields: manifest)
    }
    model.store.update { $0.extensions["shell"] = .object("runIn", .string("wicket")) }
    await model.extensions.reload()
    controller.show(orderFront: false, listen: false)
    let navigator = model.navigator
    navigator.input = "> " + command
    await navigator.settled()
    try #require(navigator.selected?.row.title == command)
    if state == "shell-actions" {
      navigator.toggleActions()
    } else if views[state] != nil {
      navigator.run()
      await navigator.settled()
      try #require(navigator.viewTitle == command && navigator.page != nil)
    }
  }

  /// A command with two declared fields (three in `fields-three`), as the root row with its slots
  /// and as the open command: filled, empty, and with a long input pushing the slots to the end.
  private static func configureFields(_ state: String, _ model: LauncherModel) async throws {
    let folder = model.agent.folder.appending(path: "extensions/caffeinate")
    // In place of the linked official one.
    try? FileManager.default.removeItem(at: folder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: [
      "contract": 3, "name": "Caffeinate", "command": ["/usr/bin/python3", "main.py"],
      "icon": "cup.and.saucer",
      "fields": [
        ["name": "hours", "type": "number", "description": "Hours", "placeholder": "hours"],
        ["name": "minutes", "type": "number", "description": "Minutes"],
      ]
        + (state == "fields-three"
          ? [["name": "seconds", "type": "number", "description": "Seconds"]] : [])
        ,
    ]).write(to: folder.appending(path: "wicket.json"))
    let code = """
      import json,sys; a=json.load(sys.stdin)['fields']
      print(json.dumps({'items':[{'id':'awake','title':'Awake for %s h %s min' % (a.get('hours','0'), a.get('minutes','0')),'actions':[]}]}))
      """
    try Data(code.utf8).write(to: folder.appending(path: "main.py"))
    await model.extensions.reload()
    model.navigator.input = "caff"
    await model.navigator.settled()
    if state == "fields-filled" || state == "fields-command" {
      model.navigator.setField("hours", to: "12")
      model.navigator.setField("minutes", to: "30")
    }
    if ["fields-command", "fields-open", "fields-long"].contains(state) {
      _ = model.activateReturn()
      await model.navigator.settled()
    }
    if state == "fields-long" {
      model.navigator.input = "a long note about why the build server should stay awake through the night"
      await model.navigator.settled()
    }
  }

  private static func setupPanel(
    _ state: String, folder: URL, appearance: NSAppearance?
  ) async throws -> Scenario {
    let config = folder.appending(path: "config")
    let model = setupModel(in: config)
    let index = folder.appending(path: "extensions.json")
    let entries = try FileManager.default.contentsOfDirectory(
      at: officialExtensions, includingPropertiesForKeys: nil)
    try writeCatalog(entries, to: index, featured: featuredExtensions)
    model.settingsCommand.catalog = try Catalog(folder: config, index: index)
    let panel = CapturePanel()
    panel.appearance = appearance
    let controller = PaletteController(model: model, drawsGlass: false, panel: panel)
    let surface = RecordingSurface(wrapping: controller)
    let nav = model.navigator
    nav.surface = surface
    let scenario = Scenario(
      model: model, controller: controller, view: panel.contentView!, folder: folder)
    scenario.keep.append(surface)
    controller.showOnLaunch(nil, orderFront: false)
    if state != "setup-root" {
      nav.run()
      try #require(await eventually { model.store.signIn[.claude] == .signedIn })
    }
    if state == "setup-agent-not-installed" {
      nav.changeField(.init(name: "agent", value: "codex", phase: .commit), turn: nav.pageTurn)
    }
    if state == "setup-extensions" {
      nav.select(try #require(nav.results.first { $0.row.id == "#field:setting-calendar" }).id)
    }
    return scenario
  }

  private static func settingsPanel(
    _ state: String, folder: URL, appearance: NSAppearance?, draw: Bool
  ) async throws -> Scenario {
    try ExtensionHost.installFiles(in: folder)
    let runs = AgentHistory(url: folder.appending(path: "agent-history.json"))
    let clipboard =
      state == "settings-clipboard"
      ? ClipboardHistory(
        url: folder.appending(path: "private/clipboard-history.json"), pasteboard: FakePasteboard(),
        interval: nil) : nil
    clipboard?.capture("First saved clip")
    clipboard?.capture("Second saved clip")
    let catalogPage = state.hasPrefix("settings-catalog")
    let restoring = state.hasPrefix("settings-extension-restore")
    let extensionLists =
      catalogPage || restoring || ["settings-extensions", "settings-extension-weather"].contains(state)
    let isACPState = state.hasPrefix("settings-agent-acp")
    let selectedAgent: AgentID =
      state == "settings-agent-acp-pi"
      ? .pi
      : isACPState
        ? .opencode
        : ["settings-agent-codex", "settings-agent-not-installed"].contains(state) ? .codex : .claude
    if !extensionLists { linkOfficialExtensions(into: folder) }
    let model = LauncherModel(
      clipboard: clipboard, agentHistory: runs,
      history: UsageHistory(url: folder.appending(path: "usage.json")), folder: folder)
    let (probeGate, releaseProbe) = AsyncStream.makeStream(of: Void.self)
    if state.hasPrefix("settings-agent") {
      runs.save(
        .init(
          id: "launch", agent: .claude, session: nil, used: Date(), source: nil,
          turns: [.init(question: "How is the launch going?", answer: launchAnswer)]))
      if state == "settings-agent-acp-options" || state == "settings-agent-acp-pi" {
        // Five models make a menu; Thinking's and Mode's few choices stay tabs.
        let models = [
          ("opus", "Claude Opus 5.5"), ("sonnet", "Claude Sonnet 5.5"), ("sol", "GPT-6.2 Sol"),
          ("neon", "Gemini 4 Neon"), ("qwen", "Local Qwen"),
        ]
        var options = [
          AgentConfigOption(
            id: "model", name: "Model", category: "model", currentValue: "opus",
            choices: models.map { .init(value: $0, name: $1) }),
          AgentConfigOption(
            id: "thought_level", name: "Thinking", category: "thought_level", currentValue: "medium",
            choices: [
              .init(value: "low", name: "Low"), .init(value: "medium", name: "Medium"),
              .init(value: "high", name: "High"),
            ]),
        ]
        if state == "settings-agent-acp-options" {
          options.append(
            AgentConfigOption(
              id: "mode", name: "Mode", category: "mode", currentValue: "ask",
              choices: [
                .init(value: "ask", name: "Ask", description: "Asks before edits and commands."),
                .init(value: "auto", name: "Auto", description: "Approves edits automatically."),
              ]))
        }
        try AgentDiscovery.save(AgentCatalog(configOptions: options), agent: selectedAgent, in: folder)
      } else if !isACPState {
        try AgentDiscovery.save(AgentCatalog(models: listed(selectedAgent)), agent: selectedAgent, in: folder)
      }
      model.store.agentInstalled = { state != "settings-agent-not-installed" && $0 == selectedAgent }
      model.store.discover = { _ in AgentCatalog() }
      model.store.checkSignIn = { isACPState ? .notChecked : ($0 == .claude ? .signedOut : .unknown) }
      // Opening Settings asks an ACP agent without saved options for them: drawn while that runs.
      model.store.probeACP = { _, _ in
        for await _ in probeGate {}
        return (AgentCatalog(), .signedIn)
      }
    }
    model.settingsCommand.microphoneStatus = { state == "settings-voice-returned" ? .denied : .authorized }
    model.settingsCommand.loginStatus = { .enabled }
    model.settingsCommand.automaticChecks = { true }
    model.settingsCommand.version = "0.10.0"
    var initial = Configuration()
    initial.voice.listenOnOpen = false
    let installGate = state == "settings-catalog-installing" ? DispatchSemaphore(value: 0) : nil
    if extensionLists {
      let entries = try FileManager.default.contentsOfDirectory(
        at: officialExtensions, includingPropertiesForKeys: nil)
      let index = folder.appending(path: "extensions.json")
      try writeCatalog(entries, to: index, featured: featuredExtensions)
      var catalog = try Catalog(folder: folder, index: index)
      try await catalog.install("calculator")
      if !catalogPage {
        try await catalog.install("weather")
      }
      if restoring || state == "settings-extensions" {
        let id = restoring ? "weather" : "calculator"
        let source = folder.appending(path: "extensions/\(id)/main.swift")
        try (Data(contentsOf: source) + Data("\n// Local edit\n".utf8)).write(to: source)
        try Catalog.mutate(in: folder) { lock in
          let install = try #require(lock.installs[id])
          lock.installs[id] = .init(version: "0.0.0", files: install.files)
        }
      }
      if state == "settings-extensions" {
        initial.providers.append(.init("extension:weather", enabled: false))
      }
      if let installGate { catalog.willPlace = { _ = installGate.wait(timeout: .now() + 30) } }
      model.settingsCommand.catalog = catalog
    }
    if state.hasPrefix("settings-agent") {
      initial.agent.agent = selectedAgent
      if !isACPState {
        initial.agent.model = selectedAgent == .claude ? "opus" : "sol"
        initial.agent.effort = "high"
      }
    }
    initial.textSize = state == "settings-general-larger" ? .larger : .medium
    if state == "settings-appearance" {
      initial.appearance = appearance?.name == .darkAqua ? .dark : .light
    }
    initial.hotkeys = [
      .init(keys: try Shortcut("ctrl+option+left"), target: .init(target: "extension:window", item: "left")),
      .init(
        keys: try Shortcut("ctrl+option+right"), target: .init(target: "extension:window", item: "right")),
    ]
    initial.extensions["window"] = .object([
      "gap": .string("8"), "moves": .array([.object(codingMove.mapValues(JSONValue.string))]),
    ])
    if state == "settings-extension-off" {
      initial.providers.append(.init("extension:window", enabled: false))
    }
    if state == "settings-aliases" {
      initial.aliases = [
        "ag": "wicket://calendar", "cb": "wicket://clipboard", "lh": "wicket://window?item=left",
      ]
    }
    if state.hasPrefix("settings-quicklinks") {
      let bookmarks = [
        ["id": "wicket", "title": "Wicket Docs", "url": "https://wicket.app/docs", "keyword": "wd"],
        ["id": "swift", "title": "Swift", "url": "https://swift.org"],
      ]
      let youtube = [
        "id": "youtube", "title": "YouTube", "url": "https://youtube.com/results?search_query={query}",
        "keyword": "yt",
      ]
      initial.extensions["links-search"] = .object([
        "links": .array(bookmarks.map { .object($0.mapValues(JSONValue.string)) }),
        "searches": .array([.object(youtube.mapValues(JSONValue.string))]),
      ])
      initial.hotkeys.append(
        .init(
          keys: try Shortcut("ctrl+option+w"),
          target: HotkeyTarget(target: "extension:links-search", item: "wicket", entryList: "links")))
    }
    try initial.save(at: model.store.url)
    model.store.load()
    if state == "settings-extension-broken" {
      let local = try extensionFolder(folder, name: "site-status")
      let manifest = """
        {"name":"Site Status","contract":3,"command":[]}
        """
      try Data(manifest.utf8).write(to: local.appending(path: "wicket.json"))
    }
    await model.extensions.reload()
    if state == "settings-config-broken" {
      try Data("{".utf8).write(to: model.store.url, options: .atomic)
      model.store.load()
    }
    var controller: PaletteController?
    if draw || state == "settings-voice-returned" || state == "settings-general-recording" {
      let panel = CapturePanel()
      panel.appearance = appearance
      let drawing = PaletteController(
        model: model, drawsGlass: false, panel: panel, transcriber: { FakeTranscriber() },
        openURL: { _ in true })
      drawing.show(orderFront: false, listen: false)
      controller = drawing
    }
    let navigator = model.navigator
    let section =
      switch state {
      case "settings-general", "settings-general-larger", "settings-general-recording",
        "settings-general-filter", "settings-hotkey-conflict":
        "general"
      case "settings-aliases": "aliases"
      case "settings-voice", "settings-voice-returned": "voice"
      case "settings-agent", "settings-agent-codex", "settings-agent-not-installed", "settings-agent-acp",
        "settings-agent-acp-options", "settings-agent-acp-pi", "settings-agent-history",
        "settings-agent-confirm", "settings-agent-filter-back":
        "agent"
      case "settings-appearance": "appearance"
      case "settings-extensions", "settings-extensions-filter", "settings-extensions-back": "extensions"
      case _ where catalogPage: "extensions"
      case "settings-extension-broken": "extensions/site-status"
      case "settings-extension-weather", "settings-extension-trash",
        "settings-extension-restore", "settings-extension-restore-confirm":
        "extensions/weather"
      case "settings-clipboard": "extensions/clipboard"
      case _ where state.hasPrefix("settings-quicklinks"): "extensions/links-search"
      case "settings-window-add", "settings-window-invalid": "window/moves"
      case "settings-extension-window", "settings-extension-off", "settings-text-editing",
        "settings-text-invalid":
        "extensions/window"
      default: ""
      }
    if state == "settings-hotkey-conflict" {
      model.store.hotkeyProblem = "⌃K is in use. ⌥Space still opens Wicket."
    }
    if !state.hasPrefix("settings-launcher-") { navigator.go(SettingsCommand.address(section)) }
    switch state {
    case _ where catalogPage:
      navigator.runRow(try #require(navigator.results.first { $0.row.id == "extension-catalog" }))
      if state != "settings-catalog" {
        navigator.runRow(try #require(navigator.results.first { $0.row.id == "system" }))
        if installGate != nil { navigator.run() }
      }
    case "settings-launcher-alias-actions", "settings-launcher-alias-form", "settings-launcher-alias-result":
      navigator.input = "Calendar"
      await navigator.settled()
      navigator.toggleActions()
      let alias = try #require(navigator.results.first { $0.row.title == "Set Alias…" })
      navigator.select(alias.id)
      if state != "settings-launcher-alias-actions" {
        navigator.run()
        if state == "settings-launcher-alias-result" {
          navigator.editPageText("alias", to: "ag", turn: navigator.pageTurn)
          navigator.run()
          navigator.input = "ag Weekly Sync"
          await navigator.settled()
        }
      }
    case "settings-launcher-extensions":
      navigator.input = "extensions"
      await navigator.settled()
    case "settings-launcher-match", "settings-launcher-landing":
      navigator.input = "opacity"
      await navigator.settled()
      if state == "settings-launcher-landing" { navigator.run() }
    case "settings-extension-trash":
      let trash = try #require(navigator.results.first { $0.row.id == "#row:trash" })
      navigator.select(trash.id)
      navigator.run()
    case "settings-extension-restore", "settings-extension-restore-confirm":
      let restore = try #require(navigator.results.first { $0.row.id == "#row:restore-original" })
      navigator.select(restore.id)
      if state == "settings-extension-restore-confirm" { navigator.run() }
    case "settings-quicklinks-add", "settings-quicklinks-draft-reopened", "settings-quicklinks-search",
      "settings-quicklinks-bookmark-invalid", "settings-quicklinks-search-invalid", "settings-window-add",
      "settings-window-invalid":
      let title =
        switch state {
        case "settings-quicklinks-add", "settings-quicklinks-draft-reopened",
          "settings-quicklinks-bookmark-invalid":
          "Add Bookmark"
        case "settings-quicklinks-search", "settings-quicklinks-search-invalid": "Add Site Search"
        default: "Add Window Move"
        }
      let add = try #require(navigator.results.first { $0.row.title == title })
      navigator.select(add.id)
      navigator.run()
      if state == "settings-quicklinks-draft-reopened" {
        let turn = navigator.pageTurn
        navigator.editPageText("setting-title", to: "Team Handbook", turn: turn)
        if let controller {
          controller.hide()
          controller.renderer.onText?("setting-title", .blur, turn)
          controller.show(orderFront: false, listen: false)
        } else {
          navigator.dismiss()
          model.reopen()
          navigator.refreshOnReopen()
        }
      } else if state == "settings-window-invalid" {
        let turn = navigator.pageTurn
        navigator.editPageText("setting-title", to: "Coding", turn: turn)
        navigator.focusPageText("setting-width", turn: turn)
        navigator.editPageText("setting-width", to: "5", turn: turn)
        navigator.run()
      } else if state.hasSuffix("-invalid") {
        let turn = navigator.pageTurn
        for (name, value) in [
          ("setting-title", "Team"), ("setting-url", "example.com"), ("setting-keyword", "team"),
        ] {
          navigator.focusPageText(name, turn: turn)
          navigator.editPageText(name, to: value, turn: turn)
        }
        navigator.run()
      }
    case "settings-quicklinks-edit":
      let bookmark = try #require(navigator.results.first { $0.row.title == "Wicket Docs" })
      navigator.select(bookmark.id)
      navigator.run()
    case "settings-general-filter":
      navigator.input = "launch at login"
    case "settings-agent-search-landing":
      navigator.input = "clear history"
      navigator.run()
      await model.store.discovery?.value
    case "settings-voice":
      navigator.select(navigator.results.first { $0.row.title == "Listen when Wicket opens" }?.id)
    case "settings-voice-returned":
      let controller = try #require(controller)
      let microphone = try #require(navigator.results.first { $0.row.id == "#row:microphone-settings" })
      let turn = navigator.pageTurn
      navigator.runRow(microphone)
      #expect(!controller.isShown)
      model.settingsCommand.microphoneStatus = { .authorized }
      controller.applicationBecameActive()
      #expect(navigator.pageTurn == turn && navigator.selection == microphone.id)
    case "settings-agent", "settings-agent-codex", "settings-agent-not-installed":
      await model.store.discovery?.value
      navigator.select(try #require(navigator.results.first { $0.row.id == "#row:cli-sign-in" }).id)
    case "settings-agent-acp":
      for check in model.store.signInChecks.values { await check.value }
    case "settings-agent-acp-options", "settings-agent-acp-pi":
      for check in model.store.signInChecks.values { await check.value }
      navigator.select(try #require(navigator.results.first { $0.row.id == "#field:option.model" }).id)
    case "settings-agent-history", "settings-agent-confirm":
      await model.store.discovery?.value
      let clear = try #require(navigator.results.first { $0.row.title == "Clear History…" })
      if state == "settings-agent-confirm" {
        navigator.runRow(clear)
      } else {
        navigator.select(clear.id)
      }
    case "settings-agent-filter-back":
      await model.store.discovery?.value
      let clear = try #require(navigator.results.first { $0.row.title == "Clear History…" })
      let turn = navigator.pageTurn
      navigator.select(clear.id)
      if let renderer = controller?.renderer {
        #expect(await eventually { (renderer.positions[turn] ?? 0) > 0 })
      }
      navigator.input = "model"
      navigator.run()
      #expect(navigator.selectedTarget == "#field:model")
      #expect(navigator.escape() && navigator.escape())
      #expect(navigator.pageTurn == turn && navigator.selection == clear.id)
    case "settings-root-search": navigator.input = "opacity"
    case "settings-extensions":
      navigator.select(try #require(navigator.results.first { $0.row.id == "extension:weather" }).id)
    case "settings-extensions-filter": navigator.input = "window"
    case "settings-extensions-back":
      let weather = try #require(navigator.results.first { $0.row.title == "Weather" })
      let turn = navigator.pageTurn
      navigator.select(weather.id)
      if let renderer = controller?.renderer {
        #expect(await eventually { (renderer.positions["list:" + turn] ?? 0) > 0 })
      }
      navigator.run()
      #expect(navigator.viewTitle == "Extensions › Weather" && navigator.escape())
      #expect(navigator.pageTurn == turn && navigator.selection == weather.id)
    case "settings-general-recording":
      let row = try #require(navigator.results.first { $0.row.title == "Open Wicket" })
      navigator.runRow(row)
      #expect(controller?.recorder.isRecording == true)
    case "settings-general", "settings-general-larger":
      navigator.select(navigator.results.first { $0.row.title == "Launch at Login" }?.id)
    case "settings-appearance":
      navigator.select(navigator.results.first { $0.row.title == "Opacity" }?.id)
      let turn = navigator.pageTurn
      navigator.changeField(.init(name: "opacity", value: "0.2", phase: .preview), turn: turn)
      navigator.changeField(.init(name: "opacity", value: "0.4", phase: .preview), turn: turn)
      navigator.changeField(.init(name: "opacity", value: "0.4", phase: .commit), turn: turn)
    case "settings-extension-off":
      navigator.select(navigator.results.first { $0.row.id == "#field:enabled" }?.id)
    case "settings-text-editing", "settings-text-invalid":
      let field = try #require(navigator.page?.textFields.first)
      let turn = navigator.pageTurn
      navigator.focusPageText(field.name, turn: turn)
      if state == "settings-text-invalid" {
        navigator.editPageText(field.name, to: "250", turn: turn)
        navigator.run()
      }
    default: break
    }
    let scenario = Scenario(
      model: model, controller: controller, view: controller?.panel.contentView ?? NSView(),
      folder: folder
    )
    if isACPState {
      scenario.finishWork = {
        releaseProbe.finish()
        await model.store.discovery?.value
      }
    }
    if let installGate {
      scenario.finishWork = {
        installGate.signal()
        #expect(
          await eventually(within: .seconds(5)) {
            navigator.selected?.row.title == "Open in Extensions"
          })
      }
    }
    return scenario
  }

}

/// Draws the view offscreen using the same native hierarchy as the panel.
@MainActor private func render(_ view: NSView, to url: URL) throws {
  view.layoutSubtreeIfNeeded()
  guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
    throw ExtensionFailure("No render target")
  }
  view.cacheDisplay(in: view.bounds, to: bitmap)
  guard let data = bitmap.representation(using: .png, properties: [:]) else {
    throw ExtensionFailure("Could not encode the render as PNG")
  }
  try data.write(to: url)
}

/// The capture is read over a mid grey, a neutral desktop behind the glass: its backing is translucent, and
/// text recognition missed short words over pure black or white.
private func recognizedText(in url: URL, expecting expected: [String]) async throws -> String {
  guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
    let context = CGContext(
      data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
  else { throw ExtensionFailure("Unreadable capture") }
  let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
  context.setFillColor(CGColor(gray: 0.5, alpha: 1))
  context.fill(rect)
  context.draw(image, in: rect)
  guard let flat = context.makeImage() else { throw ExtensionFailure("Unreadable capture") }
  var results: [String] = []
  for level in [RecognizeTextRequest.RecognitionLevel.accurate, .fast] {
    var request = RecognizeTextRequest()
    request.recognitionLevel = level
    // Full capture runs have stalled in Vision's accelerated recognizer.
    for (stage, devices) in request.supportedComputeStageDevices {
      if let cpu = devices.first(where: { if case .cpu = $0 { true } else { false } }) {
        request.setComputeDevice(cpu, for: stage)
      }
    }
    let text = try await request.perform(on: flat)
    results += text.compactMap { $0.topCandidates(1).first?.string }
    let joined = results.joined(separator: "\n")
    if expected.allSatisfy({ joined.localizedCaseInsensitiveContains($0) }) { return joined }
  }
  return results.joined(separator: "\n")
}

@MainActor
@Test(
  .enabled(if: captureDirectory != nil, "Set WICKET_CAPTURE_DIR to draw the panels offscreen"),
  .serialized,
  arguments: states.filter { captureStates?.contains($0) ?? true })
func panelCapture(_ state: String) async throws {
  let directory = URL(fileURLWithPath: try #require(captureDirectory))
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  for dark in [false, true] {
    let scenario = try await Scenario.make(state, dark: dark, folder: "\(state)-\(dark)")
    let target = directory.appending(path: "\(state)-\(dark ? "dark" : "light").png")
    try await Task.sleep(for: .milliseconds(250))
    // What the panel draws is what the screens committed last: no change to them went undrawn.
    if let controller = scenario.controller {
      #expect(
        controller.presentation == scenario.model.navigator.presentation, "\(state) drew a stale screen")
    }
    try render(scenario.view, to: target)
    if ["weather-page", "weather-default", "calendar-week"].contains(state) {
      let renderer = try #require(scenario.controller?.renderer)
      // Measure before the renderer's cap, which would hide overflowing content.
      let measured = renderer.contentHeight
      #expect(
        measured > 0 && measured.rounded(.up) <= renderer.cap,
        "\(state) content is \(measured) points high; the panel allows \(renderer.cap).")
    }
    let expected = expectedText(state)
    let text = try await recognizedText(in: target, expecting: expected)
    let missing = expected.filter { !text.localizedCaseInsensitiveContains($0) }
    #expect(missing.isEmpty, "\(target.lastPathComponent) is missing \(missing). Recognized text: \(text)")
    if state.hasPrefix("permission-command") {
      #expect(!text.localizedCaseInsensitiveContains("Ask a follow-up"))
      if state != "permission-command-details" {
        #expect(!text.localizedCaseInsensitiveContains("regularMarketPrice"))
        #expect(text.lowercased().components(separatedBy: "curl").count == 2)
      }
    }
    #expect(!text.isEmpty, "\(target.lastPathComponent) is blank")
    await scenario.finish()
  }
}

@MainActor @Test func panelDrawsArrivingPagesAndSplitListsWithTheirOwnContent() async throws {
  _ = NSApplication.shared
  let folder = try scratch()
  defer { try? FileManager.default.removeItem(at: folder) }
  _ = try extensionFolder(
    folder, name: "report",
    script: #"""
      case "$(cat)" in
        *'"action":"stop"'*) cat <<'JSON'
      {"items":[
        {"id":"log","title":"Log","detail":"Finished","actions":[{"type":"run","action":"report"}]}
      ]}
      JSON
          ;;
        *)
          printf '%s' '{"body":"## Report\n<row item=\"stop\"/>","items":[{"id":"stop","title":"Stop","actions":[{"type":"run","action":"stop"}]}]}'
          ;;
      esac
      """#)
  let model = LauncherModel.testing(in: folder)
  model.extensions.onCatalogChange = nil
  await model.extensions.reload()
  let panel = CapturePanel()
  let controller = PaletteController(model: model, drawsGlass: false, panel: panel)
  let view = try #require(panel.contentView)
  let surface = RecordingSurface(wrapping: controller)
  model.navigator.surface = surface
  surface.onDraw = { view.layoutSubtreeIfNeeded() }
  controller.show(orderFront: false, listen: false)
  model.navigator.arrivalDeadline = .seconds(30)
  let navigator = model.navigator

  try await finishTurn(
    model, "Show the report", "## Ready\n[Open report](wicket://report)")
  view.layoutSubtreeIfNeeded()
  try #require(surface.presentation.agent != nil)

  // The answer stays on screen until the arriving page is ready to replace it in one layout.
  let link = try #require(controller.renderer.document.blocks.flatMap(\.inlineLinks).first)
  let prose = ProseTextView()
  prose.open = controller.renderer.open
  prose.clicked(onLink: link, at: 0)
  try #require(surface.presentation.agent != nil)
  await navigator.settled()
  try #require(
    surface.presentation.agent == nil
      && surface.presentation.page?.blocks.contains(.heading(2, "Report")) == true)

  let reportRevision = try #require(surface.presentation.page?.targetRevision)
  try #require(navigator.clickTarget("stop", revision: reportRevision))
  await navigator.settled()
  try #require(surface.presentation.preview != nil)
  navigator.move(1)
  let preview = try #require(surface.presentation.preview)
  #expect(preview.page.blocks == [.paragraph("Finished")])
  #expect(controller.renderer.renderedTurn == preview.turn)
  #expect(controller.renderer.width == PaletteLayout.splitDetail)
  #expect(controller.renderer.document.blocks.map(\.renderedText) == ["Finished"])

  try #require(model.activateReturn())
  await navigator.settled()
  try #require(
    surface.presentation.preview == nil
      && surface.presentation.page?.blocks.contains(.heading(2, "Report")) == true)
  #expect(controller.renderer.width == PaletteLayout.pageWidth)
  await controller.finish()
}

@MainActor @Test func agentCommandConfirmationFitsTheCardAndReplacesThePlaceholder() async throws {
  let scenario = try await Scenario.make("permission-command", dark: false, drawsGlass: true)
  let controller = try #require(scenario.controller)
  let page = try #require(controller.presentation.page)
  let content = try #require(page.confirmation)
  #expect(content.body.hasPrefix("curl -s"))
  #expect(content.consequence == nil)
  for size in Configuration.TextSize.allCases {
    scenario.model.store.update { $0.textSize = size }
    #expect(controller.renderer.textSize == size)
    #expect(controller.renderer.document == page)
    #expect(controller.renderer.contentHeight <= controller.renderer.cap)
  }
  #expect(controller.panel.field?.placeholderString == "Waiting for permission…")
  scenario.model.navigator.decide(false)
  try #require(await eventually { !controller.presentation.permissionPending })
  scenario.view.layoutSubtreeIfNeeded()
  #expect(controller.panel.field?.placeholderString == "Ask a follow-up…")
  await scenario.finish()
}

@MainActor @Test(arguments: [false, true])
func headlineContextUsesTheMatchingSystemLabelInGlass(dark: Bool) async throws {
  let scenario = try await Scenario.make("prose-headline", dark: dark, drawsGlass: true)
  let panel = try #require(scenario.controller?.panel)
  try #require(panel.effectiveAppearance.allowsVibrancy)
  scenario.view.layoutSubtreeIfNeeded()

  func prose(in view: NSView) -> ProseTextView? {
    (view as? ProseTextView) ?? view.subviews.lazy.compactMap { prose(in: $0) }.first
  }
  let view = try #require(prose(in: scenario.view))
  let range = (view.string as NSString).range(of: "closed at 6,712 on Friday")
  try #require(range.location != NSNotFound)
  let color = try #require(
    view.textStorage?.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor)
  #expect(color == .secondaryLabelColor && view.isSelectable)
  #expect(!view.effectiveAppearance.allowsVibrancy)
  let scheme = view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
  #expect(scheme == (dark ? .darkAqua : .aqua))
  await scenario.finish()
}

/// Always runs. Sets every state up the way the capture does, without drawing, so the capture
/// code does not rot between the owner's occasional runs.
@MainActor @Test(arguments: states)
func scenariosSetUpTheirState(_ state: String) async throws {
  let scenario = try await Scenario.make(state, dark: false)
  let model = scenario.model
  switch state {
  case "emoji-browse", "emoji-search":
    let nav = model.navigator
    #expect(nav.command?.id == "extension:emoji")
    #expect(nav.selected != nil && nav.selected == nav.results.first)
    if state == "emoji-browse" {
      #expect(nav.selected?.row.section == "Recent")
    } else {
      #expect(nav.selected?.row.title.localizedCaseInsensitiveContains("heart") == true)
    }
  case "setup-root":
    #expect(!model.navigator.presentation.hidesSearch && model.navigator.visibleCommand == nil)
    #expect(model.navigator.selected?.row.title == "Set up Wicket")
  case _ where setupText[state] != nil:
    let nav = model.navigator
    #expect(nav.viewTitle == "Setup" && !nav.presentation.hidesSearch)
    #expect(
      nav.results.filter { $0.row.id.hasPrefix("#field:setting-") }.prefix(4).map(\.row.title)
        == ["Calculator", "Convert", "Quicklinks", "Caffeinate"])
    if state == "setup-agent-not-installed" {
      #expect(
        nav.page?.fields["agent"]?.definition.description == "Not installed — install Codex (codex).")
    }
    if state == "setup-extensions" { #expect(nav.selectedTarget == "#field:setting-calendar") }
  case "arrival-root-held":
    #expect(
      model.navigator.command == nil && model.navigator.sizedRows == 8
        && model.navigator.returnPlan() != .wait)
  case "arrival-running", "asking-running-back", "arrival-typed", "arrival-dictated":
    #expect(
      model.navigator.command?.id == "extension:slow" && model.navigator.command?.busy == true
        && !model.agent.active)
    #expect(
      model.navigator.input
        == ["arrival-typed": "fin", "arrival-dictated": "Finished yet?"][state, default: ""])
  case "arrival-page-ready":
    #expect(
      model.navigator.page?.blocks.contains(.heading(2, "Weekly report")) == true
        && model.navigator.results.count == 1)
  case "arrival-back-held", "conversation-back-command":
    #expect(
      model.navigator.command?.id == "extension:notes"
        && model.navigator.results.map(\.row.title) == ["Groceries", "Ideas"])
    #expect(!model.agent.active)
  case "extension-actions":
    #expect(
      model.navigator.actionsTitle == "Weekly report"
        && model.navigator.results.map(\.row.title) == ["Copy", "Refresh"])
  case "answer-actions": #expect(model.navigator.actionsTitle == "Swift Testing" && model.agent.active)
  case "extension-nested-detail":
    #expect(model.navigator.inDetail && model.navigator.page?.blocks.first == .heading(2, "Known issues"))
  case "extension-copy-actions":
    #expect(
      model.navigator.actionsTitle == "Known issues"
        && model.navigator.results.map(\.row.title) == ["Copy", "Show details"])
  case "extension-actions-back", "answer-actions-back":
    #expect(model.navigator.actionsTitle == nil && model.navigator.selectedTarget == "#0")
  case "asking-running-command":
    #expect(
      model.agent.active && model.navigator.returnsOnEscape && model.navigator.askingAbout == "Slow list")
  case "history-back":
    #expect(
      model.navigator.command?.id == "history" && !model.agent.active && model.navigator.results.count == 2)
  case "hotkey-command-error":
    #expect(
      model.navigator.command?.id == "extension:mover"
        && model.navigator.command?.problem?.contains("REPAIR") == true)
  case "hotkey-binding":
    #expect(
      model.navigator.results.filter { $0.row.title.lowercased() == "left half" }.map(\.provider) == [
        "extension:window"
      ])
    #expect(model.navigator.results.compactMap { model.navigator.hotkey(of: $0) }.count == 2)
  case "settings-quicklinks-add", "settings-quicklinks-edit", "settings-quicklinks-search",
    "settings-window-add", "settings-window-invalid":
    #expect(model.navigator.presentation.hidesSearch)
    #expect(model.navigator.viewActions.first?.title == "Save")
  case "settings-quicklinks-draft-reopened":
    let shown = model.navigator.presentation
    #expect(shown.hidesSearch && shown.focusedPageField == "setting-title" && shown.returnLabel == "Save")
    #expect(shown.page?.fields["setting-title"]?.text == "Team Handbook")
    #expect(model.configuration.extensions["links-search"]?["links"].array.count == 2)
  case "settings-quicklinks-bookmark-invalid", "settings-quicklinks-search-invalid":
    #expect(model.navigator.presentation.hidesSearch)
    #expect(model.navigator.viewActions.first?.title == "Save")
    #expect(model.navigator.focusedPageField == "setting-url")
    #expect(model.problem != nil)
  case "settings-window-move-form":
    #expect(model.navigator.presentation.hidesSearch)
    #expect(
      model.navigator.page?.fields["width"]?.definition.suggestions?.map(\.value)
        == ["25", "33.33", "50", "66.67", "75", "100"])
  case "extension-grouped-card":
    #expect(model.navigator.page?.fields.count == 2)
    #expect(model.navigator.results.contains { $0.row.title == "Diagnostics" })
  case "settings-text-editing":
    let field = try #require(model.navigator.page?.textFields.first)
    #expect(field.value == "8" && model.navigator.focusedPageField == field.name)
  case "settings-voice":
    #expect(model.navigator.viewTitle == "Voice")
    #expect(model.navigator.page?.fields["listenOnOpen"]?.value == "false")
  case "settings-agent", "settings-agent-codex", "settings-agent-not-installed":
    #expect(model.navigator.viewTitle == "Agent")
    #expect(model.navigator.selectedTarget == "#row:cli-sign-in")
    #expect(model.navigator.presentation.returnLabel == "Copy Sign-in Command")
    #expect(model.navigator.page?.fields["speed"]?.value == "off")
    #expect(model.navigator.page?.fields["answerRetention"]?.label == "Return to search after")
    let mode = try #require(model.navigator.page?.fields["mode"])
    #expect(mode.label == "Permissions" && mode.value == (state == "settings-agent" ? "auto" : "agent"))
  case "settings-agent-acp":
    #expect(model.navigator.viewTitle == "Agent")
    #expect(model.store.discoveryStatus[.opencode] == "Loading settings…")
    #expect(!model.navigator.results.contains { $0.row.id.hasPrefix("#field:option.") })
  case "settings-agent-acp-options":
    #expect(model.navigator.viewTitle == "Agent")
    #expect(model.navigator.selectedTarget == "#field:option.model")
    #expect(model.store.discovery == nil, "fresh options are not asked again")
    let fields = model.navigator.page?.fields
    #expect(
      fields?["option.model"]?.value == "opus" && fields?["option.model"]?.definition.options?.count == 5)
    #expect(fields?["option.thought_level"]?.value == "medium" && fields?["option.mode"]?.value == "ask")
  case "settings-agent-history":
    #expect(model.navigator.selected?.row.title == "Clear History…")
  case "settings-agent-confirm":
    #expect(model.navigator.page?.confirmation?.destructive == true)
    #expect(model.agentHistory?.runs.count == 1)
    #expect(model.navigator.selectedTarget == ConfirmationContent.target(false))
  case "settings-launcher-extensions":
    #expect(model.navigator.command == nil && model.navigator.selected?.row.title == "Extensions")
  case "settings-launcher-match":
    #expect(model.navigator.command == nil && model.navigator.selected?.row.title == "Opacity")
  case "settings-launcher-landing":
    #expect(model.navigator.selectedTarget == "#field:opacity")
  case "settings-general-filter":
    #expect(model.navigator.results.map(\.row.title) == ["Launch at Login"])
  case "settings-agent-search-landing":
    #expect(model.navigator.selectedTarget == "#row:clear-history")
  case "settings-extension-weather":
    #expect(model.navigator.viewTitle == "Extensions › Weather")
  case "settings-extension-restore":
    #expect(model.navigator.selectedTarget == "#row:restore-original")
  case "settings-extension-restore-confirm":
    #expect(model.navigator.page?.confirmation?.destructive == true)
    #expect(model.navigator.selectedTarget == ConfirmationContent.target(false))
  case "settings-extensions":
    let nav = model.navigator
    let calculator = try #require(nav.results.first { $0.row.id == "extension:calculator" })
    let weather = try #require(nav.selected)
    #expect(calculator.row.status == "Edited · Update available" && Page.discloses(calculator.row))
    #expect(weather.row.id == "extension:weather")
    #expect(weather.row.status == "Off" && Page.discloses(weather.row))
  case "settings-catalog":
    let nav = model.navigator
    #expect(nav.page == nil)
    #expect(nav.results.first?.row.id == "calculator")
    #expect(nav.results.first?.row.status == "Installed")
    #expect(nav.results.contains { $0.row.id == "system" })
  case "settings-catalog-detail", "settings-catalog-installing":
    let nav = model.navigator
    #expect(nav.viewTitle == "Get Extensions › System")
    let rows = nav.page?.blocks.flatMap(\.rows) ?? []
    #expect(rows.contains { $0.title == "Eject Disks" })
    #expect(!rows.contains { $0.title == "Mute Audio" })
    #expect(rows.contains { $0.title == "Accessibility Settings" })
    if state == "settings-catalog-installing" {
      #expect(nav.returnAction == nil)
      #expect(rows.contains { $0.title == "Installing…" })
    } else {
      #expect(nav.selectedTarget == "#row:install")
    }
  case "settings-launcher-alias-actions":
    #expect(model.navigator.selected?.row.title == "Set Alias…")
  case "settings-launcher-alias-form":
    #expect(model.navigator.focusedPageField == "alias" && model.navigator.presentation.returnLabel == "Save")
  case "settings-launcher-alias-result":
    #expect(
      model.navigator.selected?.provider == "extension:calendar"
        && model.navigator.selected?.keywordArgument?.text == "Weekly Sync")
  case _ where settingsPanelText[state] != nil:
    #expect(model.navigator.command?.id == "settings")
  case _ where state.hasPrefix("permission"):
    let nav = model.navigator
    #expect(model.agent.permissions.count == 1)
    #expect(!nav.presentation.showsTurnOrb)
    #expect(nav.page?.blocks.flatMap(\.rows).compactMap(\.target) == nav.results.map(\.row.id))
    switch state {
    case "permission-command-selected": #expect(nav.selectedTarget == "#confirm")
    case "permission-command-details": #expect(nav.presentation.returnLabel == "Hide details")
    default: #expect(nav.selectedTarget == "#cancel" && nav.page?.blocks.last?.isProse == false)
    }
  case "working":
    let nav = model.navigator
    #expect(model.agent.busy && model.agent.answer.isEmpty && model.agent.turnStartedAt != nil)
    #expect(nav.presentation.waitingForAnswer && nav.presentation.showsTurnOrb)
    #expect(PaletteLayout.cardHeight(nav.presentation, answer: 80, cap: 500) == 78)
  case "working-text":
    #expect(model.agent.busy && !model.agent.answer.isEmpty && model.agent.turnStartedAt != nil)
    var shown = model.navigator.presentation
    #expect(!shown.waitingForAnswer && shown.showsTurnOrb)
    shown.actionsTitle = "Actions"
    #expect(!shown.showsTurnOrb)
    shown.actionsTitle = nil
    shown.inDetail = true
    #expect(!shown.showsTurnOrb)
  case "streaming-tiles": #expect(model.agent.busy && model.agent.answer == tileAnswer)
  case "streaming-long": #expect(model.agent.busy && model.agent.answer == streamingAnswer)
  case "canvas-text-fields":
    #expect(model.navigator.page?.textFields.map(\.name) == ["host", "port"])
  case "canvas-text-invalid":
    #expect(model.navigator.page?.fields["port"]?.invalidText == "70000")
  case "canvas-form":
    #expect(model.navigator.focusedPageField == "title")
  case "canvas-control-details":
    #expect(model.navigator.page?.targets.last?.tone == .destructive)
  case "canvas-fields":
    #expect(model.navigator.page?.fields.count == 4 && model.navigator.selectedTarget == "#field:brightness")
  case "conversation-reopen":
    #expect(model.agent.continuing && model.navigator.input == "Could this work offline?")
  case _ where state.hasPrefix("conversation"):
    #expect(
      model.agent.active && !model.agent.busy && model.agent.previous.count == 1
        && model.agent.answer.contains("Build something useful"))
  case "chart-nested":
    let body = try #require(ChartFixture.all[state]?.body)
    #expect(model.navigator.command != nil && model.navigator.page?.blocks == document(body).blocks)
  case _ where ChartFixture.all[state] != nil:
    #expect(model.agent.active && model.agent.answer == ChartFixture.all[state]?.body)
    #expect(model.agent.busy == (state == "chart-pending"))
  case "answer-badges":
    #expect(model.agent.active && model.agent.answer == badgeAnswer)
  case _ where state.hasPrefix("answer"):
    #expect(
      model.agent.active && model.agent.answer.contains("A good start")
        && model.navigator.presentation.agent?.footer == "Done in 12s")
  case "extension-detail", "extension-detail-larger":
    #expect(
      model.navigator.command != nil
        && model.navigator.page?.blocks.contains(.heading(2, "A useful extension")) == true)
    #expect(model.navigator.results.isEmpty && model.navigator.askingAbout == "Extension report")
  case "asking", "asking-extension":
    #expect(model.agent.active && model.agent.question.isEmpty && model.navigator.returnsOnEscape)
    #expect(model.navigator.askingAbout == (state == "asking" ? nil : "Extension report"))
  case "extension-both":
    #expect(
      model.navigator.page?.blocks.contains(.heading(2, "A useful extension")) == true
        && model.navigator.results.count == 2)
    #expect(model.navigator.selected?.row.id == "detail")
  case "actions": #expect(model.navigator.actionsTitle == "Settings" && model.navigator.results.count == 3)
  case "extension-targets":
    #expect(
      model.navigator.results.count == 9 && model.navigator.selected?.row.title == "10° 7°"
        && model.navigator.selectedTarget == "wed")
  case "fields-empty":
    #expect(model.navigator.fieldSlots.count == 2 && model.navigator.fieldValues.isEmpty)
  case "fields-filled":
    #expect(
      model.navigator.command == nil && model.navigator.fieldValues == ["hours": "12", "minutes": "30"])
  case "fields-command":
    #expect(
      model.navigator.fieldValues.count == 2
        && model.navigator.results.first?.row.title == "Awake for 12 h 30 min")
  case "fields-open", "fields-long":
    #expect(model.navigator.command != nil && model.navigator.fieldValues.isEmpty)
  case "fields-three": #expect(model.navigator.fieldSlots.count == 3)
  case "extension-error": #expect(model.navigator.command?.problem?.contains("REPAIR") == true)
  case "calendar-agenda", "calendar-empty-day":
    #expect(model.navigator.command?.id == "extension:calendar")
    #expect(model.navigator.page?.blocks.contains(.heading(3, "Tomorrow")) == true)
    let actions = state == "calendar-agenda" ? ["Join Design review"] : []
    #expect(model.navigator.viewActions.map(\.title) == actions)
  case "calendar-clock-change":
    #expect(model.navigator.page?.targets.map(\.title) == ["View", "Night shift", "Wrap"])
  case "calendar-week":
    #expect(model.navigator.command?.id == "extension:calendar")
    #expect(model.navigator.page?.blocks.contains(where: \.isTimeline) == true)
    #expect(model.navigator.viewActions.isEmpty)
  case "calendar-detail": #expect(model.navigator.inDetail)
  case "calendar-waiting":
    #expect(model.navigator.command?.id == "extension:calendar")
    #expect(model.navigator.results.first?.row.title == "Waiting for Calendar Access")
  case "calendar-denied": #expect(model.navigator.command?.showsPermissionGate == true)
  case "history": #expect(model.navigator.command?.id == "history" && model.navigator.results.count == 2)
  case "clipboard":
    #expect(
      model.navigator.preview != nil && model.navigator.selected?.row.title.hasPrefix("func greet") == true)
    #expect(model.navigator.preview?.page.blocks.first?.renderedText.contains("Hello") == true)
  case "clipboard-image":
    #expect(model.navigator.preview != nil && model.navigator.selected?.row.title == "Image 1200×800")
    #expect(model.navigator.preview?.page.picture != nil)
  case "history-reopened":
    #expect(model.agent.continuing && model.agent.previous.count == 1 && model.agent.sessionID == "s")
  case "extension-pattern":
    let decimal = ProviderRequest.NumberMarks.current.decimal
    #expect(model.navigator.results.first?.row.title.contains("6\(decimal)21") == true)
  case "extension-image-icons", "extension-quicklinks-icons":
    let navigator = model.navigator
    #expect(
      navigator.results.contains { $0.row.title == "Team Home" && $0.row.icon == "data:links/home.png" })
    #expect(
      navigator.results.contains {
        $0.row.title == "Team Search" && $0.row.icon == "data:searches/search.png"
      })
    if state == "extension-image-icons" {
      #expect(navigator.command == nil)
      #expect(navigator.results.contains { $0.row.icon == "release.png" })
    } else {
      #expect(navigator.command?.id == "extension:links-search")
    }
  case "extension-quicklinks-empty":
    #expect(model.navigator.results.map(\.row.title) == ["Add Bookmark…", "Add Site Search…"])
  case "extension-form-error":
    #expect(model.navigator.hidesSearch && model.navigator.viewActions.first?.title == "Save")
  case "shell-root":
    #expect(model.navigator.selected?.row.subtitle == "Run in Wicket")
  case "shell-actions":
    #expect(model.navigator.results.prefix(2).map(\.row.title) == ["Run in Wicket", "Open in Terminal"])
  case "shell-output", "shell-failed", "shell-stopped":
    #expect(model.navigator.command?.id == "extension:shell")
    let actions = model.navigator.viewActions.map(\.label)
    #expect(
      actions
        == (state == "shell-output"
          ? ["Copy Output", "Open in Terminal"] : ["Open in Terminal", "Copy Output"]))
    #expect(model.navigator.returnAction?.label == actions.first)
  case _ where state.hasPrefix("system-audio-"):
    let nav = model.navigator
    let results = nav.results.filter { $0.provider == "extension:system" && $0.patternInput != nil }
    let result = try #require(results.first)
    #expect(nav.command == nil && results.map(\.row.id) == ["audio-mute"])
    let expected = try #require(systemText[state]?.first)
    #expect(result.row.title.hasPrefix(expected))
    #expect(nav.hotkeyTarget(of: result) == nil)
    switch state {
    case "system-audio-unmuted":
      #expect(nav.returnAction?.kind == .run(Address(action: "mute", background: true)))
    case "system-audio-muted":
      #expect(nav.returnAction?.kind == .run(Address(action: "unmute", background: true)))
    default: #expect(result.row.actions.isEmpty)
    }
  case _ where state.hasPrefix("system-hidden-"):
    let nav = model.navigator
    let rows = nav.results.filter { $0.provider == "extension:system" }.map(\.row)
    #expect(nav.command == nil && rows.map(\.id) == ["hidden-files"])
    #expect(rows.first?.title == systemText[state]?.first)
    let action = state == "system-hidden-hidden" ? "show-hidden-files" : "hide-hidden-files"
    #expect(nav.returnAction?.kind == .run(Address(action: action, background: true)))
  case "system-eject-result":
    #expect(model.navigator.command?.id == "extension:system" && model.navigator.page == nil)
    #expect(model.navigator.results.map(\.row.id) == ["disk4", "disk5", "disk6"])
    #expect(model.navigator.results.allSatisfy { $0.row.actions.isEmpty })
  case "extension-list": #expect(model.navigator.command != nil && !model.navigator.results.isEmpty)
  case "caffeinate-keyword":
    #expect(
      model.navigator.command == nil && model.navigator.fieldSlots.map(\.name) == ["minutes", "seconds"])
  case "caffeinate-off", "caffeinate-draft", "caffeinate-on":
    let titles = model.navigator.results.map(\.row.title)
    #expect(model.navigator.command?.id == "extension:caffeinate")
    if state == "caffeinate-off" { #expect(titles == ["Keep Awake"]) }
    if state == "caffeinate-draft" { #expect(titles == ["Keep Awake for 2 h 30 min"]) }
    if state == "caffeinate-on" { #expect(titles.count == 2 && titles[0].hasPrefix("Awake until")) }
  case "caffeinate-started", "caffeinate-refreshed":
    #expect(model.navigator.command == nil && model.navigator.input.isEmpty)
    #expect(model.navigator.results.first?.row.title.hasPrefix("Awake until") == true)
    #expect(model.navigator.selected?.row.id == "stop")
    #expect(model.navigator.returnAction?.title == "Turn Off")
    #expect(model.navigator.returnAction?.kind == .run(Address(action: "stop")))
    model.navigator.run()
    await model.navigator.settled()
    #expect(model.navigator.command == nil && model.navigator.selection == nil)
    #expect(!model.navigator.results.contains { $0.row.id == "stop" })
  case "weather-keyword":
    #expect(model.navigator.command == nil && model.navigator.fieldSlots.isEmpty)
    #expect(model.navigator.input == "weather " && model.navigator.hasFieldNavigation)
  case "weather-root", "weather-root-larger":
    #expect(
      model.navigator.command == nil && model.navigator.results.first?.row.prominent == true
        && model.navigator.fieldSlots.isEmpty)
    #expect(model.navigator.hasFieldNavigation)
    #expect(model.navigator.results.filter { $0.provider == "extension:weather" }.count == 1)
  case "weather-page", "weather-default":
    #expect(model.navigator.command?.id == "extension:weather")
    #expect(model.navigator.page?.blocks.contains(.heading(3, "Next days")) == true)
    if state == "weather-default" { #expect(model.navigator.input.isEmpty) }
  case "listening":
    #expect(scenario.controller?.input.speaking == true && model.navigator.input == "How do rainbows form?")
  case "empty": #expect(model.navigator.results.map(\.row.title) == ["Calculator", "Calendar", "Chess"])
  default: #expect(!model.navigator.results.isEmpty)
  }
  #expect(scenario.controller?.panel.isVisible != true && scenario.controller?.panel.isKeyWindow != true)
  await scenario.finish()
}

// Opt-in answer gallery for design work: draws each question and reply of a JSON file, an array of
// `[question, reply]` followed by an optional text size (`small`, `large`, `larger`) and keys pressed
// once it has arrived (`down`, `up`, `return`, so a target can be selected or its detail opened, `escape`
// and `actions` for ⌘K), as an
// answer in light and dark, named `01-light.png`, `01-dark.png` and so on:
//
//   WICKET_REPLIES=replies.json WICKET_CAPTURE_DIR=/tmp/look swift test --filter replyCapture
//
// Set WICKET_CAPTURE_ACCENT=3 to preview green via a process-local AppleAccentColor override.
//
// `Fixtures/capture-replies.json` is the set compared across refactors: a long reply at each text size,
// targets, a nested detail and the action panel, each with Escape back.

private let replies: [[String]] =
  ProcessInfo.processInfo.environment["WICKET_REPLIES"].flatMap {
    try? JSONDecoder().decode([[String]].self, from: Data(contentsOf: URL(fileURLWithPath: $0)))
  } ?? []

@MainActor
@Test(
  .enabled(if: captureDirectory != nil && !replies.isEmpty, "Set WICKET_REPLIES and WICKET_CAPTURE_DIR"),
  arguments: replies.indices)
func replyCapture(_ index: Int) async throws {
  if let accent = ProcessInfo.processInfo.environment["WICKET_CAPTURE_ACCENT"] {
    let defaults = UserDefaults.standard
    var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
    arguments["AppleAccentColor"] = accent
    defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
  }
  let directory = URL(fileURLWithPath: try #require(captureDirectory))
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  let entry = replies[index]
  let size = entry.dropFirst(2).first { ["small", "large", "larger"].contains($0) }
  for dark in [false, true] {
    try await renderReply(
      (entry[0], entry[1]), dark: dark, size: size, keys: entry.dropFirst(2),
      to: directory.appending(path: String(format: "%02d-%@.png", index + 1, dark ? "dark" : "light")))
  }
}

@MainActor
func renderReply(
  _ turn: (question: String, reply: String), dark: Bool, size: String? = nil,
  keys: ArraySlice<String> = [], to url: URL
) async throws {
  let scenario = try await Scenario.make(
    "answer" + (size.map { "-" + $0 } ?? ""), dark: dark, turn: turn)
  do {
    // Only keys the model handles itself: Return dispatches a detail or a follow-up, never an effect.
    for key in keys {
      switch key {
      case "down": scenario.model.navigator.move(1)
      case "up": scenario.model.navigator.move(-1)
      case "return": scenario.model.activateReturn()
      case "escape": _ = scenario.model.navigator.escape()
      case "actions": scenario.model.navigator.toggleActions()
      default: break
      }
    }
    try await Task.sleep(for: .milliseconds(250))
    try render(scenario.view, to: url)
    await scenario.finish()
  } catch {
    await scenario.finish()
    throw error
  }
}
