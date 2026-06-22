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

## Spotify Web API

The menu bar display still works through AppleScript. The popover can also use
the Spotify Web API for richer details.

To enable it:

1. Create an app in the Spotify Developer Dashboard.
2. Add this Redirect URI to the Spotify app:

```text
nowplayingbar://spotify-callback
```

3. Open the NowPlayingBar popover.
4. Choose the gear button to open settings.
5. Paste the Spotify Client ID and choose `Connect`.

NowPlayingBar uses Authorization Code with PKCE. The Client ID is stored in
`UserDefaults`; Spotify access and refresh tokens are stored in Keychain with
the Client ID and authorization scopes that issued them.

Spotify refresh tokens are not permanent: Spotify's Dashboard-issued refresh
tokens expire after 6 months. NowPlayingBar refreshes the hourly access token
automatically until that happens, then shows `Reconnect required: Spotify
session expired` instead of silently falling back to `Not connected`.

New Spotify API features may add scopes. If settings shows `Reconnect required:
Spotify permissions updated`, choose `Reconnect` once so Spotify can grant the
new permissions.

## Spotify Controls

Click the menu bar item to open the popover. It shows:

- Track title
- Artist
- Album
- Playback state
- Small album artwork in the menu bar when Spotify exposes an artwork URL
- A track-change celebration with a green flash, sweeping shine, artwork bounce,
  sliding title, and small light particles
- Full album artwork backdrop with bottom HUD-style overlaid playback controls
- Larger clickable album artwork in the popover
- Circular material playback and utility buttons
- Playback progress when Spotify Web API is connected
- Shuffle and repeat state when Spotify Web API is connected
- Track popularity, release year, and explicit status when Spotify Web API is connected
- Artist image, genres, follower count, and popularity when Spotify Web API is connected
- Genre Tags and an Artist Orbit of related artists when Spotify Web API is connected
- Saved track and followed artist state, with compact toggle buttons
- Saving tracks and checking followed artists use Spotify's `/me/library`
  endpoints. Older track-specific and follow-specific endpoints are deprecated
  by Spotify; artist follow/unfollow keeps a legacy fallback for compatibility.
- Icon buttons for Play/Pause, Next Track, and Previous Track
- A square album-art popover with playback controls and utility buttons overlaid on top of the artwork
- Icon buttons for opening Spotify and settings
- Settings window for Spotify API, refresh, menu bar width options, and quitting the app

## Implementation Notes

- `NSStatusItem` is used so the menu bar item can show both artwork and text.
- SwiftUI is used for the popover content.
- Spotify is polled every 2 seconds.
- Spotify data and controls are handled through `NSAppleScript`.
- Spotify Web API enrichment is handled through PKCE auth and Keychain-stored tokens.
- The menu bar item keeps the configured width instead of shrinking with each title.
- Text scrolls when its measured width is wider than the available title area.
