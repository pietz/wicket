# Windows

Windows (`window`, keyword `window`) moves the focused window from launcher search or a global hotkey. It needs Accessibility. Root typing starts no process.

## Moves

- Left Half (`left`), Right Half (`right`), and Maximize (`maximize`) use the same geometry as saved moves. The side presets choose their next width from the window's actual frame, including full-height tiles placed outside Wicket. Center (`center`) keeps the window's size within the available space. Next Display (`next-display`) wraps in spatial order and keeps relative position and size. Restore (`restore`) undoes the last matching move.
- Saved moves use one of nine anchors and a width and height from 10% to 100% of the current display's visible frame. Settings ▸ Extensions ▸ Windows provides an editor and per-row hotkeys. **Save Current Window…** prefills the nearest anchor and rounds width and height to whole percentages, accounting for the configured gap.
- Gap defaults to zero and is capped at a quarter of the shorter visible edge. Window edges that touch the visible frame get the full gap. Interior edges get half, so adjacent tiles share one gutter. Edges round to whole points. Reduce the gap or enlarge the move if the gap leaves no room.
- When loading the new Windows list, Wicket converts valid legacy definitions in place and keeps entry IDs and shortcuts. It snaps offsets to the nearest anchor and rounds sizes to two decimal places, clamping them to the new range. Replayed moves use the current display and the Windows gap setting. Invalid definitions stay in config and show the usual list repair. Older local Windows copies that still use definitions retain their settings, including while an override is broken or disconnected. Hotkeys for retired stock items are marked unavailable in Settings.
- Submitted `capture` returns a JSON array of non-hidden, non-minimized, non-fullscreen standard windows that fit wholly within a display's visible frame. Entries contain `bundleID`, a display UUID, a fractional `rect`, and `focused`. Capture has a seven-second deadline.

## Config and headless use

Add entries to `extensions.window.moves` in `config.json`. Use width and height in percentage strings from 10 to 100 and an anchor of `top-left`, `top`, `top-right`, `left`, `center`, `right`, `bottom-left`, `bottom`, or `bottom-right`. Preserve existing entries and bindings.

```json
{"extensions":{"window":{"moves":[
  {"id":"coding","title":"Coding","anchor":"left","width":"66.67","height":"100","keyword":"coding"}
]}},"hotkeys":[{"keys":"ctrl+option+1","address":"wicket://window?entry=moves/coding"}]}
```

Bind a stock move with `wicket://window?item=left` (or its item ID). To run a stock move headlessly, use `Wicket --extension window --submitted --action left`. Use `--action apply-placement --fields '{"anchor":"left","width":"66.67","height":"100"}'` to apply a custom placement. Run `Wicket --extension window --submitted --action save-current` and read the returned `save` action for the prefill values. Use `--action capture` to read the current layout.

## Accessibility and Restore

The extension uses the frontmost app's focused standard window, falling back to a suitable main window. It reads the accepted size before positioning, then verifies the final frame even after setter errors and retries readback once unless Accessibility was revoked. If a successful resize still reads back at the old size, it polls briefly before anchoring the observed size. It constrains the position to the visible display where the size allows. While writing the frame, it suspends `AXEnhancedUserInterface` for apps such as Chromium and restores it after readback, retrying cleanup once. It accepts edge differences up to the smaller of 24 points or 5% of the target axis for both placement and cycle detection. A side preset succeeds when the app keeps the window at a wider minimum and readback verifies the requested edge and height within the visible frame. If a narrower side preset leaves the frame unchanged, Wicket tries the smallest preset wider than the current window once so cycling can continue. If the Accessibility API is disabled, the error row opens Privacy & Security ▸ Accessibility.

Restore history in `WICKET_DATA_DIR` is bounded and written atomically. Restore matches by PID, window ID, and last observed frame within one point, including verified partial moves. Moves are restorable when Accessibility supplies a window ID. Consecutive runs of the same side preset update the matching entry's observed frame and preserve its original frame. A successful different move ends that cycle even if the frame stays the same.

## Planned work

1. **Replay multi-window layouts with grouped Restore.** Resolve distinct eligible windows across running apps, apply within the host's ten-second deadline, preserve focus, and report skipped apps. Restore the latest layout as a group and leave windows moved manually since untouched. Test missing or ambiguous targets, disconnected displays, partial moves, and manual moves with fake Accessibility.
2. **Launch apps for a layout on request.** Use a bounded wait for eligible windows and preserve focus where macOS allows.

[Raycast Window Management](https://manual.raycast.com/window-management) · [Rectangle Pro Layouts](https://rectangleapp.com/pro/docs/layouts/) · [Rectangle resize fix](https://github.com/rxhanson/Rectangle/pull/285).
