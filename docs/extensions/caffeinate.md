# Caffeinate

Type `caff 2` and press Return to keep the Mac and its display awake for two hours. Or type `caff`, press Tab, enter `1` and press Return once to start an hour. Tab again before Return to fill minutes and seconds. With no duration, or a duration of zero, the Mac stays awake until you turn it off. A fraction of a second counts as one second. Running Caffeinate again replaces the current timer.

Starting returns you to Wicket’s home screen with the active timer selected first. It shows when the timer ends and how much time is left. Press Return to **Turn Off**, or start typing to search. Clear the search or reopen Wicket to see the timer again.

Inside Caffeinate, hours take the main field and Tab reaches minutes and seconds. The list leads with what you typed, **Keep Awake for 2 h 30 min** until a local time, or a hint for anything that is not a duration, and shows the current state, **Awake until 17:30** with the time left. Return on the state row runs **Turn Off**. Only with nothing typed does the state come first. Hours accept decimals with either mark (`1.5`, `1,5`). Other text shows a hint row.

Caffeinate is the official extension that deliberately starts a detached process. It runs `/usr/bin/caffeinate -d -i [-t seconds]` in its own session, so the timer outlives the request, the panel and Wicket itself. It records the process ID, kernel start time and deadline in `WICKET_DATA_DIR` and stops only that process. Submitted requests hold a lock there from reading the record to replacing it, so the panel and a headless run at once leave one recorded timer. `caffeinate -t` counts uptime, which pauses while the Mac sleeps, so the record keeps the deadline in uptime and each request shows it as a local time; a forced sleep moves the finish time later. The home row refreshes as the displayed minutes change, then every second in the last minute. It disappears when the process exits.

Hours are a text field so the keyword's argument fills them, because only a text field takes one. Minutes and seconds are number fields. The `match` pattern checks the keeper only on empty input. Filled root fields submit directly. With no fields, Return opens the command.

For headless use, run `Wicket --extension caffeinate --action submit --fields '{"hours":"2"}'` to start a timer. Use `--action start` with no fields to keep the Mac awake until you turn it off, and `--action stop` to turn it off. Opening the command or editing a duration previews the controls and current state.
