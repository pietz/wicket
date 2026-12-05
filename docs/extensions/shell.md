# Shell

Type `>` followed by a command at the launcher, such as `> ls -la`. The first `>` opens Shell. Any later `>` belongs to the command, as in `> >notes.txt printf hello`. Typing previews the command. Press Return to open it in your terminal, with output and any prompts shown there.

The command runs in your home folder in an interactive login shell, so your shell startup files can supply aliases and functions. After the command finishes, the terminal stays open with a login shell in that folder. Shell uses your executable `$SHELL`, falling back to zsh.

Choose a **Terminal app** in Settings ▸ Extensions ▸ Shell. The choices are System default (the macOS handler for `.command` files), Terminal, iTerm2, and Ghostty. If the chosen app cannot open the script, Shell tries the system handler. The setting is `extensions.shell.terminal` in `config.json`, with `default` or the app’s bundle ID as its value.

For example, set Ghostty with `{"extensions":{"shell":{"terminal":"com.mitchellh.ghostty"}}}`. To run a command headlessly through the chosen terminal:

```sh
Wicket --extension shell --submitted --action open-terminal --fields '{"command":"ls -la"}'
```

Only the submitted `open-terminal` action runs a command. It accepts a `command` field containing the command without the launcher prefix. The action hands an owner-only executable `.command` file from the temporary directory to macOS and reports a failure if the handoff fails. Shell removes its older temporary scripts on subsequent runs.
