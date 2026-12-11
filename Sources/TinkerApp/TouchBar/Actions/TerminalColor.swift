import AppKit
import os
import TouchBarCore

/// Drives Terminal.app's colours via AppleScript. Terminal exposes `background color` and
/// `normal text color` on the front window's current settings as {r,g,b} lists (0…65535); it
/// does NOT expose window opacity/transparency to scripting, so that isn't offered here.
enum TerminalColor {
    /// Sets background AND normal-text colour together in a single AppleScript event — one tap of a
    /// theme swatch applies both at once (cheaper and atomic vs. two `apply(_:to:)` calls).
    static func applyTheme(background: NSColor, text: NSColor) {
        func components(_ color: NSColor) -> (Int, Int, Int) {
            let c = color.usingColorSpace(.sRGB) ?? color
            return (Int((c.redComponent * 65535).rounded()),
                    Int((c.greenComponent * 65535).rounded()),
                    Int((c.blueComponent * 65535).rounded()))
        }
        let (br, bg, bb) = components(background)
        let (tr, tg, tb) = components(text)
        run("""
        tell application "Terminal"
          if it is not running then return
          if (count of windows) is 0 then return
          set background color of current settings of front window to {\(br), \(bg), \(bb)}
          set normal text color of current settings of front window to {\(tr), \(tg), \(tb)}
        end tell
        """)
    }

    /// Runs `command` in Terminal's front window — types it and presses return — via Terminal's
    /// own `do script`, NOT synthesized keystrokes. `KeyPress.type` (CGEvent injection) needs
    /// Accessibility AND is silently swallowed by Terminal's Secure Keyboard Entry, so the
    /// `claude` shortcut kept doing nothing; `do script` goes through the same Automation
    /// permission this menu already uses for colours, which secure input can't block. Falls back
    /// to a new window if none is open (the control only appears while Terminal is frontmost, so
    /// normally there is one).
    static func runCommand(_ command: String) {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        run("""
        tell application "Terminal"
          if it is not running then return
          if (count of windows) is 0 then
            do script "\(escaped)"
          else
            do script "\(escaped)" in front window
          end if
        end tell
        """)
    }

    /// In-process AppleScript run — fast enough to call on every tap without spawning a process
    /// each time.
    ///
    /// The error dictionary used to be captured and never read, which is why the colour controls
    /// could fail in complete silence: if macOS refuses the Apple Event (-1743, Automation
    /// permission missing) the sliders and swatches simply did nothing, with no message anywhere.
    /// `@discardableResult` so existing call sites are unchanged, but the outcome is available to
    /// anything that wants it (see `probe()`).
    /// Runs `source` via the shared `osascript` subprocess, off the main thread.
    ///
    /// This used to be in-process `NSAppleScript`, for latency. Two reasons it isn't any more:
    ///
    /// 1. **It could not obtain permission.** Automation is granted per (app, target app) and the
    ///    grant is requested on first use. The media pollers, which go through `ScriptRunner`'s
    ///    subprocess, successfully prompted for and hold grants for Chrome and Spotify. The
    ///    in-process path never produced a prompt for Terminal — it just returned -1743 forever,
    ///    with no TCC row ever created, so the colour controls could never start working and
    ///    System Settings had no Terminal row to toggle either.
    /// 2. **It was a latent crash.** The rest of the app moved to a subprocess precisely because
    ///    AppleScript keeps process-global, thread-unsafe state: the media pollers segfaulted deep
    ///    in Apple's compiler when two ran at once. This ran `NSAppleScript` on the MAIN thread
    ///    while those pollers ran on their own queues — the exact combination that crashed.
    ///
    /// Detached because a tap must not block the main thread on a subprocess round trip; failures
    /// surface through `ScriptRunner`'s stderr logging and `log`.
    private static func run(_ source: String) {
        scriptQueue.async {
            if ScriptRunner.runAppleScript(source) == nil {
                log.error("AppleScript failed. If this is Terminal colour control, grant Automation in System Settings ▸ Privacy & Security ▸ Automation ▸ Tinker.")
            }
        }
    }

    /// Serialises this widget's scripts so a fast drag can't pile up overlapping osascript runs.
    private static let scriptQueue = DispatchQueue(label: "dev.tinker.app.terminalcolor")

    /// A failed colour script. The app normally runs under launchd, where stderr goes nowhere
    /// reachable, and it can't simply be run from a shell to watch stderr, because that changes the
    /// Apple Event's responsible process to the terminal emulator and TCC then applies ITS
    /// permissions instead of Tinker's. The unified log sees the real app:
    /// `log stream --predicate 'subsystem == "dev.tinker.app" AND category == "terminal-color"'`.
    /// It used to append to ~/.config/mytouchbar/applescript.log, a line per failed swatch tap or
    /// slider step with no cap: the way gesture.log grew to 218 MB.
    private static let log = Logger(subsystem: "dev.tinker.app", category: "terminal-color")

    /// Sends the same Apple Event the colour controls use and prints what macOS said. Automation
    /// permission is granted per (app, target app) — a grant for Chrome says nothing about
    /// Terminal — so this is the authoritative check for "the sliders and swatches do nothing".
    /// Reads a value rather than writing one, so it changes nothing.
    static func probe() {
        // Synchronous on purpose: the probe is a one-shot CLI check, so it waits for the answer
        // rather than using the detached `run` the UI uses.
        let value = ScriptRunner.runAppleScript("""
        tell application "Terminal"
          if it is not running then return "terminal-not-running"
          if (count of windows) is 0 then return "no-window"
          return (background color of current settings of front window) as text
        end tell
        """)
        // Written to stderr, not stdout, so the result survives when the app is launched by
        // launchd (`open --args --terminal-probe`) and stdout goes nowhere. That launch path is
        // the ONLY meaningful one: started from a shell, the responsible process is the terminal
        // emulator, so TCC applies ITS automation rights and the probe passes regardless of
        // whether Tinker itself is allowed.
        let verdict = value.map { "TERMINAL-PROBE OK — Terminal replied: \($0.isEmpty ? "(empty)" : $0)" }
            ?? "TERMINAL-PROBE FAILED — Automation permission for Terminal is missing or refused."
        FileHandle.standardError.write(Data((verdict + "\n").utf8))
        // Also written to a file, because the only meaningful way to run this is via launchd
        // (`open --args --terminal-probe`) — where stdout/stderr go nowhere reachable. Started
        // from a shell instead, the responsible process is the terminal emulator, so TCC applies
        // ITS automation rights and the probe would pass no matter what Tinker is allowed to do.
        let path = (ConfigLoader().fileURL.deletingLastPathComponent())
            .appendingPathComponent("terminal-probe.txt")
        try? verdict.appending("\n").write(to: path, atomically: true, encoding: .utf8)
    }
}
