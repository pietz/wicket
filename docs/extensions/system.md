# System

Search for a System action in Wicket and press Return to run it. Assign hotkeys for the static actions in Wicket Settings.

| Command | Behavior |
| --- | --- |
| **Mute Audio** or **Unmute Audio** | Search for `mute`, `unmute`, `audio`, or `sound`. All of these searches show **Unmute Audio** when the current output is muted and **Mute Audio** when it is unmuted. |
| **Eject Disks** | Eject all eligible mounted external disks and disk images. The result lists what ejected, what failed, and what ran out of time before eject could start. |
| **Show Hidden Files** or **Hide Hidden Files** | Search for `hidden`, `dotfiles`, `show hidden files`, or `hide hidden files`. Wicket offers **Show Hidden Files** when Finder hides them and **Hide Hidden Files** when it shows them. Changes relaunch Finder, which can interrupt copies. |
| **Sleep Mac** and **Sleep Displays** | Hide Wicket and put the Mac or its displays to sleep. |
| **Sound**, **Wi-Fi**, **Bluetooth**, and **Accessibility Settings** | Open the named pane in System Settings. |

## Headless

Use `Wicket --extension system --submitted --action mute` or `--action unmute` with System 1.1 or later. A successful or repeated action returns `{}`. Unsupported outputs return an error row. To inspect the current audio action without changing it, use `Wicket --query audio`.

Other submitted action names are `eject`, `sleep`, `sleep-displays`, `show-hidden-files`, and `hide-hidden-files`. Use the Settings pane links below to open panes.

## Package and behavior

System ships as one catalog extension in `Sources/Extensions/system` with no required permissions. The manifest supplies the root-searchable static items and their hotkey targets.

Sleep uses the system power-management API and Sleep Displays uses `pmset displaysleepnow`.

Audio reads the default output’s mute state on demand through Core Audio. Return sets the state named by the row. If the audio state has already changed to match, the command ends silently. Outputs without mute control show an error. Hotkeys bound to the former static Mute Audio item appear as unavailable in Settings.

Eject includes mounted disk images and excludes internal and network disks and APFS containers spanning multiple whole disks. A disk with several mounted volumes is ejected once. The scan and whole-disk ejects share an eight-second budget. All ejects start together. A drive that reports busy is retried once after any disk image ejected, because an image stored on an external drive keeps that drive busy. Each result names the mounted volumes and gives the outcome.

Hidden Files reads `AppleShowAllFiles` from Finder’s preferences as a boolean or a legacy YES/TRUE string. The selected action writes a boolean, then relaunches Finder. It does nothing when Finder already has the requested state, so a repeated action cannot interrupt a copy.

## Settings pane links

Open each row on macOS 27 to verify that System Settings lands on the named pane. The URLs use the IDs of the installed pane bundles.

| Pane | URL |
| --- | --- |
| Sound | `x-apple.systempreferences:com.apple.Sound-Settings.extension` |
| Wi-Fi | `x-apple.systempreferences:com.apple.wifi-settings-extension` |
| Bluetooth | `x-apple.systempreferences:com.apple.BluetoothSettings` |
| Accessibility | `x-apple.systempreferences:com.apple.Accessibility-Settings.extension` |

## Deferred

Lock, Restart, Shut Down, Log Out, Empty Trash, Appearance, Focus, and Wi-Fi power controls are outside this phase. Lock waits for per-action permissions so Accessibility is needed only for Lock. The open question is whether the supported keyboard shortcut is reliable enough or a private lock API is worth considering. Session dialogs, Empty Trash, and Appearance wait for Automation. Focus and Wi-Fi power still need their own designs.
