# Brimbar

Small Mac fixes in one menu bar app. Turn on only what you want.

<img src="docs/notch.png" alt="The notch, open: now playing, today's events and a file shelf" width="660">

<img src="docs/menu.png" alt="Brimbar's menu" width="280" align="right">

## What it does

- **Launcher.** <kbd>⌘Space</kbd> to open apps, run Brimbar and system actions, do quick math, or search the web. It learns what you pick, and <kbd>⌘K</kbd> shows more actions. The menu offers to take ⌘Space from Spotlight.
- **Notch.** Hover the notch to see what's playing (YouTube, Spotify, Music, anything), today's events, battery, and a shelf to drop files on. Volume and brightness popups live there too.
- **Clipboard history.** <kbd>⌃⌘V</kbd> to search and paste anything you copied.
- **Paste as plain text.** <kbd>⌃⌥⌘V</kbd>.
- **Copy text from screen.** <kbd>⇧⌘2</kbd>, drag a box over anything, and its text is on your clipboard.
- **Subzero dimming.** Keep pressing F1 at the lowest brightness to go darker.
- **Monitor brightness.** Sliders and F1/F2 for external screens.
- **Keyboard light.** <kbd>⌃F1</kbd> and <kbd>⌃F2</kbd>, or set the level, auto-adjust and turn-off time in the menu.
- **Window snapping.** Drag a window to a screen edge, or use shortcuts.
- **Cut and paste files** in Finder with <kbd>⌘X</kbd> and <kbd>⌘V</kbd>.
- **New file in Finder.** <kbd>⌃⌥N</kbd>.
- **Archive browsing.** Look inside zip, rar, 7z and tar files, also with Quick Look.
- **App volume.** A volume slider and mute for each app.
- **Sound output.** Switch speakers, or send one app to another device.
- **Mouse scroll direction.** Natural scrolling on the trackpad, normal on the mouse.
- **Keep awake.**

<br clear="right">

## Install

1. Download the zip (for example `Brimbar-0.3.0.zip`) from the [latest release](https://github.com/ArameTashdjian/Brimbar/releases/latest), unzip it, and move Brimbar to Applications.
2. Brimbar isn't notarized by Apple, so macOS blocks it the first time. Open it once, then go to **System Settings → Privacy & Security** and click **Open Anyway**.

Or run this once instead of step 2:

```bash
xattr -dr com.apple.quarantine /Applications/Brimbar.app
```

Needs macOS 15 or later. Monitor brightness over the cable needs Apple Silicon.

## Permissions

Brimbar asks only when you turn on a feature that needs it.

| Permission | For |
|---|---|
| Accessibility | Shortcuts, window snapping, cut and paste, scroll direction, brightness and volume keys |
| Screen Recording | Copy text from screen. Read on your Mac, never saved. |
| System Audio Recording | App volume and per-app output. Sound is never recorded or saved. |
| Automation (Finder) | New file in Finder |
| Calendars | Today's events in the notch |

## Build

Open `Brimbar.xcodeproj` in Xcode and run. Builds are signed ad-hoc, so macOS forgets permissions after each rebuild. To keep them, add your own signing identity in `Config/Local.xcconfig` (see `Config/Signing.xcconfig`).

## Thanks

- [MonitorControl](https://github.com/MonitorControl/MonitorControl) for how to talk to monitors over DDC on Apple Silicon.
- [Lunar](https://github.com/alin23/Lunar) for the idea of dimming below zero with gamma.
- [boringNotch](https://github.com/TheBoredTeam/boring.notch) for the trick of reading Now Playing through the system's perl.

## License

MIT
