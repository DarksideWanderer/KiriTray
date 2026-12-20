# KiriTray for macOS

English · [简体中文](README.zh-CN.md) · [Build](#build-from-source) · [Shortcuts](#quick-reference) · [Report an issue](https://github.com/DarksideWanderer/KiriTray/issues)

KiriTray brings everyday Mac tools to the menu bar, Finder and the Dock. Right-click to create a file, press ⌥Tab to switch windows, or press ⌃⌥A to capture an area. Return copies the screenshot and Space saves it.

![KiriTray Finder actions and menu bar dashboard with sample data](docs/preview-en.png)

**Apple Silicon · macOS 15+ · Apache-2.0** · [Download v0.3.0 DMG and SHA-256 checksum](https://github.com/DarksideWanderer/KiriTray/releases/tag/v0.3.0)

**This prerelease uses an ad hoc signature and has not been notarized by Apple.** macOS may block it. Verify the download against the checksum on the release page and review [Apple’s guidance](https://support.apple.com/en-us/102445) before deciding whether to open it. You can also build from source below.

Quit any running copy, open the disk image, drag KiriTray to Applications, eject the image and launch KiriTray from Applications. Enable the Finder extension separately if you use the context menu. Grant permissions only for features you turn on. Locally signed upgrades may require renewed consent.

## Build from source

Use an Apple Silicon Mac running macOS 15 or later with Swift 6.1 and the macOS 15 SDK from Xcode or Command Line Tools. The build generates the app icon and signs the bundle locally.

```sh
Scripts/build-app.sh --preview
open .build/preview/KiriTray.app
```

Preview builds skip Finder extension registration. To use the native Finder menu, quit the preview, run `Scripts/build-app.sh`, then `open dist/KiriTray.app`. The script replaces the previous app in the output directory and registers the extension. Enable the extension in System Settings. Both builds use the same bundle identifier.

**Upgrading from TAIO (ToolsAllInOne)?** Quit the old app before launching KiriTray. Both builds share settings and the same bundle ID. Keep only one installed copy. Custom capture folders stay unchanged. For default saves, an existing `TAIO` folder in Pictures or Movies stays in use until a `KiriTray` folder exists there.

## Modules

Open **Settings → Modules** to pause or restart individual XPC services, inspect their activity and manage background features. Stopping a service cancels its tasks until you restart the service or reopen KiriTray. Restarting does not replay tasks. The [architecture notes](docs/TAIO-outline.md) list which operations still run in the main app.

## Language

KiriTray follows the preferred languages in macOS. Choose **KiriTray → Settings → General → Interface language** to override it for KiriTray. English, 简体中文, 繁體中文, 日本語 and 한국어 are available. Quit and reopen KiriTray to apply the change to windows, panels and Finder menus. macOS chooses the language for permission prompts. Titles and commands from other apps keep their original wording.

## Quick reference

| Tool | How to use it |
| --- | --- |
| Screenshot | Press ⌃⌥A to freeze the screen, then click a window or drag a region. Enter copies, Space saves and F selects the full screen. The default folder is `~/Pictures/KiriTray`. |
| Scrolling capture | Choose **Scroll** to unfreeze the selection. Scroll down manually or choose **Auto-scroll**. |
| Recording | Press ⌃⌥R, select a region and set resolution, frame rate, countdown and stop time. Press the shortcut again to stop. |
| iDock and iTab | Hover over a Dock icon to pick a window. Hold ⌥ and press Tab or ⇧Tab to cycle. Release ⌥ to switch or press Esc to cancel. |
| FlyKey and iCopy | Once enabled, double-tap ⌘ to see system and app shortcuts. Press ⌥⌘V for clipboard history. |
| iBar | Arrange icons and assign visibility groups. Auto-arrange restores saved positions after manual changes. |
| Audio | Click the menu bar speaker and enable the mixer once. Compatible apps join the mixer during playback and keep their settings afterward. Disable individual apps or the entire mixer. |
| Finder | Right-click to create a file, copy a path or compress a selection. Try ⇧ + right-click in iCloud Drive or network folders if the native menu is missing. |
| Files and apps | Explore disk usage and inspect files associated with an app. Browse caches, logs and temporary files by category and app. Review recommendations separately from protected files before confirming a move to the Trash. |
| System | Check resource usage, configure quit rules and manage permissions and power settings. |

## Archives

Standard ZIP, encrypted ZIP and standard 7Z use system components. ZIP encryption protects file contents with AES-256. File names stay visible. Enter the password in Archives or Archive options. KiriTray clears the field when you submit the task.

Encrypted 7Z, hidden file names and split volumes require 7-Zip. With Homebrew, run `brew install sevenzip`. Set part size to 0 for a single archive. For a split archive, keep all volumes together in `example.7z.parts` and open only `example.7z.001`. Creating RAR archives requires `rar`. GIF conversion requires `ffmpeg`.

## Temperatures

The default menu bar meter shows CPU usage and temperature. Choose CPU Temperature from the display menu for a smaller meter. Open the panel to see GPU and battery temperatures. KiriTray shows the hottest available reading for each component, refreshed about every four seconds. Sensor support varies by Mac. Missing readings appear as a dash. No administrator access is required.

## Permissions and data

- Click the hand icon in the toolbar for the current tool’s permissions and settings paths. Reading the guide does not request access.
- If you just granted App Management, retry the move. You can also choose **Move to Trash with Finder** and follow the system prompts for Finder control or administrator approval, or press ⌘⌫ manually in Finder. When both are selected, KiriTray confirms the app has moved to the Trash before moving related files. App removal does not require Full Disk Access.
- Window controls, menu reading, shortcuts and the fallback Finder menu may require Accessibility, Input Monitoring or Automation. Check **Permissions** for details.
- Capture and previews require Screen Recording. The mixer processes app audio locally using system audio recording access and does not save recordings. Microphone recording requires separate permission.
- Clipboard history stays on your Mac. Pause it or exclude apps as needed. Remote monitoring uses an HTTP URL with a token. Enable it only on a trusted network and keep the URL private.
- Keeping a Mac awake with the lid closed requires an administrator-authorized helper. Review the power settings before enabling it.

[Architecture and limitations (中文)](docs/TAIO-outline.md) · [Testing (中文)](docs/TESTING.md) · [Apache-2.0](LICENSE) · [Notice](NOTICE)
