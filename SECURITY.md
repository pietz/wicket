# Security

## Report a vulnerability

Report it privately through [Report a vulnerability](https://github.com/pietz/wicket/security/advisories/new) on GitHub, not in a public issue. Include the Wicket version and the steps to reproduce. Fixes ship in the next release; only the latest release is supported, and Wicket updates itself.

## Trust model

Wicket is a launcher that runs programs for you, so some access is by design:

- **Enabled means trusted.** An enabled extension runs with your access, without a sandbox or an approval step, like any script you run yourself. Extensions whose `match` pattern fits what you type run as you type.
- **The agent is your own CLI.** Wicket runs the Claude Code, Codex, or ACP agent (`agy`, `opencode`, `pi-acp`) you installed, under that CLI's permission mode. An agent allowed to write files can add an extension to your extensions folder, where it is enabled like any other.
- **Official extensions and updates are signed.** App updates and the extension catalog are verified against Wicket's Sparkle key, and the catalog pins each download by SHA-256.

An enabled extension doing what its code says is therefore not a vulnerability. These are:

- Content Wicket only displays (a web page, a file name, a calendar invitation, an agent answer, another extension's output) causing an effect the user did not choose.
- A `wicket://` link doing more than opening a view.
- An update or catalog download accepted without a valid signature or checksum.
- Wicket sending data off your Mac in a way the [privacy page](https://pietz.github.io/wicket/privacy/) does not describe.
- Wicket leaking Clipboard history or Agent History to other apps or into logs.

Known gaps are listed openly in [ISSUES.md](ISSUES.md).

## Agent diagnostics

By default Wicket logs timestamps, short random run IDs, lifecycle events and process exit status. To trace the full protocol for one troubleshooting session, quit Wicket and run `WICKET_AGENT_TRACE=1 /Applications/Wicket.app/Contents/MacOS/Wicket` in Terminal. Quit and reopen normally to stop tracing.

Treat traces as private. They can contain prompts, answers, tool data, CLI arguments, paths and stderr. Traces and logs from older versions stay on disk until cleared or rotated out. **Settings › Agent › Clear History** deletes all saved runs and both `agent.log` and `agent.old.log` in `~/Library/Logs/Wicket/`, even with zero saved runs. The agent CLI keeps its own history separately.
