# NowPlayingBar

NowPlayingBar is a small macOS SwiftUI menu bar app that shows the currently playing Spotify track.

The menu bar text is:

```text
♪ Artist - Track Title
```

If Spotify is closed, it shows `Spotify not running`. If Spotify is open but not playing, it shows `Not playing`.

## Requirements

- macOS 14 or later
- Xcode command line tools
- Spotify for macOS

## Build and Run

From this folder:

```sh
make run
```

This builds a release binary with Swift Package Manager, wraps it in a small `.app` bundle, and opens it.

The app bundle will be created at:

```text
.build/release/NowPlayingBar.app
```

You can also build without launching:

```sh
make build
```

## Install as a Mac App

To copy the app into `/Applications` and launch it:

```sh
make install
```

Installed app path:

```text
/Applications/NowPlayingBar.app
```

To remove the installed app:

```sh
make uninstall
```

## AppleScript and macOS Permissions

NowPlayingBar uses AppleScript / Apple Events to read and control Spotify.

The first time the app talks to Spotify, macOS may ask whether NowPlayingBar is allowed to control Spotify. Allow it.

If you deny the permission, enable it later from:

```text
System Settings > Privacy & Security > Automation > NowPlayingBar > Spotify
```

The app includes `NSAppleEventsUsageDescription` in `Info.plist`, which is required for this permission prompt.

## Spotify Controls

Click the menu bar item to open the popover. It shows:

- Track title
- Artist
- Album
- Playback state
- Small album artwork in the menu bar when Spotify exposes an artwork URL
- Larger album artwork in the popover
- Icon buttons for Play/Pause, Next Track, and Previous Track
- Refresh
- Quit

## Implementation Notes

- `NSStatusItem` is used so the menu bar item can show both artwork and text.
- SwiftUI is used for the popover content.
- Spotify is polled every 2 seconds.
- Spotify data and controls are handled through `NSAppleScript`.
- Long menu bar text is truncated to keep the status item reasonable.
