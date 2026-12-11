# Wicket

Native macOS launcher built with Swift, AppKit and SwiftUI. See the [design map](docs/design.md) for boundaries and the feature checklist.

## Working here

- Delegate only when the owner asks. Stage files by name. Never push, tag or release without explicit approval.
- Prefer modern Apple APIs and existing dependencies. Explain necessary workarounds. Introduce abstractions only for two real uses.
- Remove what the change replaces. Keep tests, docs, examples and agent instructions in sync with behavior. Put extension authoring rules in the [contract](Sources/WicketApp/Resources/extension-contract.md).
- Before committing, run `Scripts/check.sh` (warnings as errors, tests, strict formatting). Format changed files with `swift format format --in-place <paths>`.

## Preserve these behaviors

- Typing never waits or starts a model. Only matching `match` patterns start processes on root input. Never silently rerun an open command. Measure changes to hot paths.
- Share ranking between the panel and CLI. Match quality comes first, usage breaks ties within a tier. Keep all Settings actions available through files or headless commands.
- Use native page components and stock regular `NSGlassEffectView`. Show the owner light and dark offscreen `panelCapture` fixtures for approval before shipping extension UI.
- Enabled extensions run with the user's access. Require a recognized `event: "action"` for effects and explicit choice for anything requiring review. URLs only open views.
- Use `Edition.configDirectory()` for the working folder and `Edition.privateDirectory()` for histories. Preserve unknown keys through the single `config.json` writer. Never import or delete 0.0.x data.
- Never log queries, paths or model content publicly. Public logs are for counts and timings only.

## Test headlessly

- Drive conversations through `Navigator` with `RecordingSurface`. Use fakes and temporary directories. Set `WICKET_CONFIG_DIR` to a temporary directory for CLI tests.
- Leave installed apps, running Wicket processes, `~/.config/wicket*` and `~/Library/Application Support/*Wicket*` untouched.
- Never launch the GUI, show windows, take screenshots, send input, play audio or open the mic. The owner handles [manual checks](docs/manual-checks.md). Run `Scripts/record-demo.sh` only on explicit request.
