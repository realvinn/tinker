import CoreAudio
import Foundation
import Synchronization

/// One Core Audio (HAL) property listener that removes itself: on `cancel()`, or on deinit.
/// Hold it for as long as you want callbacks.
///
///     processList = try HALListener.processObjectList(queue: halQueue) { [weak self] _ in
///         self?.coalescer.trigger()
///     }
///
/// **Why the C function-pointer form.** A removal has to name exactly what was registered. The
/// block form matches on block identity, and a Swift closure bridged to a block doesn't reliably
/// keep one (Vorssaint measured removals that silently missed and left listeners behind). Here
/// every registration shares one C function and gets its own client data, so removal matches.
///
/// **Why the client data is a token, not an `Unmanaged` object pointer.** The HAL calls listeners
/// on its own notification thread (E2: never the main thread), and nothing documents that
/// removal waits out a call already under way. A pointer to something `cancel()` just freed could
/// be dereferenced after the free. A token is looked up in a locked table instead, and a
/// cancelled token simply isn't there, so a late call does nothing.
///
/// **Threading.**
/// - The handler always runs asynchronously on the caller's `queue`, never on the HAL thread.
///   Anything can be done from it, including cancelling this or other listeners.
/// - `cancel()` is safe from any thread and idempotent. Once it returns, no new handler call
///   starts. Called on `queue` itself (the usual case), that means the handler never runs again.
///   Called from elsewhere, a call already running on `queue` finishes.
/// - The handler gets the addresses the HAL reported. With a wildcard registration that tells you
///   which property, scope or element changed. Most callers ignore it and re-read what they need.
///
/// **Objects that vanish.** Registering on an object that is already gone throws `HALError` with
/// `isObjectGone` (a process exited, or a device unplugged, between listing and listening).
/// Removal from a vanished object fails with the same code, which `cancel()` ignores (E2: every
/// removal after a process exited returned '!obj', harmlessly).
final class HALListener: @unchecked Sendable {
    typealias Handler = (_ changed: [AudioObjectPropertyAddress]) -> Void

    let object: AudioObjectID
    let address: AudioObjectPropertyAddress
    private let token: UInt

    /// Registers the listener. Throws `HALError` when the HAL refuses (usually `isObjectGone`).
    init(object: AudioObjectID, address: AudioObjectPropertyAddress, queue: DispatchQueue,
         handler: @escaping Handler) throws {
        self.object = object
        self.address = address
        let registration = HALRegistration(queue: queue, handler: handler)
        token = halRegistry.withLock { table in
            let token = table.next
            table.next += 1
            table.entries[token] = registration
            return token
        }
        var address = address
        let status = AudioObjectAddPropertyListener(object, &address, halListenerProc, Self.clientData(token))
        guard status == noErr else {
            halRegistry.withLock { _ = $0.entries.removeValue(forKey: token) }
            throw HALError(status: status, object: object, selector: address.mSelector)
        }
    }

    deinit { cancel() }

    /// Stops callbacks and removes the listener from the HAL. Idempotent, safe from any thread.
    func cancel() {
        guard let registration = halRegistry.withLock({ $0.entries.removeValue(forKey: token) }) else { return }
        registration.live.store(false, ordering: .releasing)
        var address = self.address
        // '!obj' when the object is already gone: the HAL dropped the listener with it.
        _ = AudioObjectRemovePropertyListener(object, &address, halListenerProc, Self.clientData(token))
    }

    var isCancelled: Bool { halRegistry.withLock { $0.entries[token] == nil } }

    /// Tokens start at 1 and only grow, so the pointer is never nil and never reused.
    private static func clientData(_ token: UInt) -> UnsafeMutableRawPointer? {
        UnsafeMutableRawPointer(bitPattern: token)
    }
}

/// A listener the HAL refused. `status` is the raw HAL error.
struct HALError: Error, CustomStringConvertible {
    let status: OSStatus
    let object: AudioObjectID
    let selector: AudioObjectPropertySelector

    /// `kAudioHardwareBadObjectError` ('!obj'): the object no longer exists. Expected churn.
    var isObjectGone: Bool { status == kAudioHardwareBadObjectError }

    var description: String {
        "HAL listener for '\(HAL.fourCC(selector))' on object \(object) failed: "
            + "\(status) ('\(HAL.fourCC(UInt32(bitPattern: status)))')"
    }
}

// MARK: - Registry and the one C callback

private final class HALRegistration: @unchecked Sendable {
    let queue: DispatchQueue
    let handler: HALListener.Handler
    /// Cleared by `cancel()`, checked on `queue` right before the handler runs, so a delivery the
    /// HAL thread queued just before a cancel on `queue` is dropped instead of run.
    let live = Atomic<Bool>(true)

    init(queue: DispatchQueue, handler: @escaping HALListener.Handler) {
        self.queue = queue
        self.handler = handler
    }
}

private struct HALRegistryTable {
    var next: UInt = 1
    var entries: [UInt: HALRegistration] = [:]
}

private let halRegistry = Mutex(HALRegistryTable())

/// Runs on the HAL's notification thread: look the token up, copy the addresses (the HAL owns
/// that memory only for this call), and hop to the caller's queue.
private let halListenerProc: AudioObjectPropertyListenerProc = { _, count, addresses, clientData in
    let token = UInt(bitPattern: clientData)
    guard let registration = halRegistry.withLock({ $0.entries[token] }) else { return noErr }
    let changed = Array(UnsafeBufferPointer(start: addresses, count: Int(count)))
    registration.queue.async {
        guard registration.live.load(ordering: .acquiring) else { return }
        registration.handler(changed)
    }
    return noErr
}

// MARK: - Convenience listeners

extension HALListener {
    // System object.

    /// The set of processes known to Core Audio. It changes when a process first touches the HAL
    /// and when one exits. E2: it fires twice per change, 30–300 ms after the process spawns
    /// (it depends on when the process first calls into Core Audio). Coalesce it.
    static func processObjectList(queue: DispatchQueue, handler: @escaping Handler) throws -> HALListener {
        try HALListener(object: HAL.systemObject, address: HAL.address(kAudioHardwarePropertyProcessObjectList),
                        queue: queue, handler: handler)
    }

    /// The user's default output device (Sound settings → Output).
    static func defaultOutputDevice(queue: DispatchQueue, handler: @escaping Handler) throws -> HALListener {
        try HALListener(object: HAL.systemObject, address: HAL.address(kAudioHardwarePropertyDefaultOutputDevice),
                        queue: queue, handler: handler)
    }

    /// The alert/sound-effects device, which `systemsoundserverd` plays to.
    static func defaultSystemOutputDevice(queue: DispatchQueue, handler: @escaping Handler) throws -> HALListener {
        try HALListener(object: HAL.systemObject,
                        address: HAL.address(kAudioHardwarePropertyDefaultSystemOutputDevice),
                        queue: queue, handler: handler)
    }

    /// Devices appearing or disappearing (plugging in, Bluetooth connecting, aggregates created).
    static func deviceList(queue: DispatchQueue, handler: @escaping Handler) throws -> HALListener {
        try HALListener(object: HAL.systemObject, address: HAL.address(kAudioHardwarePropertyDevices),
                        queue: queue, handler: handler)
    }

    /// coreaudiod restarted: every object ID held before is stale. Drop them without calling the
    /// HAL on them (destroying a stale tap can hang), re-create your listeners, and re-scan.
    static func serviceRestarted(queue: DispatchQueue, handler: @escaping Handler) throws -> HALListener {
        try HALListener(object: HAL.systemObject, address: HAL.address(kAudioHardwarePropertyServiceRestarted),
                        queue: queue, handler: handler)
    }

    // Process objects.

    /// `kAudioProcessPropertyIsRunning`: the process's overall run state (any IO, input or
    /// output). It is *not* posted on every IO start. **To follow "is it playing", register this
    /// and `processDevices(_:scope:)` with the output scope, and re-read
    /// `kAudioProcessPropertyIsRunningOutput` from either handler** (it already has the new value).
    /// The HAL never posts IsRunningOutput itself (E2, macOS 27.0), so there is no listener for it.
    ///
    /// Measured on 27.0 with two output IOProcs in one process:
    /// - first IO starts: IsRunning and Devices
    /// - another IO starts while one runs: **Devices only** (nothing at all when it adds no
    ///   output device, e.g. an aggregate of the speakers already in use)
    /// - an IO stops while another runs: both
    /// - the last IO stops: **IsRunning only**
    ///
    /// So a process with its mic open (a call in Chrome, Zoom, FaceTime) that starts output gets
    /// no IsRunning, only Devices (inferred: testing input IO needs a mic grant). Neither listener
    /// alone saw every edge; the pair did.
    static func processIsRunning(_ process: AudioObjectID, queue: DispatchQueue,
                                 handler: @escaping Handler) throws -> HALListener {
        try HALListener(object: process, address: HAL.address(kAudioProcessPropertyIsRunning),
                        queue: queue, handler: handler)
    }

    /// The devices a process does IO on (`kAudioProcessPropertyDevices`). E2: posted when its IO
    /// starts or stops, per scope ('inpt' and 'outp' both fire for an output-only process), and
    /// when it moves device, but not when its last IO stops (see `processIsRunning`). The default
    /// output scope is what device following needs. Pass `kAudioObjectPropertyScopeWildcard` to
    /// get both.
    static func processDevices(_ process: AudioObjectID, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeOutput,
                               queue: DispatchQueue, handler: @escaping Handler) throws -> HALListener {
        try HALListener(object: process, address: HAL.address(kAudioProcessPropertyDevices, scope: scope),
                        queue: queue, handler: handler)
    }

    // Devices.

    /// The device died (unplugged, Bluetooth dropped). The object is going away: stop using it.
    static func deviceIsAlive(_ device: AudioObjectID, queue: DispatchQueue,
                              handler: @escaping Handler) throws -> HALListener {
        try HALListener(object: device, address: HAL.address(kAudioDevicePropertyDeviceIsAlive),
                        queue: queue, handler: handler)
    }

    /// The device's clock rate changed (e.g. AirPods dropping from A2DP to the call profile).
    static func deviceNominalSampleRate(_ device: AudioObjectID, queue: DispatchQueue,
                                        handler: @escaping Handler) throws -> HALListener {
        try HALListener(object: device, address: HAL.address(kAudioDevicePropertyNominalSampleRate),
                        queue: queue, handler: handler)
    }

    /// The device's stream layout (buffer and channel counts) changed in `scope`. This is the
    /// device-level "stream format" signal; per-stream formats live on stream objects
    /// (`kAudioStreamPropertyVirtualFormat`), and `kAudioDevicePropertyStreamFormat` is deprecated.
    static func deviceStreamConfiguration(_ device: AudioObjectID,
                                          scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeOutput,
                                          queue: DispatchQueue, handler: @escaping Handler) throws -> HALListener {
        try HALListener(object: device, address: HAL.address(kAudioDevicePropertyStreamConfiguration, scope: scope),
                        queue: queue, handler: handler)
    }
}

// MARK: - Typed reads

/// Small typed reads over the HAL property API for the listener-driven services. Every read
/// returns nil on any failure (object gone, property missing, size mismatch). They are
/// synchronous calls into coreaudiod: make them off the main thread.
enum HAL {
    static let systemObject = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    /// The device behind `kAudioHardwarePropertyDefaultOutputDevice`, `…DefaultInputDevice` or
    /// `…DefaultSystemOutputDevice`: nil when unset (`kAudioObjectUnknown`) or unreadable. The one
    /// place that rule lives. A round trip into coreaudiod, so never on main.
    static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioObjectID? {
        read(AudioObjectID.self, systemObject, address(selector)).flatMap { $0 == kAudioObjectUnknown ? nil : $0 }
    }

    /// One fixed-size value: a UInt32 flag, a Float64 rate, an AudioObjectID, a pid_t, an ASBD.
    static func read<T: BitwiseCopyable>(_ type: T.Type, _ object: AudioObjectID,
                                         _ address: AudioObjectPropertyAddress) -> T? {
        var address = address
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeTemporaryAllocation(of: T.self, capacity: 1) { buffer -> T? in
            guard let base = buffer.baseAddress,
                  AudioObjectGetPropertyData(object, &address, 0, nil, &size, base) == noErr,
                  size == MemoryLayout<T>.size else { return nil }
            return base.pointee
        }
    }

    /// A list of fixed-size values, such as object IDs. Handles the list shrinking between the size
    /// query and the read.
    static func readArray<T: BitwiseCopyable>(_ type: T.Type, _ object: AudioObjectID,
                                              _ address: AudioObjectPropertyAddress) -> [T]? {
        var address = address
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr else { return nil }
        let capacity = Int(size) / MemoryLayout<T>.stride
        guard capacity > 0 else { return [] }
        var failed = false
        let values = [T](unsafeUninitializedCapacity: capacity) { buffer, count in
            guard let base = buffer.baseAddress,
                  AudioObjectGetPropertyData(object, &address, 0, nil, &size, base) == noErr else {
                failed = true
                count = 0
                return
            }
            count = min(capacity, Int(size) / MemoryLayout<T>.stride)
        }
        return failed ? nil : values
    }

    /// A CFString property (UIDs, names, bundle IDs). The HAL returns it retained (+1), and it is
    /// released here: the common `var s: CFString = ""` pattern leaks it.
    static func readString(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> String? {
        var address = address
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr,
              let value else { return nil }
        return value.takeRetainedValue() as String
    }

    /// A four-char code for logs: 'pir?', '!obj'. Falls back to the number when not printable.
    static func fourCC(_ value: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> UInt32($0)) }
        guard bytes.allSatisfy({ (0x20..<0x7f).contains($0) }) else { return String(value) }
        return String(decoding: bytes, as: UTF8.self)
    }
}
