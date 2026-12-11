import AppKit
import CoreAudio
import Darwin
import TinkerCore

/// Who a process belongs to, as far as per-app audio is concerned.
struct AppIdentity: Equatable {
    /// The settings key: the owning app's bundle ID (`AudioSettingsKeys`).
    let key: String
    /// Keys the app's settings may still be saved under from before owner keys, for migration.
    let legacyKeys: [String]
    /// The owning app's pid (the process itself when it owns itself).
    let ownerPID: pid_t
    /// `systemsoundserverd`, which plays alerts to the sound-effects device rather than the
    /// default output.
    let isSystemSounds: Bool
    /// The executable's name ("" when unreadable).
    let processName: String
    /// Resolved on first use (a LaunchServices lookup), then cached.
    var name: String?
}

/// The system side of `OwningAppResolver`.
enum OwningApp {
    static let resolver = OwningAppResolver(responsiblePID: responsiblePID, parentPID: parentPID,
                                            isTopLevelApp: isTopLevelApp)

    /// `responsibility_get_pid_responsible_for_pid`: private, exported by libsystem and working on
    /// macOS 27.0 (it maps Chrome's audio helper to Chrome and `com.apple.WebKit.GPU` to its host
    /// app). Looked up at runtime so its absence only disables the shortcut.
    private static let responsibility: (@convention(c) (pid_t) -> pid_t)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
    }()

    private static func responsiblePID(_ pid: Int32) -> Int32? {
        responsibility.map { $0(pid) }
    }

    private static func parentPID(_ pid: Int32) -> Int32? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Int32(bitPattern: info.pbi_ppid)
    }

    /// A top-level app's main binary, judged from its path: no LaunchServices lookup (helpers
    /// register with LaunchServices as accessory apps too, so that couldn't tell them apart).
    private static func isTopLevelApp(_ pid: Int32) -> Bool {
        ProcessLookup.executablePath(pid).map(OwningAppResolver.isTopLevelApp(executablePath:)) ?? false
    }
}

/// pid → identity, so each process costs its lookups once instead of on every scan. Confined to
/// the engine's queue. Entries go when their process leaves Core Audio's process list or its app
/// terminates, so a reused pid is looked up afresh.
///
/// A process is keyed by the app that owns it (`OwningAppResolver`): Chrome's helpers and audio
/// service by Chrome, `com.apple.WebKit.GPU` by Safari or whichever app hosts the web view, a
/// command-line tool by the app that launched it, and an app by itself even when another app
/// started it. LaunchServices is asked only for an owner's bundle ID when Core Audio doesn't
/// already know it, and once per owner.
final class AppIdentityCache {
    /// For a probe: a fixed identity (key, name) for chosen processes; nil falls through to the
    /// real rules.
    typealias Override = (_ pid: pid_t, _ caBundleID: String?) -> (key: String, name: String)?

    private var entries: [pid_t: AppIdentity] = [:]
    /// Owner pid → its bundle ID (nil: it has none), so each owner costs one LaunchServices lookup.
    private var ownerBundles: [pid_t: String?] = [:]
    private let ownerOf: (pid_t) -> pid_t
    private let override: Override?

    init(ownerOf: @escaping (pid_t) -> pid_t = { OwningApp.resolver.owner(of: $0) }, override: Override? = nil) {
        self.ownerOf = ownerOf
        self.override = override
    }

    /// `caBundleID`: Core Audio's bundle ID for the process itself. `knownBundle`: Core Audio's
    /// bundle ID for another pid, when that process is in its list (saves a LaunchServices trip
    /// for an owner that also plays audio, which most do).
    func identity(pid: pid_t, caBundleID: String?, knownBundle: (pid_t) -> String? = { _ in nil }) -> AppIdentity {
        if let known = entries[pid] { return known }
        let processName = ProcessLookup.name(pid) ?? ""   // "systemsoundserverd", "afplay"
        let identity: AppIdentity
        if let fixed = override?(pid, caBundleID) {
            identity = AppIdentity(key: fixed.key, legacyKeys: [], ownerPID: pid, isSystemSounds: false,
                                   processName: processName, name: fixed.name)
        } else {
            let owner = ownerOf(pid)
            let ownerBundle: String?
            if owner == pid {
                // Core Audio's ID is the process's own CFBundleIdentifier, the same value
                // NSRunningApplication would give, without a round trip to LaunchServices.
                ownerBundle = caBundleID ?? bundle(ofOwner: pid, knownBundle: knownBundle)
            } else {
                ownerBundle = bundle(ofOwner: owner, knownBundle: knownBundle)
            }
            let key = AudioSettingsKeys.key(ownerBundleID: ownerBundle, caBundleID: caBundleID,
                                            processName: processName, pid: pid)
            identity = AppIdentity(key: key,
                                   legacyKeys: AudioSettingsKeys.legacyKeys(caBundleID: caBundleID, pid: pid, key: key),
                                   ownerPID: owner, isSystemSounds: processName == "systemsoundserverd",
                                   processName: processName, name: nil)
        }
        entries[pid] = identity
        return identity
    }

    /// The mixer's name for `pid`'s app. Only asked for processes that are on screen or controlled.
    func name(pid: pid_t, caBundleID: String?) -> String {
        let identity = identity(pid: pid, caBundleID: caBundleID)
        if let name = identity.name { return name }
        // The alert sounds' daemon, by what it plays rather than its executable's name.
        let name = identity.isSystemSounds ? "System Sounds"
            : NSRunningApplication(processIdentifier: identity.ownerPID)?.localizedName
            ?? Self.appName(forBundle: identity.key)
            ?? (identity.processName.isEmpty ? identity.key : identity.processName)
        entries[pid]?.name = name
        return name
    }

    func evict(pid: pid_t) {
        entries[pid] = nil
        ownerBundles[pid] = nil
    }

    func removeAll() {
        entries = [:]
        ownerBundles = [:]
    }

    private func bundle(ofOwner owner: pid_t, knownBundle: (pid_t) -> String?) -> String? {
        if let cached = ownerBundles[owner] { return cached }
        let bundle = knownBundle(owner) ?? NSRunningApplication(processIdentifier: owner)?.bundleIdentifier
        ownerBundles[owner] = .some(bundle)
        return bundle
    }

    /// A friendly name for a bundle id, from a running instance or the app on disk.
    private static func appName(forBundle bundle: String) -> String? {
        if let name = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
            .first?.localizedName {
            return name
        }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return nil
    }
}
