# ppmute

[![License](https://img.shields.io/badge/license-MIT-blue.svg)](https://opensource.org/licenses/MIT)
[![macOS](https://img.shields.io/badge/macOS-11.0+-green.svg)](https://developer.apple.com/macos/)

Small menu-bar utility that turns the **Play/Pause** media key into **Zoom mute/unmute** — with audible confirmation so you can hear whether you just went muted or unmuted without looking at the screen.

Made for the case where you're away from the computer during a meeting, wearing wired/USB headphones with a play/pause button, and want to un-mute yourself to speak without walking back.

## What it does

While interception is enabled:

1. Press Play/Pause on your keyboard or wired inline remote.
2. ppmute reads Zoom's `Meeting` menu via the macOS Accessibility API to see whether you're currently muted.
3. If you're in a Zoom meeting, ppmute posts `⌃⇧⌘A` (Zoom's default mute shortcut) and plays a distinct sound:
   - **Basso** (low thud) → you just went **muted**
   - **Tink** (bright, higher) → you just went **unmuted**
4. If you're **not** in a Zoom meeting, the key passes through unchanged and media apps behave normally.
5. macOS is prevented from auto-launching Music.app on the Play key (we claim the Now Playing role while intercept is on, without registering as a remote-command consumer).

Toggle interception globally with **F5**, or from the menu bar / Dock menu.

## What it doesn't do

- **No Bluetooth AVRCP support.** Real Bluetooth headphones deliver play/pause through a system-wide "Now Playing" channel that's single-slot; making that work reliably requires stealing the role from Music/Spotify/browsers, which is fragile. Only the wired/keyboard path is supported.
- **Zoom desktop app only.** Zoom-in-a-browser isn't controllable this way.
- **English Zoom menu only.** The menu-item title match is against the English strings (`Mute Audio` / `Unmute Audio`).

## Requirements

- macOS 11.0 (Big Sur) or later
- Xcode command-line tools (for `swiftc`)

## Install

```bash
make install     # builds and copies to /Applications
```

First launch will prompt for Accessibility permission — grant it in **System Settings → Privacy & Security → Accessibility**. The same permission is used for both intercepting the media key and reading Zoom's menu.

Note: every rebuild produces a new ad-hoc-signed binary, and macOS may drop the Accessibility grant. If ppmute stops responding after a rebuild, re-toggle its entry in Accessibility settings.

## Usage

- **F5** — toggle interception on/off globally.
- **Menu bar icon** — click to see current state, current Zoom state, and a manual toggle.
- **Dock icon** — right-click for Toggle / Quit.

## Uninstall

```bash
make uninstall
```

Then remove ppmute from **System Settings → Privacy & Security → Accessibility**.

## Logs

```bash
log stream --info --style compact --predicate 'subsystem == "com.ppmute"'
```

Or just run the binary directly for stdout logging:

```bash
/Applications/ppmute.app/Contents/MacOS/ppmute
```

Interesting log categories: `tap` (event tap), `zoom` (pre/post state), `send` (synthetic shortcut), `press` (dedupe), `mpr` (Now Playing sink), `hotkey` (F5), `state` (enabled/disabled).

## How it works

- **CGEventTap** on the session-tap catches the NX aux-control Play/Pause event.
- **Accessibility API** walks Zoom's menu bar → `Meeting` → the mute/unmute row and reads the item's title to determine current state. The title reflects the *action* the item would take (Apple convention), so `"Mute Audio"` in the menu means you're currently unmuted.
- The synthetic shortcut is posted with `CGEvent(keyboardEventSource:virtualKey:keyDown:)` and modifier flags `⌃⇧⌘`.
- Post-toggle state is predicted by inversion of the confirmed pre-toggle state — reading Zoom's menu title *after* the toggle turned out to be unreliable, because macOS refreshes menu titles lazily. A background sanity check still polls AX and logs a warning if it ever disagrees.
- `MPNowPlayingInfoCenter` is claimed while intercept is on, with no-op `MPRemoteCommand` targets on play/pause. The targets exist purely to satisfy `rcd` (macOS's remote-control daemon) so it stops trying to launch Music when the key fires; the tap does all the real work.

## License

MIT — see [LICENSE](LICENSE).
