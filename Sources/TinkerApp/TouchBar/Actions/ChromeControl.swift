import AppKit
import TouchBarCore

/// Drives Google Chrome from the bar without stealing focus: switch tabs and windows via
/// AppleScript. Verified: front-window `active tab index` cycles cleanly across 28 tabs.
enum ChromeControl {
    private static let bundleId = "com.google.Chrome"
    /// Serial: this is in-process `NSAppleScript`, whose compiler keeps process-global state and
    /// segfaulted when two scripts compiled at once (see `ScriptRunner.runAppleScript`). A fast tab
    /// scrub sends several; one at a time also keeps them in order.
    private static let queue = DispatchQueue(label: "dev.tinker.touchbar.chrome", qos: .userInitiated)

    /// Whether Chrome is the frontmost app — used to gate the Chrome control's touch intent
    /// (`.holdGated` only while Chrome is frontmost, `.brightness` otherwise).
    static var isFrontmost: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleId
    }

    static func toggle() { AppToggle.toggle(.bundleId(bundleId)) }

    static func nextTab(_ completion: @escaping (ChromePosition?) -> Void) { runTab(forward: true, completion) }
    static func previousTab(_ completion: @escaping (ChromePosition?) -> Void) { runTab(forward: false, completion) }
    static func nextWindow(_ completion: @escaping (ChromePosition?) -> Void) { runWindow(forward: true, completion) }
    static func previousWindow(_ completion: @escaping (ChromePosition?) -> Void) { runWindow(forward: false, completion) }

    private static func runTab(forward: Bool, _ completion: @escaping (ChromePosition?) -> Void) {
        let newIndex = forward
            ? "set newIndex to (i mod n) + 1"
            : "set newIndex to ((i + n - 2) mod n) + 1"
        runReturning("""
        tell application "Google Chrome"
          if (count of windows) is 0 then return ""
          set w to front window
          set n to count of tabs of w
          if n is 0 then return ""
          set i to active tab index of w
          \(newIndex)
          set active tab index of w to newIndex
          return (newIndex as text) & "," & (n as text)
        end tell
        """, completion)
    }

    private static func runWindow(forward: Bool, _ completion: @escaping (ChromePosition?) -> Void) {
        // Bring the next/previous Chrome window to the front. Chrome orders windows front-to-
        // back; index 1 is frontmost. Rotate by re-indexing. Windows always rotate the target to
        // front, so a stable per-window index isn't available — report index 1 with the window
        // count; the widget tracks its own ordinal for windows.
        let pick = forward ? "set index of (item 2 of ws) to 1" : "set index of (last item of ws) to 1"
        runReturning("""
        tell application "Google Chrome"
          set ws to windows
          set m to count of ws
          if m < 2 then
            activate
            return ("1," & (m as text))
          end if
          \(pick)
          activate
          return ("1," & (m as text))
        end tell
        """, completion)
    }

    /// Runs `source` on `queue` (never blocking the caller/main thread), parses the
    /// `"index,count"` result via `parseChromePosition`, and delivers it on the main queue.
    /// Delivers `nil` on main if Chrome isn't running or the script errors.
    private static func runReturning(_ source: String, _ completion: @escaping (ChromePosition?) -> Void) {
        queue.async {
            guard NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first != nil else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            var error: NSDictionary?
            let out = NSAppleScript(source: source)?.executeAndReturnError(&error)
            if let error {
                FileHandle.standardError.write(Data("ChromeControl error: \(error)\n".utf8))
            }
            let pos = out?.stringValue.flatMap(parseChromePosition)
            DispatchQueue.main.async { completion(pos) }
        }
    }
}
