import CoreAudio
import Foundation
import TinkerCore

/// The only place that knows how an output device's volume works: main element
/// vs. per-channel, hardware control vs. none. Everything else asks in scalars.
///
/// Every entry point is defensive — a device can vanish between two calls (AirPods
/// walk out of range mid-drag), so a stale AudioObjectID must read as "no volume"
/// rather than trap.
enum OutputDeviceVolume {
    static func deviceID(forUID uid: String) -> AudioObjectID? {
        deviceIDs(forUIDs: [uid])[uid]
    }

    /// Resolves several UIDs in one pass over the device list (one UID read per device), where
    /// calling `deviceID(forUID:)` per UID would walk the whole list each time.
    static func deviceIDs(forUIDs uids: [String]) -> [String: AudioObjectID] {
        let wanted = Set(uids.filter { !$0.isEmpty })
        guard !wanted.isEmpty,
              let ids = HAL.readArray(AudioObjectID.self, HAL.systemObject, HAL.address(kAudioHardwarePropertyDevices))
        else { return [:] }
        var found: [String: AudioObjectID] = [:]
        for id in ids {
            guard let uid = deviceUID(id), wanted.contains(uid), found[uid] == nil else { continue }
            found[uid] = id
            if found.count == wanted.count { break }
        }
        return found
    }

    /// True if this device's real level can be moved — the main element if it has
    /// one, otherwise any single output channel.
    static func hasSettableVolume(_ device: AudioObjectID) -> Bool {
        if isSettable(device, element: kAudioObjectPropertyElementMain) { return true }
        return outputChannelElements(device).contains { isSettable(device, element: $0) }
    }

    /// Read back from whichever control `write` moves — settability, not mere
    /// readability, decides. A device that publishes a read-only main scalar
    /// alongside settable per-channel ones is written per channel, so reading
    /// its main element would return a value our writes never touch and the
    /// slider would snap back on the watcher's next read-back.
    static func read(_ device: AudioObjectID) -> Float? {
        if isSettable(device, element: kAudioObjectPropertyElementMain) {
            return scalar(device, element: kAudioObjectPropertyElementMain)
        }
        var sum: Float = 0
        var readable = 0
        for element in outputChannelElements(device) {
            guard let v = scalar(device, element: element) else { continue }
            sum += v
            readable += 1
        }
        if readable > 0 { return sum / Float(readable) }
        // Nothing settable anywhere: a read-only main level is still the device's
        // level, and showing it beats showing nothing.
        return scalar(device, element: kAudioObjectPropertyElementMain)
    }

    static func write(_ v: Float, to device: AudioObjectID) {
        let clamped = min(1, max(0, v))
        if isSettable(device, element: kAudioObjectPropertyElementMain) {
            if !setScalar(clamped, device, element: kAudioObjectPropertyElementMain) { logFailureOnce(device) }
            return
        }
        // No main control: every output channel gets the same value, which keeps
        // balance centred instead of drifting toward whichever channel we wrote last.
        var wroteAny = false
        for element in outputChannelElements(device) where isSettable(device, element: element) {
            if setScalar(clamped, device, element: element) { wroteAny = true }
        }
        if !wroteAny { logFailureOnce(device) }
    }

    /// The device's own mute (Control Centre, the mute key): the main element if it has one,
    /// otherwise muted only when every output channel that has a mute is.
    static func isMuted(_ device: AudioObjectID) -> Bool {
        if let main = muteFlag(device, element: kAudioObjectPropertyElementMain) { return main }
        let flags = outputChannelElements(device).compactMap { muteFlag(device, element: $0) }
        return !flags.isEmpty && flags.allSatisfy { $0 }
    }

    /// Clears (or sets) the device's own mute wherever it can be written: the main element, or
    /// else every output channel. Silently does nothing on a device without one.
    static func setMuted(_ muted: Bool, _ device: AudioObjectID) {
        var value: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        for element in [kAudioObjectPropertyElementMain] + outputChannelElements(device) {
            var addr = address(kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput, element)
            var settable: DarwinBoolean = false
            guard AudioObjectHasProperty(device, &addr),
                  AudioObjectIsPropertySettable(device, &addr, &settable) == noErr, settable.boolValue
            else { continue }
            _ = AudioObjectSetPropertyData(device, &addr, 0, nil, size, &value)
            if element == kAudioObjectPropertyElementMain { return }
        }
    }

    // MARK: - HAL primitives

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope,
                                _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain)
        -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    private static func volumeAddress(_ element: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        address(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeOutput, element)
    }

    /// `HAL.readString` releases the +1 CFString the HAL hands back; reading into a
    /// `var uid: CFString` leaked one string per device per lookup.
    private static func deviceUID(_ device: AudioObjectID) -> String? {
        HAL.readString(device, address(kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal))
    }

    /// Presence alone is not enough: some devices publish a read-only volume
    /// (aggregates, a few pro interfaces), so ask the HAL whether it will take a write.
    private static func isSettable(_ device: AudioObjectID, element: AudioObjectPropertyElement) -> Bool {
        var addr = volumeAddress(element)
        guard AudioObjectHasProperty(device, &addr) else { return false }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(device, &addr, &settable) == noErr else { return false }
        return settable.boolValue
    }

    private static func scalar(_ device: AudioObjectID, element: AudioObjectPropertyElement) -> Float? {
        var addr = volumeAddress(element)
        guard AudioObjectHasProperty(device, &addr) else { return nil }
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return Float(value)
    }

    private static func muteFlag(_ device: AudioObjectID, element: AudioObjectPropertyElement) -> Bool? {
        var addr = address(kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput, element)
        guard AudioObjectHasProperty(device, &addr) else { return nil }
        return HAL.read(UInt32.self, device, addr).map { $0 != 0 }
    }

    private static func setScalar(_ v: Float,
                                  _ device: AudioObjectID,
                                  element: AudioObjectPropertyElement) -> Bool {
        var addr = volumeAddress(element)
        var value = Float32(v)
        let size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectSetPropertyData(device, &addr, 0, nil, size, &value) == noErr
    }

    /// Candidate volume elements when the main element has no control. Channel
    /// elements are 1-based; element 0 is the main control we already ruled out.
    private static func outputChannelElements(_ device: AudioObjectID) -> [AudioObjectPropertyElement] {
        var elements: [AudioObjectPropertyElement] = []
        let channels = outputChannelCount(device)
        if channels > 0 { elements = (1...channels).map { AudioObjectPropertyElement($0) } }
        // A device may map stereo onto channels outside 1...N (rare, but the HAL allows it).
        for element in preferredStereoChannels(device) where !elements.contains(element) {
            elements.append(element)
        }
        return elements
    }

    private static func outputChannelCount(_ device: AudioObjectID) -> UInt32 {
        var addr = address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size),
                                                   alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let abl = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        var channels: UInt32 = 0
        for buffer in abl { channels += buffer.mNumberChannels }
        return channels
    }

    private static func preferredStereoChannels(_ device: AudioObjectID) -> [AudioObjectPropertyElement] {
        var addr = address(kAudioDevicePropertyPreferredChannelsForStereo, kAudioObjectPropertyScopeOutput)
        guard AudioObjectHasProperty(device, &addr) else { return [] }
        var pair = [UInt32](repeating: 0, count: 2)
        var size = UInt32(MemoryLayout<UInt32>.size * 2)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &pair) == noErr else { return [] }
        return pair.filter { $0 > 0 }.map { AudioObjectPropertyElement($0) }
    }

    // MARK: - Logging

    // A drag writes at pointer speed, so a failing device must not flood the log. `write` runs on
    // DeviceVolumeWriter's worker queue while reads run on the device-watch queue and on main
    // (`PerAppAudioToy.softwareGain`), so the set needs a lock: a plain static Set would be a
    // data race across callers.
    private static let failuresLock = NSLock()
    private static var loggedFailures: Set<AudioObjectID> = []

    private static func logFailureOnce(_ device: AudioObjectID) {
        failuresLock.lock()
        let already = loggedFailures.contains(device)
        if !already { loggedFailures.insert(device) }
        failuresLock.unlock()
        guard !already else { return }
        audioLog.notice("output device \(device, privacy: .public) reported a settable volume but rejected the write")
    }
}

/// Keeps hardware volume writes off the main thread, latest value wins.
///
/// A drag emits one value per mouse-moved event (60–120 Hz) and a scalar write
/// to a Bluetooth output is ~10 ms of blocking HAL work — done inline, a single
/// drag saturates the run loop so the mixer can neither redraw nor apply watcher snapshots.
/// Intermediate positions are worth nothing once the pointer has moved past
/// them, so a value queued behind another for the same device replaces it.
///
/// The device id is resolved on the worker, not cached: the lookup is ~8 µs
/// against a ~10 ms write, and a stale `AudioObjectID` would eventually land a
/// write on whatever device inherited the number.
final class DeviceVolumeWriter {
    private let queue = DispatchQueue(label: "tinker.device-volume", qos: .userInitiated)
    private let lock = NSLock()
    private var pending: [String: (level: Float, unmute: Bool)] = [:]
    private var draining = false

    /// `unmute` also clears the device's own mute after the level is written. It survives being
    /// replaced by a later value for the same device, so a drag that starts on a muted device
    /// still unmutes it however many moves follow before the worker gets to it.
    func write(_ volume: Float, uid: String, unmute: Bool = false) {
        lock.lock()
        pending[uid] = (volume, unmute || pending[uid]?.unmute == true)
        if draining { lock.unlock(); return }
        draining = true
        lock.unlock()
        // Drains until empty, then clears the flag under the lock, so a value
        // arriving while the last write is in flight is never left unwritten.
        queue.async { [self] in
            while true {
                lock.lock()
                guard let next = pending.keys.first, let write = pending.removeValue(forKey: next) else {
                    draining = false
                    lock.unlock()
                    return
                }
                lock.unlock()
                // Re-resolve every time: the device can vanish mid-drag (AirPods
                // walking out of range), and then there is simply nothing to write.
                guard let device = OutputDeviceVolume.deviceID(forUID: next) else { continue }
                OutputDeviceVolume.write(write.level, to: device)
                if write.unmute { OutputDeviceVolume.setMuted(false, device) }
            }
        }
    }
}

/// Follows output devices while the mixer is open, by listening instead of polling once a second:
/// the device list, the default output, and for each device with a slider its volume, mute and
/// liveness. Levels move behind our back (Control Centre, the volume keys, an AirPods stem), and
/// the listeners hear them within one coalescing window.
///
/// Costs nothing while the mixer is closed: `stop()` removes every listener. While open, a burst
/// of notifications (a device switch posts a dozen) folds into at most one refresh per window.
///
/// All HAL reads run on the watcher's own queue; snapshots reach `onSnapshot` on main, and only
/// when they differ from the last one (unless forced), so an unrelated notification publishes
/// nothing. Tinker's own tap aggregates coming and going post the device list on every tap
/// build; they are left out of `outputs`, so those notifications cost one re-read and no publish.
final class DeviceVolumeWatcher {
    /// The HAL facts the mixer's device section is built from.
    struct Snapshot: Equatable {
        struct Output: Equatable { let uid: String; let name: String }
        /// Every output device, for the device rows' names. (The route picker lists the engine's
        /// `AudioEngineSnapshot.outputDevices`, which it follows at all times.)
        var outputs: [Output]
        /// The routed-away devices that earn a slider (`AudioRouting.sliderDeviceUIDs`).
        var sliderUIDs: [String]
        /// Hardware levels of slider devices that have a settable volume; the rest are software.
        var levels: [String: DeviceLevel]

        var names: [String: String] {
            var names: [String: String] = [:]
            for output in outputs where names[output.uid] == nil { names[output.uid] = output.name }
            return names
        }
    }

    /// Called on main with a fresh snapshot.
    var onSnapshot: ((Snapshot) -> Void)?

    /// Main-confined. Bumped by `start` and `stop`, so a snapshot from an earlier watch is dropped.
    private var generation = 0

    private let queue = DispatchQueue(label: "tinker.device-watch", qos: .userInitiated)
    // Everything below is confined to `queue`.
    private var watching = false
    private var watchGeneration = 0
    private var routes: [String?] = []
    private var systemListeners: [HALListener] = []
    private var deviceListeners: [AudioObjectID: [HALListener]] = [:]
    /// Devices the HAL refused listeners on (other than for being gone): logged once and left to
    /// the fallback poll, rather than retried and logged again on every refresh.
    private var unlistenable: Set<AudioObjectID> = []
    private var lastDelivered: Snapshot?
    private var holdFollowUp: ScheduledWork?
    /// Only if a listener couldn't be registered: the old once-a-second read, with leeway.
    private var fallbackPoll: DispatchSourceTimer?
    private lazy var scheduler = QueueScheduler(queue: queue)
    private lazy var coalescer = Coalescer(window: 0.15, scheduler: scheduler) { [weak self] in
        self?.refresh(force: false)
    }

    /// Starts listening and delivers a first snapshot. `routes` are the app rows' routes.
    func start(routes: [String?]) {
        generation += 1
        let generation = generation
        queue.async { [self] in
            stopListening()
            watching = true
            watchGeneration = generation
            self.routes = routes
            listenToSystem()
            coalescer.fireNow()
        }
    }

    /// The app rows' routes changed: which devices earn a slider may have too.
    func update(routes: [String?]) {
        queue.async { [self] in
            guard watching, routes != self.routes else { return }
            self.routes = routes
            coalescer.trigger()
        }
    }

    /// The user just moved a device slider. The mixer ignores read-back levels for `seconds`
    /// (a quantising device would snap the bar under the pointer), so re-read once when that
    /// hold ends and deliver even an unchanged snapshot, which the mixer then adopts.
    func holdLevels(for seconds: TimeInterval) {
        queue.async { [self] in
            guard watching else { return }
            holdFollowUp?.cancel()
            holdFollowUp = scheduler.schedule(after: seconds + 0.05) { [weak self] in
                self?.refresh(force: true)
            }
        }
    }

    func stop() {
        generation += 1
        queue.async { [self] in
            watching = false
            stopListening()
        }
    }

    // MARK: - Queue-confined

    private func stopListening() {
        coalescer.cancel()
        holdFollowUp?.cancel(); holdFollowUp = nil
        fallbackPoll?.cancel(); fallbackPoll = nil
        systemListeners.forEach { $0.cancel() }
        systemListeners = []
        deviceListeners.values.forEach { $0.forEach { $0.cancel() } }
        deviceListeners = [:]
        unlistenable = []
        lastDelivered = nil
    }

    private func listenToSystem() {
        let changed: HALListener.Handler = { [weak self] _ in self?.coalescer.trigger() }
        do {
            systemListeners = [
                try .deviceList(queue: queue, handler: changed),
                try .defaultOutputDevice(queue: queue, handler: changed),
                // Every object ID is stale after a coreaudiod restart: listen afresh.
                try .serviceRestarted(queue: queue) { [weak self] _ in self?.relisten() },
            ]
        } catch {
            audioLog.notice("mixer can't listen for device changes (\(String(describing: error), privacy: .public)); polling while it is open")
            systemListeners = []
            startFallbackPoll()
        }
    }

    private func relisten() {
        guard watching else { return }
        stopListening()
        listenToSystem()
        coalescer.fireNow()
    }

    /// Keeps volume, mute and liveness listeners on exactly the slider devices. Volume and mute
    /// listen on every element (the wildcard), which covers devices that only have per-channel
    /// controls; registering for a property a device lacks is accepted and simply never fires.
    private func listenToDevices(_ devices: Set<AudioObjectID>) {
        let gone = deviceListeners.keys.filter { !devices.contains($0) }
        for device in gone { deviceListeners.removeValue(forKey: device)?.forEach { $0.cancel() } }
        let changed: HALListener.Handler = { [weak self] _ in self?.coalescer.trigger() }
        for device in devices where deviceListeners[device] == nil && !unlistenable.contains(device) {
            do {
                deviceListeners[device] = [
                    try .deviceIsAlive(device, queue: queue, handler: changed),
                    try HALListener(object: device,
                                    address: HAL.address(kAudioDevicePropertyVolumeScalar,
                                                         scope: kAudioObjectPropertyScopeOutput,
                                                         element: kAudioObjectPropertyElementWildcard),
                                    queue: queue, handler: changed),
                    try HALListener(object: device,
                                    address: HAL.address(kAudioDevicePropertyMute,
                                                         scope: kAudioObjectPropertyScopeOutput,
                                                         element: kAudioObjectPropertyElementWildcard),
                                    queue: queue, handler: changed),
                ]
            } catch let error as HALError where error.isObjectGone {
                continue   // unplugged between the read and here: the device-list listener says so
            } catch {
                // Any listener already made for it went with the array: all or nothing per device.
                unlistenable.insert(device)
                audioLog.notice("mixer can't follow device \(device, privacy: .public) (\(String(describing: error), privacy: .public)); polling while it is open")
                startFallbackPoll()
            }
        }
    }

    private func startFallbackPoll() {
        guard fallbackPoll == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in self?.refresh(force: false) }
        timer.resume()
        fallbackPoll = timer
    }

    /// Every output device a route can name, for the picker.
    private static func outputs() -> [Snapshot.Output] {
        caOutputDevices()
            .filter { !AudioRouting.isTapAggregate(uid: $0.uid) }
            .map { Snapshot.Output(uid: $0.uid, name: $0.name) }
    }

    private func refresh(force: Bool) {
        guard watching else { return }
        let outputs = Self.outputs()
        let sliderUIDs = AudioRouting.sliderDeviceUIDs(routes: routes,
                                                       defaultUID: caDefaultOutputDeviceUID(),
                                                       available: outputs.map(\.uid))
        let ids = OutputDeviceVolume.deviceIDs(forUIDs: sliderUIDs)
        // Listen before reading the levels: a change that lands after this read still triggers
        // another refresh, where listening afterwards could miss it.
        listenToDevices(Set(ids.values))
        var levels: [String: DeviceLevel] = [:]
        var unreadable: Set<String> = []
        for (uid, device) in ids where OutputDeviceVolume.hasSettableVolume(device) {
            // A read that fails (a Bluetooth device mid-reconnect) is not 100%: showing it as
            // full had the bar jump to the end, and the next step started from there. Keep the
            // level last read; a device never read yet gets no row until it can be.
            guard let volume = OutputDeviceVolume.read(device) ?? lastDelivered?.levels[uid]?.volume else {
                unreadable.insert(uid)
                continue
            }
            levels[uid] = DeviceLevel(volume: volume, muted: OutputDeviceVolume.isMuted(device))
        }

        let snapshot = Snapshot(outputs: outputs, sliderUIDs: sliderUIDs.filter { !unreadable.contains($0) },
                                levels: levels)
        guard force || snapshot != lastDelivered else { return }
        lastDelivered = snapshot
        let generation = watchGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == generation else { return }
            self.onSnapshot?(snapshot)
        }
    }
}
