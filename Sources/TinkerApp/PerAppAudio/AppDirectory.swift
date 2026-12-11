import AppKit
import TinkerCore

/// Icons and names of apps by settings key (the owning app's bundle ID), for the mixer's rows and
/// the skip list. The engine names the apps it lists; this covers the rest (a pinned app that
/// isn't running, a skip-list entry) and every icon.
///
/// Main thread only, and only asked while the mixer or Settings shows. Each key costs one
/// LaunchServices lookup per launch, hits and misses both remembered; a running app's icon comes
/// from its process first, so a helper-hosted or command-line owner still gets one.
@MainActor
final class AppDirectory {
    static let shared = AppDirectory()

    private var icons: [String: NSImage] = [:]
    /// Keys whose lookup found nothing, with the pid it was tried with: a new pid is tried again.
    private var misses: [String: Int32?] = [:]
    private var names: [String: String] = [:]
    private var installed: [String: Bool] = [:]

    /// The app's icon: its running process's, else its bundle's on disk; nil for a key with no app
    /// behind it (`systemsoundserverd`, a command-line tool), which the row draws as a symbol.
    func icon(key: String, pid: Int32?) -> NSImage? {
        if let icon = icons[key] { return icon }
        if let tried = misses[key], tried == pid { return nil }
        var icon: NSImage?
        // A process with no bundle would get the generic executable icon: the symbol reads better.
        if let pid, let app = NSRunningApplication(processIdentifier: pid), app.bundleIdentifier != nil {
            icon = app.icon
        }
        if icon == nil, misses[key] == nil, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: key) {
            icon = NSWorkspace.shared.icon(forFile: url.path)
        }
        if let icon {
            icons[key] = icon
            misses[key] = nil
        } else {
            misses[key] = .some(pid)
        }
        return icon
    }

    /// Whether an app with this bundle ID is installed (LaunchServices knows where it is).
    func isInstalled(key: String) -> Bool {
        if let known = installed[key] { return known }
        let found = NSWorkspace.shared.urlForApplication(withBundleIdentifier: key) != nil
        installed[key] = found
        return found
    }

    /// A name for an app the engine isn't listing: the installed app's, else the skip list's own
    /// name for it, else the key itself.
    func name(key: String) -> String {
        if let cached = names[key] { return cached }
        let name: String
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: key) {
            name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        } else {
            name = AudioBypassList.defaultName(for: key) ?? key
        }
        names[key] = name
        return name
    }
}
