import AppKit
import CoreGraphics
import IOKit
import IOKit.pwr_mgt
import TinkerCore

/// The one shared observer of `Presence` (TinkerCore). It registers for system notifications
/// once, on first use, and never polls: at rest it costs nothing.
///
/// Main-actor only. Handlers run on the main thread, the first time synchronously inside
/// `observe` with the current value, then after every change. Keep the returned `CancelHandle`
/// for as long as you want callbacks. Cancelling or dropping it (from any thread) stops them.
@MainActor
final class PresenceMonitor {
    static let shared = PresenceMonitor()

    private(set) var presence: Presence

    private var observers: [UInt64: @MainActor (Presence) -> Void] = [:]
    private var nextObserverID: UInt64 = 0
    private var notificationTokens: [(NotificationCenter, NSObjectProtocol)] = []
    private var clamshellPort: IONotificationPortRef?
    private var clamshellNotifier: io_object_t = 0

    private init() {
        var initial = Presence()
        initial.screensAsleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        let session = Self.readSession()
        initial.sessionActive = session.onConsole
        initial.screenLocked = session.locked
        initial.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        initial.thermalState = ProcessInfo.processInfo.thermalState
        presence = initial
        observeWorkspace()
        observeLock()
        observeProcessInfo()
        observeClamshell()
    }

    /// Calls `handler` now with the current presence, then after every change to any field.
    func observe(_ handler: @escaping @MainActor (Presence) -> Void) -> CancelHandle {
        handler(presence)
        return add(handler)
    }

    /// Calls `handler` now with the current value at `keyPath`, then only when that value
    /// changes: `observe(\.shouldDoVisualWork) { run in … }` ignores changes that don't flip it.
    func observe<Value: Equatable>(_ keyPath: KeyPath<Presence, Value>,
                                   _ handler: @escaping @MainActor (Value) -> Void) -> CancelHandle {
        var last = presence[keyPath: keyPath]
        handler(last)
        return add { presence in
            let value = presence[keyPath: keyPath]
            guard value != last else { return }
            last = value
            handler(value)
        }
    }

    private func add(_ handler: @escaping @MainActor (Presence) -> Void) -> CancelHandle {
        nextObserverID += 1
        let id = nextObserverID
        observers[id] = handler
        return CancelHandle { [weak self] in
            Self.onMain { self?.observers[id] = nil }
        }
    }

    private func update(_ change: (inout Presence) -> Void) {
        var next = presence
        change(&next)
        guard next != presence else { return }
        presence = next
        // Iterate a copy of the IDs and look each one up: a handler may add observers, or
        // cancel itself or another one, and a cancelled observer must not be called.
        for id in Array(observers.keys) { observers[id]?(next) }
    }

    // MARK: - Sources

    private func observeWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        // `recheckLock`: coming back (screens, Mac or session) re-reads the lock flag from the
        // session dictionary, so a missed `screenIsUnlocked` can't switch visual work off for good.
        let events: [(name: NSNotification.Name, flag: WritableKeyPath<Presence, Bool>, value: Bool, recheckLock: Bool)] = [
            (NSWorkspace.screensDidSleepNotification, \.screensAsleep, true, false),
            (NSWorkspace.screensDidWakeNotification, \.screensAsleep, false, true),
            (NSWorkspace.willSleepNotification, \.systemSleeping, true, false),
            (NSWorkspace.didWakeNotification, \.systemSleeping, false, true),
            (NSWorkspace.sessionDidResignActiveNotification, \.sessionActive, false, false),
            (NSWorkspace.sessionDidBecomeActiveNotification, \.sessionActive, true, true),
        ]
        for event in events {
            listen(center, event.name) { monitor in
                monitor.update { presence in
                    presence[keyPath: event.flag] = event.value
                    if event.recheckLock { presence.screenLocked = Self.readSession().locked }
                }
            }
        }
    }

    /// Lock state is only published on the distributed centre.
    private func observeLock() {
        let center = DistributedNotificationCenter.default()
        listen(center, NSNotification.Name("com.apple.screenIsLocked")) { $0.update { $0.screenLocked = true } }
        listen(center, NSNotification.Name("com.apple.screenIsUnlocked")) { $0.update { $0.screenLocked = false } }
    }

    /// Both are posted on arbitrary threads; `listen` delivers them on main. Each re-reads the
    /// current value rather than trusting the notification's timing.
    private func observeProcessInfo() {
        let center = NotificationCenter.default
        listen(center, .NSProcessInfoPowerStateDidChange) {
            $0.update { $0.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled }
        }
        listen(center, ProcessInfo.thermalStateDidChangeNotification) {
            $0.update { $0.thermalState = ProcessInfo.processInfo.thermalState }
        }
    }

    /// IOPMrootDomain posts a general-interest message when the lid opens or closes, delivered on
    /// the main queue here. The monitor is an immortal singleton, so the callback's refcon is an
    /// unretained pointer to it. Macs without a lid have no `AppleClamshellState` and stay open.
    private func observeClamshell() {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return }
        defer { IOObjectRelease(root) }
        let state = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)
        presence.lidClosed = (state?.takeRetainedValue() as? Bool) ?? false

        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        IONotificationPortSetDispatchQueue(port, .main)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        var notifier: io_object_t = 0
        let status = IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { refcon, _, message, argument in
            guard message == PresenceMonitor.clamshellStateChange, let refcon else { return }
            let closed = UInt(bitPattern: argument) & UInt(kClamshellStateBit) != 0
            let monitor = Unmanaged<PresenceMonitor>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { monitor.update { $0.lidClosed = closed } }
        }, refcon, &notifier)
        guard status == KERN_SUCCESS else {
            IONotificationPortDestroy(port)
            return
        }
        clamshellPort = port
        clamshellNotifier = notifier
    }

    /// `kIOPMMessageClamshellStateChange` is a C macro (`iokit_family_msg(sub_iokit_powermanagement,
    /// 0x100)`) that Swift doesn't import: sys_iokit 0xE0000000 | err_sub(13) 0x34000 | 0x100.
    private nonisolated static let clamshellStateChange: UInt32 = 0xE003_4100

    // MARK: - Helpers

    /// Block-based observer delivered on the main queue, so the handler is on the main actor.
    private func listen(_ center: NotificationCenter, _ name: NSNotification.Name,
                        _ handler: @escaping @MainActor (PresenceMonitor) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                handler(self)
            }
        }
        notificationTokens.append((center, token))
    }

    private static func readSession() -> (onConsole: Bool, locked: Bool) {
        let info = CGSessionCopyCurrentDictionary() as? [String: Any]
        let onConsole = (info?[kCGSessionOnConsoleKey] as? Bool) ?? true
        let locked = (info?["CGSSessionScreenIsLocked"] as? Bool) ?? false
        return (onConsole, locked)
    }

    /// Run on the main actor now if we're on the main thread, otherwise hop there. Handles are
    /// dropped wherever their owner dies, and may be cancelled from any thread.
    private nonisolated static func onMain(_ body: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(body)
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated(body) }
        }
    }
}
