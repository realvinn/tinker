import CoreAudio
import Foundation
import os
import TinkerCore

/// Sound Devices' log: output switches, the preferred microphone, the unplug guard and muting.
/// Device names and UIDs are public: they carry nothing beyond what System Settings shows.
let soundDevicesLog = Logger(subsystem: "dev.tinker.app", category: "sound-devices")

/// What the menu and the mute status item show.
struct SoundDevicesState: Equatable {
    /// Connected devices in the HAL's order, without Tinker's own private aggregates.
    var devices: [SoundDevice] = []
    var defaultOutput: String?
    var defaultInput: String?
    var micsMuted = false

    var outputs: [SoundDevice] { devices.filter(\.isOutput) }
    var inputs: [SoundDevice] { devices.filter(\.isInput) }
}

/// Something worth a HUD.
enum SoundDevicesFeedback {
    case switchedOutput(SoundDevice, volume: Double?, muted: Bool)
    case onlyOutput(SoundDevice)
    /// Nothing in the cycle is connected; `chosen` when the user picked the cycle's outputs.
    case noOutputs(chosen: Bool)
    case switchFailed(SoundDevice)
    case inputSwitchFailed(SoundDevice)
    case micsMuted(silenced: [String], unmutable: [String])
    /// While muted, microphones that connected (or reset themselves) and still can't be silenced.
    case micsStillLive([String])
    case micsUnmuted
    case keptPreferredInput(SoundDevice, instead: SoundDevice?)
    case guardedSpeakers(UnplugGuard.Fallback, UnplugGuard.Action)
}

/// Everything Sound Devices does to the HAL, confined to one serial queue. The main thread only
/// sends intents (switch output, mute, new settings) and gets back state and feedback on main.
///
/// **At rest it does nothing.** Four HAL listeners (the device list, the default output, the
/// default input and coreaudiod restarts) wake it only when hardware or a default changes. Each
/// wake re-reads the device list and the two defaults (3 HAL calls) and the facts of devices it
/// hasn't seen; facts are cached per object ID, so Tinker's own tap aggregates coming and going
/// cost one UID read each. No timers run, except three one-shots while something is pending: the
/// preferred-microphone settle (0.25 s after a change), the alert-device check (0.25 s after a
/// switch that should take sound effects along) and, only while the microphones are muted, a
/// second look at them (`micCheckDelay` after any was silenced).
///
/// From one refresh, three features react:
/// - the unplug guard (`UnplugGuard`) turns the built-in speakers down when the default output
///   fell back to them because its device disappeared, and back up when that device is the
///   output again. Also when an app Per-App Audio routes to a device (Spotify to a Bluetooth
///   speaker) loses that device: the board (`RoutedOutputBoard`) names the routed devices, and the
///   speakers go down on the device-list change itself, ahead of Per-App Audio's own rebuild.
///   Either way they are only ever raised again while they are not the default output;
/// - while "mute all microphones" is on, every input this mute hasn't dealt with is silenced too
///   (one that connected, or whose microphone only showed up later), and one owed a restore gets
///   it (`MicMuteBook`);
/// - the preferred microphone (`PreferredInputKeeper`) is put back after macOS moved the input.
final class SoundDevicesEngine: @unchecked Sendable {
    /// How long after silencing microphones while muted to look at them again: long enough for a
    /// headset that just connected to publish its controls and settle.
    static let micCheckDelay: TimeInterval = 1

    /// Called on main. Set before `start`.
    var onState: ((SoundDevicesState) -> Void)?
    var onFeedback: ((SoundDevicesFeedback) -> Void)?

    private let queue = DispatchQueue(label: "tinker.sound-devices", qos: .userInitiated)
    private let scheduler: QueueScheduler
    private let store = SoundDevicesSettingsStore(store: DefaultsStore())

    // Everything below is confined to `queue`.
    private var running = false
    private var settings = SoundDevicesSettings()
    private var listeners: [HALListener] = []
    /// Device facts by object ID; nil for one Sound Devices ignores (Tinker's own aggregates).
    private var cache: [AudioObjectID: CachedDevice] = [:]
    private var devices: [SoundDevice] = []
    private var objectIDs: [String: AudioObjectID] = [:]
    private var defaultOutput: String?
    private var defaultInput: String?
    private var book = MicMuteBook()
    private var keeper = PreferredInputKeeper()
    private var guardian = UnplugGuard()
    private var keeperWork: ScheduledWork?
    private var alertWork: ScheduledWork?
    private var micCheckWork: ScheduledWork?
    /// While running: hears Per-App Audio's routes change, so a route that is served again puts
    /// the speakers back without waiting for an unrelated refresh.
    private var routeObserver: CancelHandle?
    /// While muted: the input objects this mute has dealt with. One that isn't here (it connected,
    /// or its microphone only showed up on a later read) is silenced at the next refresh.
    private var mutedObjects: Set<AudioObjectID> = []
    /// While muted: the inputs the HUD last said can't be muted, so it says so once.
    private var reportedLive: Set<String> = []
    private var published: SoundDevicesState?

    private struct CachedDevice { let device: SoundDevice? }

    init() {
        scheduler = QueueScheduler(queue: queue)
    }

    // MARK: Intents (main thread)

    /// Starts listening. A mute that was on when Tinker last stopped without restoring (a crash, a
    /// kill) resumes, and restores owed to microphones that are back are applied.
    func start(settings: SoundDevicesSettings) {
        queue.async { [self] in
            guard !running else { return }
            running = true
            self.settings = settings
            book = store.loadMicMute()
            mutedObjects = []
            reportedLive = []
            keeper = PreferredInputKeeper()
            guardian = UnplugGuard()
            listen()
            routeObserver = RoutedOutputBoard.shared.observe { [weak self] in
                self?.queue.async { self?.routesChanged() }
            }
            refresh()
        }
    }

    /// Stops listening and, if the microphones are muted, restores them. Synchronous, so quitting
    /// Tinker unmutes before the process ends.
    func stop() {
        queue.sync { [self] in
            guard running else { return }
            if book.isMuted {
                readDevices()
                unmuteAll(announce: false)
            }
            running = false
            listeners.forEach { $0.cancel() }
            listeners = []
            routeObserver?.cancel()
            routeObserver = nil
            keeperWork?.cancel()
            keeperWork = nil
            alertWork?.cancel()
            alertWork = nil
            micCheckWork?.cancel()
            micCheckWork = nil
            cache = [:]
            published = nil
        }
    }

    func update(settings: SoundDevicesSettings) {
        queue.async { [self] in
            let preferenceChanged = self.settings.preferredInputs.map(\.uid) != settings.preferredInputs.map(\.uid)
            self.settings = settings
            guard running, preferenceChanged else { return }
            keeper.preferencesChanged()
            if !settings.preferredInputs.isEmpty { scheduleKeeper() }
        }
    }

    /// The switch-output shortcut: the next output in the cycle, with a HUD.
    func cycleOutput() {
        queue.async { [self] in
            guard running else { return }
            refresh()
            switch OutputCycle.step(from: defaultOutput, members: OutputCycle.members(of: devices, chosen: settings.cycle)) {
            case .switchTo(let device): switchOutput(to: device, announce: true)
            case .onlyOne(let device): feedback(.onlyOutput(device))
            case .noOutputs: feedback(.noOutputs(chosen: settings.cycle != nil))
            }
        }
    }

    /// An output picked in the menu. No HUD when it works (the menu itself was the feedback), one
    /// when it doesn't: the next menu would only show the old output still checked.
    func selectOutput(uid: String) {
        queue.async { [self] in
            guard running, let device = devices.first(where: { $0.uid == uid }) else { return }
            switchOutput(to: device, announce: false)
        }
    }

    /// An input picked in the menu: the user's own choice, which the preferred microphone respects.
    /// A HUD only if it fails, as for outputs.
    func selectInput(uid: String) {
        queue.async { [self] in
            guard running, let device = devices.first(where: { $0.uid == uid }), let id = objectIDs[uid] else { return }
            let status = SoundDeviceHAL.setDefault(kAudioHardwarePropertyDefaultInputDevice, to: id)
            guard status == noErr else {
                soundDevicesLog.error("input → \(device.name, privacy: .public) failed (\(status, privacy: .public))")
                feedback(.inputSwitchFailed(device))
                return
            }
            keeper.userChose(uid)
            soundDevicesLog.notice("input → \(device.name, privacy: .public) (picked in the menu)")
        }
    }

    /// The mute shortcut, the menu item and the status item: flips "mute all microphones".
    func toggleMicMute() {
        queue.async { [self] in
            guard running else { return }
            refresh()
            if book.isMuted { unmuteAll(announce: true) } else { muteAll() }
        }
    }

    // MARK: Listening

    private func listen() {
        let queue = self.queue
        // Which one fired, at debug level: the order the HAL posts a disconnect in (device list or
        // new default first) is what the unplug guard has to cope with.
        func changed(_ what: String) -> HALListener.Handler {
            { [weak self] _ in
                soundDevicesLog.debug("\(what, privacy: .public) changed")
                self?.refresh()
            }
        }
        // Every object ID is stale after a coreaudiod restart: forget them and listen afresh.
        let restarted: HALListener.Handler = { [weak self] _ in self?.serviceRestarted() }
        let registrations: [(String, () throws -> HALListener)] = [
            ("device list", { try .deviceList(queue: queue, handler: changed("device list")) }),
            ("default output", { try .defaultOutputDevice(queue: queue, handler: changed("default output")) }),
            // HALListener has no convenience for this one; it is the same kind of system listener.
            ("default input", {
                try HALListener(object: HAL.systemObject, address: HAL.address(kAudioHardwarePropertyDefaultInputDevice),
                                queue: queue, handler: changed("default input"))
            }),
            ("service restart", { try .serviceRestarted(queue: queue, handler: restarted) }),
        ]
        for (name, register) in registrations {
            do {
                listeners.append(try register())
            } catch {
                soundDevicesLog.error("can't listen for \(name, privacy: .public) changes: \(String(describing: error), privacy: .public)")
            }
        }
    }

    private func serviceRestarted() {
        guard running else { return }
        soundDevicesLog.notice("coreaudiod restarted; listening afresh")
        listeners.forEach { $0.cancel() }
        listeners = []
        cache = [:]
        listen()
        refresh()
    }

    // MARK: Refresh

    /// Re-reads the device list and the defaults. Returns the UIDs that left and the devices that
    /// are new to the features acting on them since the last read: a new object (plugged in,
    /// reconnected, or first seen), or one whose microphone showed up on a re-read. A device's
    /// facts are read once, when its object first appears, and again when it becomes a default it
    /// didn't look able to be (a headset whose microphone came up after it connected), or for
    /// every device with `rereadFacts`.
    @discardableResult
    private func readDevices(rereadFacts: Bool = false) -> (departed: Set<String>, arrived: [SoundDevice]) {
        guard let ids = SoundDeviceHAL.deviceIDs() else { return ([], []) }
        let current = Set(ids)
        cache = cache.filter { current.contains($0.key) }
        var arrived: [SoundDevice] = []
        func read(_ id: AudioObjectID) {
            let wasInput = cache[id]?.device?.isInput
            let device = SoundDeviceHAL.device(id)
            cache[id] = CachedDevice(device: device)
            if let device, wasInput == nil || (device.isInput && wasInput == false) { arrived.append(device) }
        }
        for id in ids where rereadFacts || cache[id] == nil { read(id) }
        let outputID = SoundDeviceHAL.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
        let inputID = SoundDeviceHAL.defaultDevice(kAudioHardwarePropertyDefaultInputDevice)
        if let id = outputID, cache[id]?.device?.isOutput == false { read(id) }
        if let id = inputID, cache[id]?.device?.isInput == false { read(id) }

        let before = Set(devices.map(\.uid))
        devices = []
        objectIDs = [:]
        for id in ids {
            guard let device = cache[id]?.device, objectIDs[device.uid] == nil else { continue }
            devices.append(device)
            objectIDs[device.uid] = id
        }
        defaultOutput = outputID.flatMap { cache[$0]?.device?.uid }
        defaultInput = inputID.flatMap { cache[$0]?.device?.uid }
        return (before.subtracting(devices.map(\.uid)), arrived)
    }

    /// A listener fired (or the engine started, or an intent is about to act): read, then let each
    /// feature react. Intents refresh rather than just read, so a change they come across still
    /// reaches the guard and the microphone mute.
    private func refresh(rereadFacts: Bool = false) {
        guard running else { return }
        let inputsBefore = published.map { Set($0.inputs.map(\.uid)) }
        let defaultInputBefore = defaultInput
        let (departed, arrived) = readDevices(rereadFacts: rereadFacts)

        let outputs = devices.filter(\.isOutput)
        handle(guardian.observe(now: scheduler.now, outputs: outputs, departed: departed, defaultOutput: defaultOutput))
        // After the default-output check, and from the same read: an app Per-App Audio routes to a
        // device that just left is on the speakers now, and the speakers go down here, on this
        // listener's own turn, ahead of Per-App Audio's coalesced rebuild of the app's tap.
        handle(guardian.observeRoutes(outputs: outputs, departed: departed, defaultOutput: defaultOutput,
                                      routes: RoutedOutputBoard.shared.current))

        if book.isMuted {
            silenceStragglers()
        } else {
            var restored = false
            for device in arrived where isMutable(device) && book.owed[device.uid] != nil {
                guard let id = objectIDs[device.uid] else { continue }
                let writes = book.reconnected(uid: device.uid, controls: SoundDeviceHAL.micControls(id))
                restored = true
                guard !writes.isEmpty else { continue }
                let failures = SoundDeviceHAL.apply(writes, to: id)
                soundDevicesLog.notice("\(device.name, privacy: .public) is back: restored\(failures > 0 ? " (\(failures) writes failed)" : "", privacy: .public)")
            }
            if restored { store.saveMicMute(book) }
        }

        // Only a change the keeper cares about (Tinker's own tap aggregates come and go often).
        if !settings.preferredInputs.isEmpty,
           inputsBefore != Set(devices.filter(\.isInput).map(\.uid)) || defaultInputBefore != defaultInput {
            scheduleKeeper()
        }
        publish()
    }

    private func handle(_ event: UnplugGuard.Event?) {
        switch event {
        case .fallback(let fallback)?: protectSpeakers(fallback)
        case .returned(let quietened)?: restoreSpeakers(quietened)
        case nil: break
        }
    }

    /// Per-App Audio published new routes: worth a look only while routes are what holds the
    /// speakers down (a route served again is one thing less they wait for; with none left they
    /// go up once the default output is elsewhere, which a later refresh sees by itself).
    /// Anything else the routes could mean waits for a device-list change, which is what makes a
    /// route matter.
    private func routesChanged() {
        guard running, guardian.quietened?.routes.isEmpty == false else { return }
        refresh()
    }

    // MARK: Output

    /// `announce` shows the new output in a HUD (the shortcut); a failure always gets one.
    private func switchOutput(to device: SoundDevice, announce: Bool) {
        guard let id = objectIDs[device.uid] else { return }
        let status = SoundDeviceHAL.setDefault(kAudioHardwarePropertyDefaultOutputDevice, to: id)
        guard status == noErr else {
            soundDevicesLog.error("output → \(device.name, privacy: .public) failed (\(status, privacy: .public))")
            feedback(.switchFailed(device))
            return
        }
        soundDevicesLog.notice("output → \(device.name, privacy: .public)")
        if announce {
            feedback(.switchedOutput(device, volume: OutputDeviceVolume.read(id).map(Double.init),
                                     muted: OutputDeviceVolume.isMuted(id)))
        }
        guard settings.cycleMovesAlerts else { return }
        // Give Sound settings' "Selected sound output device" the chance to move it first:
        // writing it then would pin the alerts to this one device.
        alertWork?.cancel()
        alertWork = scheduler.schedule(after: 0.25) { [weak self] in self?.moveAlerts(to: device) }
    }

    private func moveAlerts(to device: SoundDevice) {
        alertWork = nil
        // Not if the output has moved on meanwhile (another press, or the user elsewhere).
        guard running, let id = objectIDs[device.uid],
              SoundDeviceHAL.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) == id else { return }
        let current = SoundDeviceHAL.defaultDevice(kAudioHardwarePropertyDefaultSystemOutputDevice)
            .flatMap { cache[$0]?.device?.uid }
        guard let target = OutputCycle.alertTarget(movesAlerts: settings.cycleMovesAlerts, output: device,
                                                   currentAlert: current), target == device.uid else { return }
        let status = SoundDeviceHAL.setDefault(kAudioHardwarePropertyDefaultSystemOutputDevice, to: id)
        if status == noErr {
            soundDevicesLog.notice("sound effects → \(device.name, privacy: .public)")
        } else {
            soundDevicesLog.error("sound effects → \(device.name, privacy: .public) failed (\(status, privacy: .public))")
        }
    }

    // MARK: Unplug guard

    private func protectSpeakers(_ fallback: UnplugGuard.Fallback) {
        guard settings.guardMode != .off, let id = objectIDs[fallback.speakers.uid] else { return }
        let volume = OutputDeviceVolume.read(id).map(Double.init)
        let action = UnplugGuard.action(mode: settings.guardMode, level: settings.guardLevel, volume: volume,
                                        isMuted: OutputDeviceVolume.isMuted(id),
                                        canSetVolume: OutputDeviceVolume.hasSettableVolume(id),
                                        canMute: SoundDeviceHAL.hasSettableOutputMute(id))
        switch action {
        case .none:
            guardian.record(fallback, action: .none, levelBefore: volume)
            soundDevicesLog.notice("\(fallback.lost.name, privacy: .public) disconnected; \(fallback.speakers.name, privacy: .public) already quiet (\(volume.map { String(format: "%.2f", $0) } ?? "no volume", privacy: .public))")
            return
        case .lower(let level):
            OutputDeviceVolume.write(Float(level), to: id)
        case .mute:
            OutputDeviceVolume.setMuted(true, id)
        }
        guardian.record(fallback, action: action, levelBefore: volume)
        soundDevicesLog.notice("\(fallback.lost.name, privacy: .public) disconnected; \(fallback.speakers.name, privacy: .public) \(String(describing: action), privacy: .public)")
        feedback(.guardedSpeakers(fallback, action))
    }

    /// What the speakers stood in for is back and they are no longer the default output, so
    /// nothing that follows the default is playing through them: put back what the guard changed,
    /// unless the user has changed it since. No HUD.
    private func restoreSpeakers(_ quietened: UnplugGuard.Quietened) {
        guard let id = objectIDs[quietened.speakers] else { return }
        let name = devices.first { $0.uid == quietened.speakers }?.name ?? quietened.speakers
        // `UnplugGuard` only reports a return while the speakers are not the default output. Held
        // to here as well, because this is the one place Tinker turns a speaker up on its own: if
        // they are the output after all, they stay where they are and the user decides.
        guard defaultOutput != quietened.speakers else {
            soundDevicesLog.notice("\(name, privacy: .public) are the output; left quiet")
            return
        }
        let volume = OutputDeviceVolume.read(id).map(Double.init)
        switch UnplugGuard.restore(quietened, volume: volume, isMuted: OutputDeviceVolume.isMuted(id)) {
        case .none:
            soundDevicesLog.notice("\(name, privacy: .public) changed since the guard quietened them; left as they are")
        case .volume(let level):
            OutputDeviceVolume.write(Float(level), to: id)
            soundDevicesLog.notice("\(name, privacy: .public) back to \(String(format: "%.2f", level), privacy: .public) now that what they stood in for is back")
        case .unmute:
            OutputDeviceVolume.setMuted(false, id)
            soundDevicesLog.notice("\(name, privacy: .public) unmuted now that what they stood in for is back")
        }
    }

    // MARK: Microphones

    /// Aggregates are left to their member devices, which are muted directly.
    private func isMutable(_ device: SoundDevice) -> Bool {
        device.isInput && device.transport != .aggregate
    }

    private func muteAll() {
        // Fresh facts for every device: a microphone must not escape on a stale channel count.
        readDevices(rereadFacts: true)
        book.beginMute()
        mutedObjects = []
        reportedLive = []
        var silenced: [String] = []
        var unmutable: [String] = []
        for device in devices where isMutable(device) {
            guard let id = objectIDs[device.uid] else { continue }
            mutedObjects.insert(id)
            guard let writes = book.silence(uid: device.uid, controls: SoundDeviceHAL.micControls(id)) else {
                unmutable.append(device.name)
                reportedLive.insert(device.uid)
                continue
            }
            if SoundDeviceHAL.apply(writes, to: id) < writes.count {
                silenced.append(device.name)
            } else {
                unmutable.append(device.name)
                reportedLive.insert(device.uid)
            }
        }
        store.saveMicMute(book)
        soundDevicesLog.notice("microphones muted: \(silenced.joined(separator: ", "), privacy: .public)\(unmutable.isEmpty ? "" : "; can't mute \(unmutable.joined(separator: ", "))", privacy: .public)")
        publish()
        feedback(.micsMuted(silenced: silenced, unmutable: unmutable))
        scheduleMicCheck()
    }

    /// While muted: silences every input this mute hasn't dealt with yet (one that connected, one
    /// whose microphone only showed up on a later read), then looks again shortly.
    private func silenceStragglers() {
        mutedObjects.formIntersection(objectIDs.values)
        var dealt = false
        for device in devices where isMutable(device) {
            guard let id = objectIDs[device.uid], mutedObjects.insert(id).inserted else { continue }
            dealt = true
            guard let writes = book.silence(uid: device.uid, controls: SoundDeviceHAL.micControls(id)) else {
                soundDevicesLog.notice("can't mute \(device.name, privacy: .public) yet: no control to mute it with")
                continue
            }
            let failures = SoundDeviceHAL.apply(writes, to: id)
            soundDevicesLog.notice("muted \(device.name, privacy: .public) too\(failures > 0 ? " (\(failures) writes failed)" : "", privacy: .public)")
        }
        guard dealt else { return }
        store.saveMicMute(book)
        scheduleMicCheck()
    }

    /// Trailing, and only while muted: one more look after things settle.
    private func scheduleMicCheck() {
        micCheckWork?.cancel()
        micCheckWork = scheduler.schedule(after: Self.micCheckDelay) { [weak self] in self?.checkMics() }
    }

    /// The second look while muted: with fresh facts, every input is silenced that hasn't been
    /// (its controls weren't there yet) or no longer reads silenced (the write didn't take, or it
    /// reset itself as it settled). One that still can't be muted gets a HUD, once.
    private func checkMics() {
        micCheckWork = nil
        guard running, book.isMuted else { return }
        refresh(rereadFacts: true)
        var live: [SoundDevice] = []
        var fixed: [String] = []
        for device in devices where isMutable(device) {
            guard let id = objectIDs[device.uid] else { continue }
            let controls = SoundDeviceHAL.micControls(id)
            let writes: [MicWrite]
            if book.saved[device.uid] == nil {
                guard let first = book.silence(uid: device.uid, controls: controls) else {
                    live.append(device)
                    continue
                }
                writes = first
            } else {
                writes = book.resilence(uid: device.uid, controls: controls)
            }
            guard !writes.isEmpty else { continue }
            // Strict here: one channel left open is a microphone that still hears.
            if SoundDeviceHAL.apply(writes, to: id) > 0 {
                live.append(device)
            } else {
                fixed.append(device.name)
            }
        }
        if !fixed.isEmpty {
            store.saveMicMute(book)
            soundDevicesLog.notice("muted on a second look: \(fixed.joined(separator: ", "), privacy: .public)")
        }
        let liveUIDs = Set(live.map(\.uid))
        guard !live.isEmpty else {
            reportedLive = []
            return
        }
        soundDevicesLog.error("can't mute \(live.map(\.name).joined(separator: ", "), privacy: .public) while the microphones are muted")
        guard !liveUIDs.isSubset(of: reportedLive) else { return }
        reportedLive = liveUIDs
        feedback(.micsStillLive(live.map(\.name)))
    }

    private func unmuteAll(announce: Bool) {
        micCheckWork?.cancel()
        micCheckWork = nil
        mutedObjects = []
        reportedLive = []
        let restores = book.endMute(connected: Set(devices.map(\.uid)))
        var failures = 0
        for (uid, writes) in restores {
            guard let id = objectIDs[uid] else { continue }
            failures += SoundDeviceHAL.apply(writes, to: id)
        }
        store.saveMicMute(book)
        soundDevicesLog.notice("microphones unmuted: \(restores.count, privacy: .public) restored, \(self.book.owed.count, privacy: .public) owed until they reconnect\(failures > 0 ? ", \(failures) writes failed" : "", privacy: .public)")
        publish()
        if announce { feedback(.micsUnmuted) }
    }

    // MARK: Preferred microphone

    /// Trailing: a burst of listener calls (a headset connecting fires the list and the default
    /// input) is judged once, after it settles.
    private func scheduleKeeper() {
        keeperWork?.cancel()
        keeperWork = scheduler.schedule(after: PreferredInputKeeper.settleDelay) { [weak self] in self?.runKeeper() }
    }

    private func runKeeper() {
        keeperWork = nil
        guard running else { return }
        let decision = keeper.evaluate(now: scheduler.now, preferred: settings.preferredInputs.map(\.uid),
                                       inputs: Set(devices.filter(\.isInput).map(\.uid)), current: defaultInput)
        switch decision {
        case .stay(let reason):
            if reason == .backingOff || reason == .userChoice {
                soundDevicesLog.debug("preferred microphone: leaving the input alone (\(String(describing: reason), privacy: .public))")
            }
        case .switchTo(let uid):
            guard let device = devices.first(where: { $0.uid == uid }), let id = objectIDs[uid] else { return }
            let replaced = devices.first { $0.uid == defaultInput }
            let status = SoundDeviceHAL.setDefault(kAudioHardwarePropertyDefaultInputDevice, to: id)
            guard status == noErr else {
                soundDevicesLog.error("preferred microphone \(device.name, privacy: .public) failed (\(status, privacy: .public))")
                return
            }
            keeper.didSwitch(to: uid, at: scheduler.now)
            defaultInput = uid
            soundDevicesLog.notice("input → \(device.name, privacy: .public) (preferred, instead of \(replaced?.name ?? "none", privacy: .public))")
            publish()
            feedback(.keptPreferredInput(device, instead: replaced))
        }
    }

    // MARK: Main-thread delivery

    private func publish() {
        let state = SoundDevicesState(devices: devices, defaultOutput: defaultOutput, defaultInput: defaultInput,
                                      micsMuted: book.isMuted)
        guard state != published else { return }
        published = state
        DispatchQueue.main.async { [weak self] in self?.onState?(state) }
    }

    private func feedback(_ feedback: SoundDevicesFeedback) {
        DispatchQueue.main.async { [weak self] in self?.onFeedback?(feedback) }
    }
}
