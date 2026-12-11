# Shell

Type `>` and a command at the launcher, such as `> ls -la`. The first `>` opens Shell. Any later `>` belongs to the command, as in `> >notes.txt printf hello`. Typing previews the command. Return opens it in your terminal by default. If you edit a command and immediately press Return, Wicket waits for the updated preview and runs the edited command once. Use ⌘K to choose **Run in Wicket** or **Open in Terminal**.

In Settings › Extensions › Shell, set **Run in** to **Wicket** to make it the first action. Commands start in your home folder using your executable `$SHELL`, with zsh as the fallback. In Wicket, zsh also loads its interactive startup files, so aliases and functions from `~/.zshrc` work.

Wicket shows stdout and stderr together as plain text, keeping the last 200 lines and at most 32 KiB. Return copies the displayed output. A command that succeeds without output closes the panel. Wicket stops a still-running command after eight seconds and shows the output so far. On failure or timeout, Return opens the command in the terminal and ⌘K offers Copy Output. Editing the input on the result page previews another command. Escape cancels the command and returns to what you typed at the root. Hiding the panel also cancels it. Each run starts a fresh shell.

Wicket runs without a terminal, with stdin from `/dev/null`. Use **Open in Terminal** for prompts, interactive programs, or long-running commands. The terminal runs the command in an interactive login shell and stays open afterward. **Terminal app** offers System default (the macOS handler for `.command` files), Terminal, iTerm2, and Ghostty. If the chosen app cannot open the script, Shell tries the system handler.

In `config.json`, set `extensions.shell.runIn` to `terminal` or `wicket`, and `extensions.shell.terminal` to `default` or the terminal app’s bundle ID.

Headless actions take the command without the launcher prefix. The in-Wicket action prints the result view as JSON, or `{}` on silent success.

```sh
Wicket --extension shell --action run-in-wicket --fields '{"command":"ls -la"}'
Wicket --extension shell --action open-terminal --fields '{"command":"ls -la"}'
```
