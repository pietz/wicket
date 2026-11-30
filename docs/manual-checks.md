# Manual checks

Only what headless tests can't reach: real macOS dialogs, glass, global hotkeys, the mic, agent CLIs and
updates. Run on Wicket Dev (`Scripts/build-app.sh`, ⌃⌥Space) before a release. One line per check.

1. **Open:** the shortcut shows the panel under the pointer, also over a full-screen app; clicking outside closes it.
2. **Search:** `saf` puts Safari first; a file opens on Return and ⌘K reveals it.
3. **Agent:** a question streams its answer, Escape cancels, a supervised edit prompts and ⌘Return allows it. With a missing CLI or after Settings detects sign-out, ⌘Return opens Agent settings.
4. **Glass:** at 0% Opacity, icons, subtitles and inactive tabs read well in light and dark over a busy wallpaper and a same-colour window. In Settings › Appearance over a light window, select Dark and check its label while dragging Opacity and after release. At 100%, the solid panel keeps its shadow. Check Increase Contrast.
5. **Voice:** the first listen asks for the microphone, speech fills the field, typing takes over.
6. **First run** (fresh `WICKET_CONFIG_DIR`): the root shows Set up Wicket until opened, and an extension installs when switched on in Setup.
7. **Calendar:** open with access undecided, including by hotkey on a hidden panel. The macOS dialog names Wicket and Calendar shows its waiting row. Allow opens the agenda. Don't Allow leaves a row that opens Calendar privacy settings.
8. **Windows:** first use shows Allow; Wicket is listed in Accessibility; after switching it on, Left Half works.
9. **Upgrade from 0.11** with saved Quicklinks, an extension switched off and a custom one: links and hotkeys
   still work, the off one stays uninstalled, the custom one is untouched. Offline, it retries next launch.
10. **Update:** an older release offers the update, Sparkle installs it, Calendar and Accessibility still work.

Report broken or off items with steps; open problems go in [ISSUES.md](../ISSUES.md).
