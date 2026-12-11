# Tinker

Tinker is a macOS menu-bar app that bundles a set of small utilities ("toys") into one app,
one menu-bar icon and one Settings window. Each toy can be switched on or off on its own, and
a toy that is off runs nothing.

## What's in it

| Toy | What it does |
| --- | --- |
| Touch Bar | Replaces the Touch Bar with your own widgets (now playing, visualizer, clock and battery, app buttons, Terminal colours, volume), with a visual editor. |
| Per-App Audio | Per-app volume, mute, and output routing. |
| Sound Devices | Switch outputs and mute every mic by shortcut, keep a preferred mic, and lower the speakers when headphones disconnect. |
| Displays | Brightness and volume for external monitors, over DDC. |
| Dictation | Speak and the words are typed where your cursor is, in any app. **Needs a speech server you run** (see below). |
| Screen Tools | Copy text, scan QR codes and pick colours from anywhere on screen. **Copy Text needs an OCR server you run** (see below). QR codes and colours work without one. |
| Clipboard History | Remembers what you copy, so you can search for an earlier item and paste it. |
| Window Layout | Halves, thirds, quarters and display moves for the focused window, from the keyboard. |
| Always On Top | Pins a live floating copy of any window above the others. |
| Keep Awake | Keeps the Mac awake for a while, until a time, or while an app runs. |
| Quick Actions | One-press system switches: appearance, Finder, the clipboard. |
| Quit Guard | Hold ⌘Q for a moment to quit an app, so a stray press doesn't. |
| Eject Helper | Shows what's blocking a USB eject, or holding a network port, and lets you stop it. |
| Bluetooth Sleep | Turns Bluetooth off while the Mac sleeps and back on when it wakes. |
| System Monitor | CPU, memory, temperature, battery, network and disk, with graphs of the last few minutes. |
| Agent Usage | How much Claude Code and Codex have been used, read from their local logs. |
| Auto Clicker | Clicks repeatedly at the cursor. A shortcut starts and stops it. |
| Clean Mode | Blocks the keyboard and trackpad while you clean them; Touch ID unlocks. Needs a separate helper (see below). |

Everything except Dictation and Copy Text runs on your Mac alone. Tinker ships with **no server
address built in**: the two features that need one say "No dictation server set" or "No OCR
server set" until you add an address in Settings.

## Requirements

- macOS 26 or later. The Touch Bar toy needs a Mac with a Touch Bar.
- Xcode Command Line Tools (`xcode-select --install`) with a Swift 6 toolchain. A full Xcode
  install isn't needed. The package has no third-party dependencies.
- Some features use private Apple frameworks (Touch Bar, display brightness), so a future macOS
  update can break them. `make selfcheck` reports whether those symbols still resolve.

## Build and install

From a clone of this repository:

```sh
make app            # builds build/Tinker.app (runs the lint first)
open build/Tinker.app
```

To keep it, copy `build/Tinker.app` to `/Applications`. Other targets:

| Command | What it does |
| --- | --- |
| `make build` | Release build of the binary only (`swift build -c release`). |
| `make app` | Builds and signs `build/Tinker.app`. |
| `make run` | `make app`, then opens it. |
| `make test` | Runs both test suites (`swift test` and the TouchBarCore harness). The flags are set up for Command Line Tools. |
| `make lint` | The source checks `make build` runs first. |
| `make selfcheck` | Checks that the private symbols Tinker uses still resolve. |
| `make diagnose` | Exercises the Touch Bar action paths and reports what the system did. |
| `make clean` | Removes `.build` and `build`. |

### Signing

macOS ties permission grants (Accessibility, Screen Recording and so on) to the app's code
signature. With an ad-hoc signature every rebuild looks like a new app, so you would have to grant
permissions again after each build.

- **Quick start:** do nothing. If there's no "Tinker Local" certificate in your keychain,
  `make app` signs ad-hoc (`CODESIGN_ID=-`).
- **Recommended if you rebuild often:** create a self-signed code-signing certificate named
  `Tinker Local` once (Keychain Access › Certificate Assistant › Create a Certificate…, Identity
  Type "Self Signed Root", Certificate Type "Code Signing"). `make app` picks it up automatically,
  and permissions then survive rebuilds.
- Any other identity: `make app CODESIGN_ID="Your Identity"`.

### Clean Mode helper (optional)

Clean Mode's input lock runs in a separate program, `cleanmode`, which is **not part of this
repository**. If you have its source, `make app CLEANMODE_SRC=/path/to/cleanmode` builds it and puts
it inside the app. Tinker also looks for an installed copy in `~/bin`, `/usr/local/bin` and
`/opt/homebrew/bin`. Without it, everything else works and Clean Mode explains that the helper is
missing.

## First run

1. Open Tinker. It has no Dock icon; look for the wrench-and-screwdriver icon in the menu bar.
2. On first launch Tinker switches on a starter set of lightweight toys. Open **Settings…** (⌘,
   from the menu) to switch toys on or off, set their options, and choose keyboard shortcuts.
   Shortcuts start unassigned; where a toy offers it, "Use Recommended Shortcuts" fills in a
   suggested set.
3. Grant permissions when a toy asks. Tinker only asks while a toy that needs the permission is
   on. Settings › **Permissions** shows each one, which toys use it, and what macOS currently
   says, with a button to open the right System Settings page:
   - **Accessibility:** Window Layout, Touch Bar, Quick Actions, Always On Top, Auto Clicker,
     Clipboard History (pasting), Dictation (typing the text).
   - **Screen Recording:** Always On Top and Screen Tools.
   - **System Audio Recording:** Per-App Audio (and the Touch Bar visualizer).
   - **Microphone:** Dictation, only while you're dictating.
   - The page also covers clipboard, Bluetooth and Automation access (Automation is for
     controlling Music, Spotify, Safari, Chrome, Terminal, Finder and System Events from the Touch
     Bar and Quick Actions).
4. If you use Dictation or Copy Text, set up the servers below.

## Servers for Dictation and Copy Text

Neither feature recognises anything on the Mac. Each one sends audio or an image to a server **you
run and choose**, only while you're using it, and keeps nothing. Use a machine on your own network
or behind your own HTTPS front end.

### Dictation: streaming speech-to-text over WebSocket

**Settings › Dictation › Speech Server**: enter a `ws://` or `wss://` URL, e.g.
`ws://192.0.2.10:8765/stream` or `wss://server.example.com/stream`, then press **Test**.

The server needs to speak this protocol (JSON text messages plus binary audio):

```text
→ {"type":"start","sample_rate":16000,"channels":1}             first, as text
← {"type":"ready","engine":"…"}                                  or {"type":"error","error":"…"}
→ binary frames: 16 kHz mono, little-endian Int16 PCM
← {"type":"partial","revision":3,"text":"…","t0":3.56}           live guess for the open segment
← {"type":"final","seq":1,"text":"…","t0":3.56,"t1":6.32}        a settled segment
→ {"type":"stop"}
← {"type":"final",…}                                              for any open segment, then
← {"type":"flushed"}                                              and the server closes the socket
```

A partial replaces the previous partial for its segment. A final never changes. Errors are
`{"type":"error","error":"message","recoverable":false}`. The text is inserted when you finish
dictating, typed or pasted (your choice in Settings).

### Copy Text: OCR over HTTP

**Settings › Screen Tools › Text recognition**: enter the server's base URL, e.g.
`http://your-server:8000`, `https://server.example.com`, or a bare `192.0.2.10:8000` (taken as
`http://`). A path is kept, so a server behind a reverse proxy at `/ocr-api` works. Press
**Test** to check it.

Tinker calls two endpoints under that base:

```text
GET  {base}/health   → 200 {"ok": true, "model": "…", "backend": "…", "device": "…"}
POST {base}/ocr      body: the PNG bytes, Content-Type: image/png
     → 200 {"markdown": "the recognised text"}
       502 {"error": "ocr_empty"}                  no text found (not treated as a failure)
       4xx/5xx {"error": "code", "hint" or "detail": "…"}   shown in the HUD as the reason
```

The whole reply text goes in `markdown`, either plain lines or Markdown. Tinker sends no
authentication header.

## Troubleshooting

- **"No dictation server set" / "No OCR server set":** add the address in that toy's Settings
  page (see above).
- **"The … server is down":** the server isn't running, the address or port is wrong, or this Mac
  isn't on a network that reaches it. **Test** in Settings checks the address you entered.
- **Plain `http://` or `ws://` to a full domain name is refused:** macOS blocks unencrypted
  connections to full domain names (it allows them for IP addresses and short host names). Use
  `https://` / `wss://`, or the IP address.
- **Certificate errors:** an `https://`/`wss://` address has to use the name on the server's
  certificate, usually the full domain name rather than a short name.
- **A permission is granted but the feature still says it isn't:** the app was rebuilt with a new
  ad-hoc signature. Remove Tinker from that list in System Settings › Privacy & Security, add it
  again, or set up the `Tinker Local` certificate (see Signing).
- **Touch Bar buttons for Terminal, Music or Spotify do nothing:** allow Tinker under System
  Settings › Privacy & Security › Automation.
- **Touch Bar layout:** it's stored in `~/.config/mytouchbar/items.json` (created on first run
  from `Resources/default-items.json`). The Touch Bar editor writes the same file.
  Delete the file to get the default layout back.
- **Logs:** Tinker logs under the subsystem `dev.tinker.app`:
  `log stream --predicate 'subsystem == "dev.tinker.app"'`.

## License

MIT, see [LICENSE](LICENSE). Bundled icons keep their own licence in `Resources/icons/LICENSE`.
