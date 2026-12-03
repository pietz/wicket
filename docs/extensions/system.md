# System

Type `system` to browse and filter the quick actions. Find them at the root and press Return to run them. The static commands can also be assigned hotkeys in Wicket Settings.

| Command | Behavior |
| --- | --- |
| **Mute Audio** | Toggle mute on the current audio output. Search for `mute`, `unmute`, `audio`, or `sound`. |
| **Eject Disks** | Eject all eligible mounted external disks and disk images. The result lists what ejected and what could not. |
| **Show Hidden Files** or **Hide Hidden Files** | Toggle Finder’s hidden files. The row shows the current state and warns that the change relaunches Finder, which can interrupt copies. |
| **Sleep Mac** and **Sleep Displays** | Hide Wicket and put the Mac or its displays to sleep. |
| **Sound**, **Wi-Fi**, **Bluetooth**, and **Accessibility Settings** | Open the named pane in System Settings. |

## Package and behavior

System ships as one catalog extension in `Sources/Extensions/system` with no required permissions. The manifest supplies the root-searchable static items and their hotkey targets. The System list reads the same items and adds the current Finder action. At the root, a narrow pattern for `hidden`, `hidden files`, and related phrases reads Finder’s setting on demand. A single live row keeps the title, icon, and action tied to the state shown.

Sleep uses the system power-management API, Sleep Displays uses `pmset displaysleepnow`, and Mute Audio uses Core Audio.

Eject includes mounted disk images and excludes internal and network disks and APFS containers spanning multiple whole disks. A disk with several mounted volumes is ejected once. Whole-disk ejects start concurrently under the same deadline as the scan. Each result names the mounted volumes and gives the outcome, including failures from disks in use.

Hidden Files reads `AppleShowAllFiles` from Finder’s preferences as a boolean or a legacy YES/TRUE string. The selected action writes a boolean, then relaunches Finder.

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
