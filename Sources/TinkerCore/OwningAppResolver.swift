import Foundation

/// Finds the app a process belongs to, so a helper's audio can be credited to the app the user
/// knows: Chrome's audio service to Chrome, `com.apple.WebKit.GPU` to Safari or whichever app
/// hosts the web view, an Electron renderer to its app.
///
/// - A top-level app (an `.app` bundle not nested inside another bundle) owns itself, whoever
///   started it. macOS makes the launcher responsible for anything it starts directly, so an app
///   run from Terminal (`/Applications/Spotify.app/Contents/MacOS/Spotify`), by Xcode or by a
///   launcher would otherwise be credited to that launcher, and its saved settings moved there.
/// - Otherwise the *responsible* process macOS records for everything launched on another's
///   behalf (XPC services, helpers, tools started from a terminal). That lookup is private
///   (`responsibility_get_pid_responsible_for_pid`, found at runtime), so it is injected and may
///   be missing.
/// - Without it, the nearest top-level app among the process's ancestors, at most
///   `maxParentHops` levels up, stopping at launchd; else the process itself.
///
/// The lookups are injected so the rules are testable; TinkerApp supplies the real ones.
public struct OwningAppResolver {
    /// Parent levels the fallback walk climbs before giving up (the process owns itself then).
    public static let maxParentHops = 6

    /// The responsible pid, or nil when the lookup is unavailable or fails.
    public let responsiblePID: (Int32) -> Int32?
    /// The parent pid, or nil when unknown.
    public let parentPID: (Int32) -> Int32?
    /// Whether the pid is a top-level app (`isTopLevelApp(executablePath:)`), not a helper, an XPC
    /// service or a command-line tool.
    public let isTopLevelApp: (Int32) -> Bool

    public init(responsiblePID: @escaping (Int32) -> Int32?,
                parentPID: @escaping (Int32) -> Int32?,
                isTopLevelApp: @escaping (Int32) -> Bool) {
        self.responsiblePID = responsiblePID
        self.parentPID = parentPID
        self.isTopLevelApp = isTopLevelApp
    }

    /// The owning app's pid: the process itself when it is a top-level app; else the responsible
    /// process when macOS knows one; else the nearest top-level app among its ancestors; else the
    /// process itself.
    public func owner(of pid: Int32) -> Int32 {
        if isTopLevelApp(pid) { return pid }
        if let responsible = responsiblePID(pid), responsible > 1 { return responsible }
        var current = pid
        var hops = 0
        while true {
            if isTopLevelApp(current) { return current }
            guard hops < Self.maxParentHops, let parent = parentPID(current),
                  parent > 1, parent != current else { return pid }
            current = parent
            hops += 1
        }
    }

    /// Bundle extensions a helper app can sit inside.
    private static let bundleExtensions: Set<String> = [
        "app", "framework", "xpc", "appex", "bundle", "plugin", "systemextension", "kext",
    ]

    /// Whether an executable is the main binary of a top-level app: `<name>.app/Contents/MacOS/`
    /// with no bundle around that `.app`. `/Applications/Spotify.app/Contents/MacOS/Spotify` is;
    /// Chrome's `Google Chrome Helper.app` (inside `Google Chrome.app`), Discord's helper apps, the
    /// `Python.app` inside `Python.framework`, `com.apple.WebKit.GPU.xpc` and `/usr/bin/afplay`
    /// are not. From the path alone, so it costs no LaunchServices round trip.
    public static func isTopLevelApp(executablePath path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 4, parts[parts.count - 2] == "MacOS", parts[parts.count - 3] == "Contents",
              parts[parts.count - 4].hasSuffix(".app") else { return false }
        return !parts.dropLast(4).contains { part in
            guard let dot = part.lastIndex(of: "."), dot != part.startIndex else { return false }
            return bundleExtensions.contains(part[part.index(after: dot)...].lowercased())
        }
    }
}
