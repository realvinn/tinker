import AppKit
import TouchBarCore

/// Show-or-hide toggle for an app that returns you to where you were.
///
/// First press brings the app forward, remembering whichever app (and therefore Space /
/// desktop) was frontmost. Pressing again — while the app is frontmost — reactivates that
/// remembered app, so macOS switches you back to the Space you came from, rather than just
/// hiding and landing on some arbitrary app. Launches the app if it isn't running.
enum AppToggle {
    /// The app that was frontmost when we activated a given target, so we can return to it.
    /// Held as the NSRunningApplication itself, NOT a pid: a pid can be recycled to an
    /// unrelated app after the original quits, and NSRunningApplication reports isTerminated.
    private static var returnTo: [String: NSRunningApplication] = [:]

    static func toggle(_ target: OpenAppTarget) {
        let key = keyString(for: target)
        let frontmost = NSWorkspace.shared.frontmostApplication

        guard let app = runningApp(for: target) else {
            // Not running: remember where we are, then launch.
            if let frontmost { returnTo[key] = frontmost }
            GestureLog.log("toggle \(key): not running -> launch")
            launch(target)
            return
        }

        // "Shown" means frontmost AND actually on screen. An app whose only window is minimized
        // to the Dock is frontmost yet invisible (this is the "pressed Claude, nothing happened"
        // case) — treat that as hidden so the press RESTORES it rather than toggling off. Reading
        // window state needs Accessibility permission; without it, fall back to plain isActive.
        let shown = AXIsProcessTrusted() ? (app.isActive && hasUnminimizedWindow(of: app)) : app.isActive
        GestureLog.log("toggle \(key): active=\(app.isActive) shown=\(shown) ax=\(AXIsProcessTrusted())")

        if shown {
            // Toggle off: go back to the app we came from, if it's still around.
            if let previous = returnTo[key], !previous.isTerminated {
                bringForward(previous)
            } else {
                let hid = app.hide()
                GestureLog.log("toggle \(key): hide -> \(hid)")
            }
            returnTo[key] = nil
        } else {
            // Toggle on / restore: remember the current app so we can return to its Space later.
            if let frontmost, frontmost.processIdentifier != app.processIdentifier {
                returnTo[key] = frontmost
            }
            app.unhide()   // in case it was hidden with ⌘H
            bringForward(app)
            // One read of the window list for both steps below: each read is a synchronous round
            // trip into the other app on the main thread (capped at 0.35 s by the AX timeout), so
            // an unresponsive Electron app cost that per read. Activation creates no windows, so
            // the one list serves both.
            if AXIsProcessTrusted() {
                let windows = axWindows(of: app)
                restoreMinimizedWindows(windows)   // activation alone never lifts a window out of the Dock
                // Activation also never REOPENS an app whose windows were all closed (Claude/Discord
                // keep running windowless): the app becomes active but shows nothing, which reads as
                // a dead button. Only a LaunchServices open sends the reopen event that makes such
                // apps create a window. Window state needs Accessibility; without it, don't guess.
                if windows.isEmpty {
                    GestureLog.log("toggle \(key): windowless -> LaunchServices reopen")
                    if let url = app.bundleURL { openViaLaunchServices(url) }
                }
            }
        }
    }

    /// Brings a running app forward. `activate()` can be silently refused (it returns false)
    /// under cooperative activation, so capture the result and fall back to a LaunchServices
    /// open, which activates on the system's own authority.
    private static func bringForward(_ app: NSRunningApplication) {
        let ok = app.activate()
        GestureLog.log("activate \(app.bundleIdentifier ?? app.localizedName ?? "?") -> \(ok)")
        if !ok, let url = app.bundleURL {
            openViaLaunchServices(url)
        }
    }

    private static func openViaLaunchServices(_ url: URL) {
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
            if let error {
                GestureLog.log("open \(url.lastPathComponent) failed: \(error.localizedDescription)")
                FileHandle.standardError.write(Data("open \(url.path) failed: \(error)\n".utf8))
            }
        }
    }

    /// AXWindows for the app, or [] when Accessibility isn't granted / the app exposes none.
    private static func axWindows(of app: NSRunningApplication) -> [AXUIElement] {
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return [] }
        return windows
    }

    /// Whether the app has at least one window that is NOT minimized to the Dock.
    private static func hasUnminimizedWindow(of app: NSRunningApplication) -> Bool {
        axWindows(of: app).contains { window in
            var minimized: CFTypeRef?
            AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized)
            return (minimized as? Bool) != true
        }
    }

    /// Lifts every minimized one of the app's windows back out of the Dock (AXMinimized = false).
    private static func restoreMinimizedWindows(_ windows: [AXUIElement]) {
        for window in windows {
            var minimized: CFTypeRef?
            if AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized) == .success,
               (minimized as? Bool) == true {
                AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            }
        }
    }

    private static func keyString(for target: OpenAppTarget) -> String {
        switch target {
        case .bundleId(let id): return "id:\(id)"
        case .path(let path): return "path:\(path)"
        }
    }

    private static func runningApp(for target: OpenAppTarget) -> NSRunningApplication? {
        switch target {
        case .bundleId(let id):
            return NSRunningApplication.runningApplications(withBundleIdentifier: id).first
        case .path(let path):
            let wanted = URL(fileURLWithPath: path).standardizedFileURL
            return NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL == wanted }
        }
    }

    private static func launch(_ target: OpenAppTarget) {
        switch target {
        case .bundleId(let id):
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
                FileHandle.standardError.write(Data("No app for bundle id: \(id)\n".utf8))
                return
            }
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        case .path(let path):
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init())
        }
    }
}
