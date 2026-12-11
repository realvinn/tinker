import AppKit
import TinkerCore

/// The app Per-App Audio's shortcuts act on: the frontmost app, under the settings key the engine
/// files its audio under (`AppIdentityCache`'s rules: the owning app's bundle ID, so a browser's
/// helpers and audio service are the browser, and a web view's GPU process is the app hosting it).
/// It needn't be playing: the saved setting applies from its next sound.
struct FrontAudioApp: Equatable {
    /// The settings key.
    let key: String
    /// The owning app's pid.
    let ownerPID: pid_t
    let name: String
}

/// Finds the `FrontAudioApp`. Tinker is never it (its own sounds aren't controlled): while Tinker
/// is in front (its Settings window, say), the app that was in front before is. That app is noted
/// when Tinker comes forward and forgotten when Tinker steps back, the only moments this observes
/// anything, so it costs nothing at rest and is never stale. Whether AppKit's `willBecomeActive`
/// still sees the app being left in front isn't documented, so failing that, the owner of the
/// frontmost window that isn't Tinker's stands in.
///
/// Main thread only.
final class FrontAudioAppFinder {
    /// The app in front when Tinker came forward, while Tinker is still in front.
    private var before: NSRunningApplication?
    private var observers: [NSObjectProtocol] = []

    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSApplication.willBecomeActiveNotification, object: nil,
                               queue: .main) { [weak self] _ in
                // Not yet switched, usually: the front app is still the one being left. Already
                // switched, it is Tinker, and there is nothing to note.
                guard let front = NSWorkspace.shared.frontmostApplication, !Self.isTinker(front) else { return }
                self?.before = front
            },
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil,
                               queue: .main) { [weak self] _ in
                self?.before = nil   // it only means something while Tinker is in front
            },
        ]
    }

    func stop() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        before = nil
    }

    /// The front app, or nil when there is none but Tinker.
    func current() -> FrontAudioApp? {
        let workspace = NSWorkspace.shared
        if let front = workspace.frontmostApplication, !Self.isTinker(front), !front.isTerminated {
            return Self.identify(front)
        }
        // Tinker is in front: the app it came forward from.
        let candidates = [before, Self.frontWindowOwner(), workspace.menuBarOwningApplication]
        guard let app = candidates.lazy.compactMap({ $0 }).first(where: { !Self.isTinker($0) && !$0.isTerminated })
        else { return nil }
        return Self.identify(app)
    }

    /// The engine's key for `app`: its owner (itself, for any top-level app) by `OwningAppResolver`,
    /// then `AudioSettingsKeys` from the owner's bundle ID.
    static func identify(_ app: NSRunningApplication) -> FrontAudioApp {
        let pid = app.processIdentifier
        let ownerPID = OwningApp.resolver.owner(of: pid)
        let owner = ownerPID == pid ? app : NSRunningApplication(processIdentifier: ownerPID)
        let key = AudioSettingsKeys.key(ownerBundleID: owner?.bundleIdentifier, caBundleID: app.bundleIdentifier,
                                        processName: app.executableURL?.lastPathComponent, pid: pid)
        let name = owner?.localizedName ?? app.localizedName ?? key
        return FrontAudioApp(key: key, ownerPID: ownerPID, name: name)
    }

    /// The regular app owning the frontmost ordinary window (layer 0) that isn't Tinker's: the
    /// window server's front-to-back list keeps the app the user was in just under Tinker's
    /// windows, however AppKit ordered the activation. Owners and layers need no Screen Recording
    /// (only other apps' window titles do). Read only on a press, and only while Tinker is in
    /// front.
    private static func frontWindowOwner() -> NSRunningApplication? {
        guard let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                     kCGNullWindowID) as? [[String: Any]] else { return nil }
        let tinker = ProcessInfo.processInfo.processIdentifier
        for info in infos {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != tinker,
                  let app = NSRunningApplication(processIdentifier: pid),
                  app.activationPolicy == .regular else { continue }
            return app
        }
        return nil
    }

    private static func isTinker(_ app: NSRunningApplication) -> Bool {
        app.processIdentifier == ProcessInfo.processInfo.processIdentifier
    }
}
