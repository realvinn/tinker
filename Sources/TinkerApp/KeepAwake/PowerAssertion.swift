import Foundation
import IOKit.ps
import IOKit.pwr_mgt

/// One IOKit power assertion, held from `init` until `release()` or deinit. No privilege is
/// needed, and powerd drops a process's assertions when it exits, so even a crash can't leave the
/// Mac awake.
///
/// Created with `IOPMAssertionCreateWithDescription`, which is `IOPMAssertionCreateWithName` plus a
/// timeout: a timed session hands powerd its deadline (`TimeoutActionRelease`), so the assertion
/// goes at exactly that moment even if Tinker's own timer runs late (App Nap, timer leeway).
/// `pmset -g assertions` then shows "Timeout will fire in N secs".
final class PowerAssertion {
    struct Failure: Error, CustomStringConvertible {
        let status: IOReturn
        var description: String { "IOReturn 0x\(String(UInt32(bitPattern: status), radix: 16))" }
    }

    let type: String
    private let id: IOPMAssertionID
    private var isHeld = true

    /// - Parameters:
    ///   - type: an assertion type, e.g. `KeepAwakeScope.assertionType`.
    ///   - name: shown by `pmset -g assertions`; at most 128 characters.
    ///   - timeout: seconds until powerd releases it by itself; nil for none. Rounded up to whole
    ///     seconds, at least 1.
    init(type: String, name: String, timeout: TimeInterval?) throws {
        var id = IOPMAssertionID(0)
        let status: IOReturn
        if let timeout {
            status = IOPMAssertionCreateWithDescription(
                type as CFString, name as CFString, nil, nil, nil,
                max(1, timeout.rounded(.up)), kIOPMAssertionTimeoutActionRelease as CFString, &id)
        } else {
            status = IOPMAssertionCreateWithDescription(
                type as CFString, name as CFString, nil, nil, nil, 0, nil, &id)
        }
        guard status == kIOReturnSuccess else { throw Failure(status: status) }
        self.type = type
        self.id = id
    }

    /// Releases it now. Idempotent. After powerd's own timeout it is already gone, and the
    /// release just reports not-found, which is ignored.
    func release() {
        guard isHeld else { return }
        isHeld = false
        IOPMAssertionRelease(id)
    }

    /// The assertion id as `pmset -g assertions` prints it, for the log.
    var idText: String { "0x" + String(id, radix: 16) }

    deinit { release() }
}

/// Tells when the Mac switches between wall power and battery. `IOPSCreateLimitedPowerNotification`
/// fires only on that switch, where `IOPSNotificationCreateRunLoopSource` also fires every time the
/// battery gains or loses a percent, so a session that only holds on power wakes Tinker for
/// nothing else. It exists only while such a session runs.
///
/// Main-thread only: `start`, `stop` and the callback all run there, so the unretained context
/// pointer never outlives the watcher (deinit stops it, and a removed source fires no more).
final class PowerSourceSwitchWatcher {
    /// True on battery (or a UPS). `IOPSGetTimeRemainingEstimate` reads a notify value, so this
    /// is cheap enough to ask whenever the policy is.
    static var isOnBattery: Bool { IOPSGetTimeRemainingEstimate() != kIOPSTimeRemainingUnlimited }

    private let onChange: () -> Void
    private var source: CFRunLoopSource?

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let source = IOPSCreateLimitedPowerNotification({ context in
            guard let context else { return }
            Unmanaged<PowerSourceSwitchWatcher>.fromOpaque(context).takeUnretainedValue().onChange()
        }, context)?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        self.source = source
    }

    /// False if IOKit refused the notification; the session then can't follow the adapter.
    var isWatching: Bool { source != nil }

    func stop() {
        guard let source else { return }
        CFRunLoopSourceInvalidate(source)
        self.source = nil
    }

    deinit { stop() }
}
