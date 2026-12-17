# Manual checks

These checks cover macOS and release behavior beyond the headless tests. Use Wicket Dev
(`Scripts/build-app.sh`, ⌃⌥Space) before a release and published builds for upgrades and updates.

1. **Open:** the shortcut shows the panel under the pointer, also over a full-screen app. While typing a bookmark in Settings, click outside and reopen with the shortcut. The draft stays editable. Escape goes back without adding the bookmark. Repeat and press Return to save it.
2. **File search:** find a document via Spotlight in Wicket, open it with Return, then find it again and choose Reveal in Finder from the ⌘K menu.
3. **Agent:** a question streams its answer and Escape cancels. Set Permissions to Ask in Settings › Agent, then request an edit. It prompts and ⌘Return allows it. With a missing CLI or after Settings detects sign-out, ⌘Return opens Agent settings. Select an installed ACP agent (Antigravity, OpenCode, or `pi-acp`) in Settings › Agent and verify its options load in the background without sending a prompt, changing Model updates the Thinking choices it offers, and a two-turn question resumes cleanly.
4. **Glass:** at 0% Opacity, icons, subtitles and inactive tabs read well in light and dark over a busy wallpaper and a same-colour window. In Settings › Appearance over a light window, select Dark and check its label while dragging Opacity and after release. At 100%, the solid panel keeps its shadow. Check Increase Contrast.
5. **Voice:** the first listen asks for the microphone, speech fills the field, typing takes over.
6. **Calendar:** open with access undecided, including by hotkey on a hidden panel. The macOS dialog names Wicket and Calendar shows its waiting row. Allow opens the agenda. Don't Allow leaves a row that opens Calendar privacy settings.
7. **Windows:** first use shows Allow; Wicket is listed in Accessibility; after switching it on, Left Half works.
8. **System:** search for `mute` and use the audio row twice to verify it changes with the output state. Repeat `mute audio` and `unmute audio` to verify each shows the status when the output is already in that state. After Finder copies finish, press Return on `show hidden files` and `hide hidden files` twice each to verify each repeat leaves Finder as is. Eject a test disk and disk image together. Verify the results against Finder, including what happens when a disk is in use. Open all four Settings links and try Sleep Displays and Sleep Mac.
9. **Upgrade from 0.11:** first launch the upgraded app offline. Reconnect and open the panel after the hourly retry is due, then verify that the formerly bundled extensions you had enabled install and a retained hotkey still works.
10. **Update:** an older release offers the update, Sparkle installs it, Calendar and Accessibility still work.
11. **Extensions page:** on the live site, Install opens the extension’s catalog detail with Install selected, both with Wicket running and after quitting it. The download starts only after activating Install in Wicket. Without Wicket installed, the “Nothing happened?” hint appears.
12. **Extension-only update:** with a catalog-aware release installed, publish a newer compatible extension, reopen the panel after the hourly retry is due, and check that its stock install updates and an edited copy in a second profile keeps its version and edits.
13. **Search results** — Move between apps and commands with the arrow keys. Click the selected result’s action and check that it runs once. Try a row with argument fields and verify that the button uses the draft. Check Weather and Convert at the largest text size and verify that VoiceOver reads the selected action.
14. **Search aliases** — Select Calendar, press ⌘K and choose Set Alias. Type `ag` and press Return. Check that `ag meeting` puts Calendar first and Return opens it with the filter filled in. Clear the alias in Settings › Aliases and save.

Report broken or off items with steps; open problems go in [ISSUES.md](../ISSUES.md).
