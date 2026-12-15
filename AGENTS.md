# Backdrop

macOS app (macOS 26+, built on 27.2) that plays your own videos on the desktop and lock screen. Swift 6.4 toolchain in Swift 5 mode, SwiftPM, no dependencies, ad-hoc signed.

## Commands

- Build and install to /Applications: `./build.sh`
- Build only: `./build.sh --no-install`
- Test: `swift test`
- Run without the window: `Backdrop import <file> <title>`, `Backdrop lock <title>`, `Backdrop reset` (quit Backdrop first because these commands update `library.json`)

## How it works

- **Desktop** (`DesktopPlayer.swift`): a borderless window behind the icons on each display, looping a silent hardware HEVC copy sized for the largest connected display, made when a video is first chosen for the desktop. The "Optimize for this display" setting turns this off and plays the original. The original plays while a copy is being made and if encoding fails. macOS has one wallpaper for both desktop and lock screen, so without this window the desktop shows the lock screen video's still frame. Pausing keeps the last frame visible. The window is opaque with the video's thumbnail behind the player, so a gap never shows the lock screen's wallpaper. Don't tear down the player while paused: that caused visible swaps.
- **Library and settings**: open Backdrop from Applications even with its menu bar icon hidden. Add videos with Add Videos… or by dropping them into the library. Desktop copies are stored under `~/Library/Application Support/Backdrop/Desktop` and removed with their library video.
- **Icon**: `Assets/Backdrop.png` is the 1024 px master. `build.sh` packages `Assets/Backdrop.icns`. The menu bar icon is drawn in `MenuBarIcon.swift`.
- **Staying alive** (`KeepAlive.swift`): opening the app hands over to a copy run by launchd (`~/Library/LaunchAgents/local.backdrop.plist`), which restarts it if killed. Quit stays quit.
- **Lock screen** (`LockScreen.swift`): private macOS behaviour, not public API. Apple's aerial player is pointed at our copy of its catalog (`AerialManifestLocalPathOverride` and `AerialManifestForceLocal` in `com.apple.wallpaper.aerial`), and the video is selected in `~/Library/Application Support/com.apple.wallpaper/Store/Index.plist`. Works without Backdrop running. A macOS update may break it.
- **Encoding** (`AerialEncoder.swift`): the aerial player needs HEVC Main 10 with temporal layers.

## Rules

- Never edit Apple's `aerials/manifest/entries.json`. Write only to our own catalog copy.
- Files in `aerials/videos` need the `SourceURL` attribute to match the catalog URL, or macOS tries to re-download them.
- `~/Library/Application Support/Backdrop/Index.before-backdrop.plist` is the wallpaper store from before first use. Don't overwrite it.
- To debug: `log show --last 5m --info --debug --predicate 'process == "WallpaperAerialsExtension"'`. "Could not obtain ML enhancement result" is harmless.
