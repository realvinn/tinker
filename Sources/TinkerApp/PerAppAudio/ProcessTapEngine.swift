import AppKit
import AudioToolbox
import CoreAudio
import TinkerCore

/// Per-app volume, boost, mute and routing: one `ProcessTap` per controlled app (turned down or
/// up, muted or routed), covering every process of it, and an `AudioEngineSnapshot` of the apps
/// for the mixer.
///
/// **Apps, not processes.** A process belongs to the app that owns it (`AppIdentityCache`):
/// Chrome's helpers to Chrome, WebKit's GPU process to the app hosting the web view. One group per
/// owning app, one settings key (its bundle ID), one tap mixing all its processes. A helper that
/// appears or exits changes the tap's process list in place, with no rebuild. Settings saved
/// under the old per-process keys move to the owner's key the first time the app is seen.
///
/// **Persistent taps.** A controlled app keeps its tap for as long as it runs; only the IO starts
/// and stops with its playback (see `ProcessTap`). Its next sound is therefore controlled from
/// the start (silent for the ~30 ms our IO takes to come up, never loud), and an idle controlled
/// app costs no thread and no coreaudiod work.
///
/// **Threading.** This class is the main-thread face. Behind it one serial queue ("AudioEngine")
/// owns every tap and aggregate create/destroy, every HAL read and all engine state. Main only
/// sends intents (volume, mute, route, device gain, mixer visible) and receives finished
/// snapshots, so a slow coreaudiod round trip never stalls the menu bar or the Touch Bar.
///
/// **Events, not polling.** Core Audio listeners drive everything, coalesced at 200 ms: the
/// process list, the default output and alert devices, the device list and coreaudiod restarts
/// on the system object; "is playing" (IsRunning + Devices(output), E2) on each process the
/// engine follows; and alive / sample rate / stream layout on each device a tap renders to. Two
/// edges skip the window, because a controlled app loses audio while they wait: the process
/// list (a new process plays unmuted until its app's tap takes it in) and a controlled app
/// starting to play (its tap mutes it until our IO runs).
/// While the mixer is closed it follows only controlled apps. With no controlled app playing,
/// Tinker runs no IO and no timer here at all.
///
/// `settingsFor` and `deviceGainFor` are called on the engine queue: they must be thread-safe
/// (UserDefaults-backed reads and HAL reads are). Set them, and the other hooks, before `start()`.
final class ProcessTapEngine {
    /// Every published change, on main.
    var onSnapshot: ((AudioEngineSnapshot) -> Void)?
    /// The playing apps (`snapshot.apps`), on main, when they change.
    var onApps: (([AudioApp]) -> Void)?
    /// Per-app settings by settings key, as persisted. Called on the engine queue, once per key
    /// until `applySettings(bundleID:)` says it changed; the intents below update the engine's
    /// copy directly.
    var settingsFor: ((String) -> AppAudioSettings)?
    /// The software volume of an output device by UID (1 unless the device has no settable
    /// hardware volume and the user turned it down). Called on the engine queue.
    var deviceGainFor: ((String) -> Float)?
    /// Where per-app settings are persisted, in `AudioMixerModel`'s layout: settings saved under
    /// a process's old key move to its owning app's key here (`AudioSettingsMigration`), on the
    /// engine queue. nil turns migration off (probes).
    var legacySettingsStore: KeyValueStore? = DefaultsStore()
    /// Probes only: fixed identities for chosen processes (see `AppIdentityCache.Override`).
    var identityOverride: AppIdentityCache.Override?
    /// The capture permission, read before building a tap. Called on the engine queue.
    var captureAccess: () -> AudioCaptureAccess = caAudioCaptureAccess
    /// How each tap build and IO start ended (a failing call's stage and OSStatus, or
    /// `.started`), for the mixer's permission notice. Called on the engine queue: thread-safe.
    var onTapStart: ((TapStartReport) -> Void)?

    /// The latest snapshot delivered to main.
    private(set) var snapshot = AudioEngineSnapshot.empty

    private let core = AudioEngineCore()
    private var running = false
    /// Bumped on start and stop, so a snapshot from before a stop never lands after it.
    private var session: UInt64 = 0
    private var workspaceObservers: [NSObjectProtocol] = []
    /// The last value each intent sent per key: a drag that repeats a value costs nothing.
    private var sentVolume: [String: Float] = [:]
    private var sentMuted: [String: Bool] = [:]
    private var sentRoute: [String: String?] = [:]

    func start() {
        guard !running else { return }
        running = true
        session += 1
        core.start(session: session,
                   hooks: .init(settings: settingsFor ?? { _ in AppAudioSettings() },
                                deviceGain: deviceGainFor ?? { _ in 1 },
                                legacyStore: legacySettingsStore,
                                identityOverride: identityOverride,
                                captureAccess: captureAccess,
                                tapStart: onTapStart ?? { _ in })) { [weak self] snapshot, session in
            DispatchQueue.main.async { self?.receive(snapshot, session: session) }
        }
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil,
                               queue: .main) { [core] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                if let pid = app?.processIdentifier { core.appTerminated(pid: pid) }
            },
            // Devices may have come and gone while asleep, and an aggregate's IO can come back
            // stalled: re-check everything.
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                               queue: .main) { [core] _ in core.systemDidWake() },
        ]
    }

    func stop() {
        guard running else { return }
        running = false
        session += 1
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers = []
        forgetSent()
        core.stop()
        snapshot = .empty
        onSnapshot?(.empty)
        onApps?([])
    }

    /// Hold (`true`) or release (`false`) the mixer's demand. While held, the engine follows every
    /// process's run state, `snapshot.groups` lists every playing app, and taps meter their
    /// level (`AudioAppGroup.peak`, about 15 times a second while any controlled app plays).
    /// Released, it goes back to following only controlled apps, 2 s later (so a quick reopen
    /// costs nothing). Idempotent.
    func setMixerVisible(_ visible: Bool) { core.setMixerVisible(visible) }

    /// Re-read the process and device lists now instead of waiting for the next notification.
    func refreshNow() { core.refreshNow() }

    /// Set an app's volume (0…2; clamped). A running tap follows within one IO cycle, ramped
    /// across the buffer; crossing 100% builds or releases the tap. Repeating the last value sent
    /// does nothing. The engine doesn't persist it: save it in the model too.
    func setVolume(_ volume: Float, for key: String) {
        let volume = AppAudioSettings(volume: volume).clampedVolume
        guard sentVolume[key] != volume else { return }
        sentVolume[key] = volume
        core.update(key) { $0.volume = volume }
    }

    /// Mute or unmute an app. Faded over one buffer, so no click. Save it in the model too.
    func setMuted(_ muted: Bool, for key: String) {
        guard sentMuted[key] != muted else { return }
        sentMuted[key] = muted
        core.update(key) { $0.muted = muted }
    }

    /// Route an app to a device (nil: its own device). Built before the old route is torn down,
    /// so there is no gap. Save it in the model too.
    func setRoute(_ uid: String?, for key: String) {
        if let sent = sentRoute[key], sent == uid { return }
        sentRoute[key] = .some(uid)
        core.update(key) { $0.outputDeviceUID = uid }
    }

    /// The persisted settings for `bundleID` (a settings key) changed some other way: re-read
    /// them through `settingsFor` and apply. Volume and mute reach a running tap within one IO
    /// cycle; route changes rebuild.
    func applySettings(bundleID key: String) {
        sentVolume[key] = nil
        sentMuted[key] = nil
        sentRoute[key] = nil
        core.settingsChanged(key: key)
    }

    /// Apply a device's software volume to the taps rendering to it. A live value, so this
    /// never tears a tap down the way a route change does.
    func applyDeviceGain(uid: String) { core.deviceGainChanged(uid: uid) }

    private func forgetSent() {
        sentVolume = [:]
        sentMuted = [:]
        sentRoute = [:]
    }

    private func receive(_ next: AudioEngineSnapshot, session: UInt64) {
        guard running, session == self.session else { return }
        let apps = next.apps
        let appsChanged = apps != snapshot.apps
        snapshot = next
        onSnapshot?(next)
        if appsChanged { onApps?(apps) }
    }
}

/// The engine proper. Everything here runs on `queue`; the entry points hop onto it.
private final class AudioEngineCore {
    struct Hooks {
        var settings: (String) -> AppAudioSettings
        var deviceGain: (String) -> Float
        var legacyStore: KeyValueStore?
        var identityOverride: AppIdentityCache.Override?
        var captureAccess: () -> AudioCaptureAccess
        var tapStart: (TapStartReport) -> Void
    }

    /// One controlled app's tap and what it was built for.
    private final class TapUnit {
        let key: String
        /// The tap in force: persistent while the app runs; its IO runs while the app plays.
        var tap: ProcessTap?
        /// A replacement coming up silent beside `tap` while the app plays, until its IO has run.
        var pending: ProcessTap?
        /// The saved route as of the last reconcile (nil: follow the app / the default).
        var route: String?
        var phase: AudioTapStatus.Phase = .live
        /// Why the tap is `.failed`; nil otherwise.
        var failure: AudioTapStatus.Failure?
        /// The OSStatus of the last tap call that failed since the last success, for `failure`.
        var lastStatus: Int32?
        /// Something about the tap's device changed under it (sample rate, stream layout), the
        /// health check wants a fresh one, or it can't start: build anew even for the same target.
        var needsRebuild = false
        /// Builds that failed in a row; reset by a success or by a settings change.
        var failures = 0
        var retry: ScheduledWork?
        /// Retries ran out, or the health check gave up on a stalled tap: nothing is built until
        /// something changes (the app's settings, a device, a new process of the app, a wake).
        var blocked = false
        /// Set when the app left control while still playing: the tap stays, at the app's own
        /// level, until then.
        var releaseAt: TimeInterval?
        var releaseWork: ScheduledWork?
        var health: TapHealth
        /// The level metered since the last reading (0 unless metering).
        var peak: Float = 0

        init(key: String, now: TimeInterval) {
            self.key = key
            self.health = TapHealth(now: now)
        }
    }

    /// A process object from Core Audio's list.
    private struct Process {
        let object: AudioObjectID
        let pid: pid_t
        let caBundleID: String?
        let identity: AppIdentity
        /// Tinker itself: tracked only so scans skip it. Never tapped (we'd capture our own
        /// re-rendered audio), never listed.
        let isSelf: Bool
        /// IsRunning + Devices(output), while the engine follows this process.
        var listeners: [HALListener] = []
        /// Meaningful only while followed; false otherwise.
        var runningOutput = false
        /// When `runningOutput` last turned true (engine clock).
        var outputSince: TimeInterval?

        var key: String { identity.key }
        var isFollowed: Bool { !listeners.isEmpty }

        mutating func setRunningOutput(_ running: Bool, now: TimeInterval) {
            if running && !runningOutput { outputSince = now }
            if !running { outputSince = nil }
            runningOutput = running
        }
    }

    /// What the engine knows about a device object. Read once per object: UIDs and names don't
    /// change, and a new object appears whenever a device comes back.
    private struct Device {
        let uid: String
        let name: String
        let hasOutput: Bool
        /// For the mixer row's routing icon (`SoundDevice.symbolName`).
        let transport: SoundDevice.Transport
        /// A device the mixer may route to: has outputs and isn't one of our tap aggregates.
        var isTarget: Bool { hasOutput && !caIsTinkerAggregate(uid: uid) }
    }

    /// The listeners on a device some tap renders to, and its format when they were installed.
    private struct DeviceWatch {
        var listeners: [HALListener]
        let sampleRate: Float64?
        let outputLayout: [Int]?
    }

    private let queue = DispatchQueue(label: "dev.tinker.app.AudioEngine", qos: .userInitiated)
    private lazy var scheduler = QueueScheduler(queue: queue)
    private let ownPID = getpid()

    private var active = false
    private var session: UInt64 = 0
    private var hooks = Hooks(settings: { _ in AppAudioSettings() }, deviceGain: { _ in 1 }, legacyStore: nil,
                              identityOverride: nil, captureAccess: { .unknown }, tapStart: { _ in })
    private var publish: (AudioEngineSnapshot, UInt64) -> Void = { _, _ in }

    // Discovery.
    private var systemListeners: [HALListener] = []
    private var processes: [AudioObjectID: Process] = [:]
    /// Settings key → its processes (Tinker's own excluded).
    private var members: [String: Set<AudioObjectID>] = [:]
    private var devices: [AudioObjectID: Device] = [:]
    /// Device objects in HAL order.
    private var deviceOrder: [AudioObjectID] = []
    private var defaultOutput: AudioObjectID?
    private var defaultSystemOutput: AudioObjectID?
    private var deviceWatches: [AudioObjectID: DeviceWatch] = [:]
    private var needsProcessRescan = false
    private var needsDeviceRescan = false
    private var dirtyProcesses: Set<AudioObjectID> = []
    private var dirtyDevices: Set<AudioObjectID> = []
    private lazy var coalescer = Coalescer(window: 0.2, scheduler: scheduler) { [unowned self] in
        self.refresh()
    }
    /// The mixer's demand for the full list. A 2 s grace keeps a quick close-and-reopen free.
    private lazy var mixerDemand = DemandSet<String>(
        stopGrace: 2, scheduler: scheduler,
        onStart: { [unowned self] in self.followAll(true) },
        onStop: { [unowned self] in self.followAll(false) })
    private var followingAll = false
    /// False until the first process scan after a start: processes found then were already
    /// running before the engine was, so output they have going is not a sound that just started.
    private var scannedOnce = false

    // Settings.
    private var settingsCache: [String: AppAudioSettings] = [:]
    /// The device each app last played to on its own, and the default output at that moment:
    /// where an idle app will play next (see `resolveTarget`).
    private var playedTo: [String: (uid: String, defaultUID: String?)] = [:]
    private var access: AudioCaptureAccess?
    private var accessReadAt: TimeInterval = -.infinity

    // Taps.
    private var units: [String: TapUnit] = [:]
    private var tokens = BuildTokens<String>()
    private var identities = AppIdentityCache()
    /// Old taps fading out after a swap, until they have rendered their last ramp.
    private var retiring: [ObjectIdentifier: ProcessTap] = [:]
    private var healthWork: ScheduledWork?
    private var meterWork: ScheduledWork?
    private var lastPublished: AudioEngineSnapshot?
    private var settlePending = false

    /// Retries after a failed build: 0.25 s, doubling, then give up until something changes.
    private static let retryDelays: [TimeInterval] = [0.25, 0.5, 1, 2]
    /// How long a replacement tap may take to run its first IO cycle before it counts as failed.
    private static let firstCycleTimeout: TimeInterval = 1.5
    /// A tap whose app left control while playing stays this long at the app's own level, so a
    /// drag across 100% doesn't build and destroy a tap per crossing.
    private static let releaseDelay: TimeInterval = 0.5
    /// A just-started process: its first tap starts at the target gain instead of fading from 1.
    private static let freshOutputWindow: TimeInterval = 0.3
    /// How often running taps are checked (`TapHealth`).
    private static let healthInterval: TimeInterval = 2
    /// After wake, the first IO check comes this soon.
    private static let wakeCheckDelay: TimeInterval = 1.5
    /// Meter readings while the mixer is open and a controlled app plays.
    private static let meterInterval: TimeInterval = 1.0 / 15
    /// How long a permission reading is trusted before TCC is asked again.
    private static let accessTTL: TimeInterval = 5

    // MARK: Entry points (any thread → queue)

    func start(session: UInt64, hooks: Hooks, publish: @escaping (AudioEngineSnapshot, UInt64) -> Void) {
        queue.async { [self] in
            teardownAll()
            active = true
            self.session = session
            self.hooks = hooks
            self.publish = publish
            identities = AppIdentityCache(override: hooks.identityOverride)
            installSystemListeners()
            needsDeviceRescan = true
            needsProcessRescan = true
            coalescer.fireNow()
        }
    }

    func stop() {
        queue.async { [self] in
            active = false
            teardownAll()
        }
    }

    func setMixerVisible(_ visible: Bool) {
        queue.async { [self] in
            guard active else { return }
            mixerDemand.set("mixer", visible)
        }
    }

    func refreshNow() {
        queue.async { [self] in
            guard active else { return }
            needsDeviceRescan = true
            needsProcessRescan = true
            coalescer.fireNow()
        }
    }

    /// The persisted settings changed: forget the engine's copy and apply the new ones.
    func settingsChanged(key: String) {
        queue.async { [self] in
            guard active else { return }
            settingsCache[key] = nil
            settingsDidChange(key)
        }
    }

    /// An intent: change the engine's copy of `key`'s settings and apply it.
    func update(_ key: String, _ change: @escaping (inout AppAudioSettings) -> Void) {
        queue.async { [self] in
            guard active else { return }
            let before = settings(key)
            var after = before
            change(&after)
            after.volume = after.clampedVolume
            guard after != before else { return }
            settingsCache[key] = after
            settingsDidChange(key)
        }
    }

    func deviceGainChanged(uid: String) {
        queue.async { [self] in
            guard active else { return }
            for unit in units.values where unit.releaseAt == nil {
                guard let tap = unit.tap, tap.outputUID == uid else { continue }
                tap.state.deviceGain = deviceGain(route: unit.route, target: uid)
            }
        }
    }

    func appTerminated(pid: pid_t) {
        queue.async { [self] in identities.evict(pid: pid) }
    }

    func systemDidWake() {
        queue.async { [self] in
            guard active else { return }
            needsDeviceRescan = true
            for (object, process) in processes where process.isFollowed { dirtyProcesses.insert(object) }
            // A wake is exactly when an aggregate comes back stalled: whatever the health check
            // spent or gave up before the sleep, a stall now gets its full set of rebuilds.
            for unit in units.values {
                unit.blocked = false
                unit.health.reset()
            }
            coalescer.trigger()
            // Check the taps' IO soon instead of up to a full interval later.
            if units.values.contains(where: { $0.tap?.isRunning == true }) {
                healthWork?.cancel()
                healthWork = scheduler.schedule(after: Self.wakeCheckDelay) { [weak self] in
                    guard let self else { return }
                    self.healthWork = nil
                    self.checkHealth()
                }
            }
        }
    }

    // MARK: Settings

    /// `key`'s settings: the engine's copy, loaded once from `settingsFor`.
    private func settings(_ key: String) -> AppAudioSettings {
        if let cached = settingsCache[key] { return cached }
        var loaded = hooks.settings(key)
        loaded.volume = loaded.clampedVolume
        settingsCache[key] = loaded
        return loaded
    }

    private func settingsDidChange(_ key: String) {
        let settings = settings(key)
        // Live values first: a slider move reaches the audio within one IO cycle.
        if let unit = units[key] {
            unit.failures = 0
            unit.blocked = false
            unit.health.reset()
            if let tap = unit.tap, unit.releaseAt == nil { applyGainAndMute(tap, settings) }
        }
        // The app may have just come under control (or left it): follow its processes
        // accordingly, then reconcile. Structural changes (a tap to build, drop or move) go
        // through the build tokens, so a burst of slider events is one reconcile.
        for object in members[key] ?? [] { syncFollow(object) }
        requestReconcile(key)
        settle()
    }

    /// Move settings saved under a process's old keys to its app's key, before anything reads
    /// them.
    private func adoptLegacySettings(_ identity: AppIdentity) {
        guard let store = hooks.legacyStore, !identity.legacyKeys.isEmpty else { return }
        if let from = AudioSettingsMigration.adopt(legacy: identity.legacyKeys, into: identity.key, store: store) {
            settingsCache[identity.key] = nil
            audioLog.notice("moved per-app audio settings from \(from, privacy: .public) to \(identity.key, privacy: .public)")
        }
    }

    // MARK: Listeners

    private func installSystemListeners() {
        // Not coalesced: a new process of a controlled app plays unmuted until the rescan adds it
        // to the app's tap, so it can't wait out a window some unrelated refresh opened. This
        // costs no extra rescans: the list posts twice per change (E2), and the second post would
        // book a trailing rescan anyway.
        let processList: HALListener.Handler = { [weak self] _ in
            guard let self, self.active else { return }
            self.needsProcessRescan = true
            self.coalescer.fireNow()
        }
        let deviceChange: HALListener.Handler = { [weak self] _ in
            guard let self, self.active else { return }
            self.needsDeviceRescan = true
            self.coalescer.trigger()
        }
        let restarted: HALListener.Handler = { [weak self] _ in self?.serviceRestarted() }
        let make: [() throws -> HALListener] = [
            { try HALListener.processObjectList(queue: self.queue, handler: processList) },
            { try HALListener.defaultOutputDevice(queue: self.queue, handler: deviceChange) },
            { try HALListener.defaultSystemOutputDevice(queue: self.queue, handler: deviceChange) },
            { try HALListener.deviceList(queue: self.queue, handler: deviceChange) },
            { try HALListener.serviceRestarted(queue: self.queue, handler: restarted) },
        ]
        systemListeners = make.compactMap { try? $0() }
    }

    /// coreaudiod restarted (a crash, or `sudo killall coreaudiod`, the usual audio fix). Every
    /// object ID held before is stale: taps, aggregates, IOProcs, process and device objects, and
    /// the listeners on them. The taps died with the old server, so every controlled app is
    /// playing untouched right now. Forget all of it without calling the HAL on a stale ID
    /// (destroying a stale tap can hang), then rebuild from fresh lists: the same reconcile that
    /// runs at start puts the taps back.
    private func serviceRestarted() {
        guard active else { return }
        audioLog.notice("coreaudiod restarted; rebuilding per-app audio")
        for unit in units.values {
            unit.retry?.cancel()
            unit.releaseWork?.cancel()
            unit.pending?.abandon()
            unit.tap?.abandon()
        }
        units = [:]
        for tap in retiring.values { tap.abandon() }
        retiring = [:]
        // Any reconcile or swap still in flight belongs to the old server: its token goes stale.
        tokens.reset()
        healthWork?.cancel()
        healthWork = nil
        meterWork?.cancel()
        meterWork = nil
        // Registrations died with the server. Removing them fails harmlessly ('!obj'); the
        // system-object ones are installed again below.
        systemListeners.forEach { $0.cancel() }
        for process in processes.values { process.listeners.forEach { $0.cancel() } }
        for watch in deviceWatches.values { watch.listeners.forEach { $0.cancel() } }
        systemListeners = []
        processes = [:]
        members = [:]
        // The rescan finds the old processes as new objects. Their output isn't a sound that just
        // started: they have been playing untouched since their taps died, so the first taps fade
        // down from that full level rather than jumping to the target on the first buffer.
        scannedOnce = false
        deviceWatches = [:]
        devices = [:]
        deviceOrder = []
        defaultOutput = nil
        defaultSystemOutput = nil
        dirtyProcesses = []
        dirtyDevices = []
        installSystemListeners()
        needsDeviceRescan = true
        needsProcessRescan = true
        coalescer.cancel()
        coalescer.fireNow()
    }

    /// Start or stop following one process: IsRunning + Devices(output) together see every output
    /// edge; neither does alone (E2). Registered first, then read, so an edge between the two
    /// can't be lost.
    ///
    /// `justAppeared`: the process only now showed up in Core Audio's list, so output it is already
    /// running only just started. Otherwise output found running has been going for a while (the
    /// app came under control, or the mixer opened), and its first tap fades in from full level.
    private func syncFollow(_ object: AudioObjectID, justAppeared: Bool = false) {
        guard var process = processes[object], !process.isSelf else { return }
        let want = followingAll || settings(process.key).needsTap || units[process.key] != nil
        guard want != process.isFollowed else { return }
        if want {
            let changed: HALListener.Handler = { [weak self] _ in
                guard let self, self.active else { return }
                self.outputChanged(object)
            }
            // If even IsRunning can't register, the process is gone; the list listener drops it.
            guard let running = try? HALListener.processIsRunning(object, queue: queue, handler: changed) else { return }
            process.listeners = [running]
            if let devices = try? HALListener.processDevices(object, scope: kAudioObjectPropertyScopeOutput,
                                                             queue: queue, handler: changed) {
                process.listeners.append(devices)
            }
            process.setRunningOutput(caIsProcessRunningOutput(object),
                                     now: justAppeared ? scheduler.now : -.infinity)
        } else {
            process.listeners.forEach { $0.cancel() }
            process.listeners = []
            process.setRunningOutput(false, now: scheduler.now)
        }
        processes[object] = process
    }

    /// A followed process's IsRunning or Devices(output) fired. Coalesced like every other change,
    /// except the one edge that can't wait: a controlled app starting to play while its tap's IO is
    /// stopped. The tap mutes the app until our IO runs, so a refresh held back to the end of the
    /// 200 ms window would lose the start of the sound, and the window is often open: every IO
    /// edge posts both properties, and every build of our own aggregates posts the device list.
    /// That edge refreshes at once: our IO starts within the ~30 ms `AudioDeviceStart` takes.
    /// (Stops stay coalesced: a stop acted on late costs nothing but a few silent cycles, and an
    /// IO still running when the app starts again needs no start at all.)
    private func outputChanged(_ object: AudioObjectID) {
        dirtyProcesses.insert(object)
        if let process = processes[object], !process.runningOutput,
           let tap = units[process.key]?.tap, !tap.isRunning,
           caIsProcessRunningOutput(object) {
            coalescer.fireNow()
        } else {
            coalescer.trigger()
        }
    }

    private func followAll(_ all: Bool) {
        guard active else { return }
        followingAll = all
        for object in Array(processes.keys) { syncFollow(object) }
        reconcileAll()
        settle()
    }

    /// Listen to every device a tap renders to: a device dying, or changing sample rate or stream
    /// layout (AirPods dropping from A2DP to the call profile), leaves a tap on it silent. A new
    /// speaker configuration (its preferred stereo pair) only moves where the taps write, live.
    private func syncDeviceWatches() {
        var inUse = Set<AudioObjectID>()
        for unit in units.values {
            for tap in [unit.tap, unit.pending].compactMap({ $0 }) {
                if let device = deviceID(forUID: tap.outputUID) { inUse.insert(device) }
            }
        }
        for (device, watch) in deviceWatches where !inUse.contains(device) {
            watch.listeners.forEach { $0.cancel() }
            deviceWatches[device] = nil
        }
        for device in inUse where deviceWatches[device] == nil {
            let changed: HALListener.Handler = { [weak self] _ in
                guard let self, self.active else { return }
                self.dirtyDevices.insert(device)
                self.coalescer.trigger()
            }
            let speakers: HALListener.Handler = { [weak self] _ in
                guard let self, self.active else { return }
                self.stereoPairChanged(device)
            }
            let listeners = [
                try? HALListener.deviceIsAlive(device, queue: queue, handler: changed),
                try? HALListener.deviceNominalSampleRate(device, queue: queue, handler: changed),
                try? HALListener.deviceStreamConfiguration(device, queue: queue, handler: changed),
                try? HALListener(object: device,
                                 address: HAL.address(kAudioDevicePropertyPreferredChannelsForStereo,
                                                      scope: kAudioObjectPropertyScopeOutput),
                                 queue: queue, handler: speakers),
            ].compactMap { $0 }
            deviceWatches[device] = DeviceWatch(
                listeners: listeners, sampleRate: caDeviceNominalSampleRate(device),
                outputLayout: caStreamChannelCounts(device, scope: kAudioObjectPropertyScopeOutput))
        }
    }

    /// The device's speaker configuration changed: every tap on it writes to the new pair from
    /// its next cycle. No rebuild: the pair is a value the render reads each cycle.
    private func stereoPairChanged(_ device: AudioObjectID) {
        guard let uid = devices[device]?.uid else { return }
        let pair = caDevicePreferredStereoPair(device)
        for unit in units.values {
            for tap in [unit.tap, unit.pending].compactMap({ $0 }) where tap.outputUID == uid {
                tap.state.setStereoPair(pair)
            }
        }
    }

    // MARK: Refresh (coalesced)

    /// One pass over everything the listeners flagged since the last one. Only what changed is
    /// reconciled: our own aggregates appearing in the device list on every build, say, move
    /// nothing.
    private func refresh() {
        guard active else { return }
        var everything = false
        if needsDeviceRescan {
            needsDeviceRescan = false
            everything = rescanDevices()
        }
        var changed = Set<String>()
        if needsProcessRescan {
            needsProcessRescan = false
            changed.formUnion(rescanProcesses())
        }
        for object in dirtyProcesses {
            guard var process = processes[object], process.isFollowed else { continue }
            process.setRunningOutput(caIsProcessRunningOutput(object), now: scheduler.now)
            processes[object] = process
            changed.insert(process.key)
        }
        dirtyProcesses = []
        if checkWatchedDevices() { everything = true }
        if everything {
            // A device changed: whatever gave up may work now.
            for unit in units.values { unit.blocked = false }
            reconcileAll()
        } else {
            for key in changed { reconcileNow(key) }
        }
        settle()
    }

    /// Re-reads the device list and the default outputs. True when anything a tap's target
    /// depends on changed; our own aggregates coming and going doesn't count.
    @discardableResult
    private func rescanDevices() -> Bool {
        let before = targetState()
        guard let ids = caDeviceIDs() else { return false }
        var known: [AudioObjectID: Device] = [:]
        for id in ids {
            if let device = devices[id] ?? Self.readDevice(id) { known[id] = device }
        }
        devices = known
        deviceOrder = ids.filter { known[$0] != nil }
        defaultOutput = caDefaultOutputDevice()
        defaultSystemOutput = caDefaultSystemOutputDevice()
        // A device that left the list takes its watch with it.
        for (device, watch) in deviceWatches where known[device] == nil {
            watch.listeners.forEach { $0.cancel() }
            deviceWatches[device] = nil
        }
        return targetState() != before
    }

    /// Everything target resolution reads from the device side.
    private func targetState() -> [String] {
        let targets = deviceOrder.compactMap { id in devices[id].flatMap { $0.isTarget ? $0.uid : nil } }
        return targets + ["default:" + (uid(defaultOutput) ?? ""), "alerts:" + (uid(defaultSystemOutput) ?? "")]
    }

    private static func readDevice(_ id: AudioObjectID) -> Device? {
        guard let uid = caDeviceUID(id) else { return nil }
        // Our own tap aggregates come and go with every build: one read, then skipped.
        if caIsTinkerAggregate(uid: uid) {
            return Device(uid: uid, name: "", hasOutput: false, transport: .unknown)
        }
        let transport = caDeviceTransportType(id).map(SoundDevice.Transport.init(code:)) ?? .unknown
        return Device(uid: uid, name: caDeviceName(id) ?? uid, hasOutput: caHasOutputChannels(id), transport: transport)
    }

    private func uid(_ device: AudioObjectID?) -> String? {
        device.flatMap { devices[$0]?.uid }
    }

    private func deviceID(forUID uid: String) -> AudioObjectID? {
        deviceOrder.first { devices[$0]?.uid == uid }
    }

    /// Diff the process list: forget the processes that are gone, track the new ones. Returns
    /// the keys of the apps that gained or lost a process.
    private func rescanProcesses() -> Set<String> {
        var changed = Set<String>()
        // A failed read is not an empty list: dropping every tap over one bad read would unmute
        // every controlled app. The next notification reads again.
        guard let list = caProcessObjectList() else { return changed }
        let firstScan = !scannedOnce
        scannedOnce = true
        let (removed, added) = AudioActivityScan.diff(known: processes.keys, current: list)
        for object in removed {
            guard let process = processes.removeValue(forKey: object) else { continue }
            process.listeners.forEach { $0.cancel() }   // '!obj' from a gone process is expected
            dirtyProcesses.remove(object)
            if !process.isSelf {
                members[process.key]?.remove(object)
                if members[process.key]?.isEmpty == true { members[process.key] = nil }
                changed.insert(process.key)
            }
            if !processes.values.contains(where: { $0.pid == process.pid }) { identities.evict(pid: process.pid) }
        }
        var bundleByPID: [pid_t: String] = [:]
        for process in processes.values { if let id = process.caBundleID { bundleByPID[process.pid] = id } }
        var fresh: [(AudioObjectID, pid_t, String?)] = []
        for object in added {
            guard let pid = caReadPID(object), pid > 0 else { continue }
            let caBundleID = pid == ownPID ? nil : caProcessBundleID(object)
            if let caBundleID { bundleByPID[pid] = caBundleID }
            fresh.append((object, pid, caBundleID))
        }
        for (object, pid, caBundleID) in fresh {
            if pid == ownPID {
                let identity = AppIdentity(key: "", legacyKeys: [], ownerPID: pid, isSystemSounds: false,
                                           processName: "", name: nil)
                processes[object] = Process(object: object, pid: pid, caBundleID: nil, identity: identity, isSelf: true)
                continue
            }
            let identity = identities.identity(pid: pid, caBundleID: caBundleID) { bundleByPID[$0] }
            adoptLegacySettings(identity)
            processes[object] = Process(object: object, pid: pid, caBundleID: caBundleID, identity: identity,
                                        isSelf: false)
            members[identity.key, default: []].insert(object)
            // A new process of the app: whatever gave up may work now (the app restarted).
            units[identity.key]?.blocked = false
            syncFollow(object, justAppeared: !firstScan)
            changed.insert(identity.key)
        }
        return changed
    }

    /// Devices whose watch fired: rebuild the taps on any whose sample rate or layout moved,
    /// since a tap left on the old format delivers silence. (A dead device leaves the device
    /// list, and the reconcile moves its taps elsewhere.) True when any tap needs a rebuild.
    private func checkWatchedDevices() -> Bool {
        var rebuild = false
        for device in dirtyDevices {
            guard let watch = deviceWatches[device] else { continue }
            let rate = caDeviceNominalSampleRate(device)
            let layout = caStreamChannelCounts(device, scope: kAudioObjectPropertyScopeOutput)
            let alive = caDeviceIsAlive(device)
            guard !alive || rate != watch.sampleRate || layout != watch.outputLayout else { continue }
            if !alive { needsDeviceRescan = true }
            let uid = devices[device]?.uid
            for unit in units.values where unit.tap != nil && unit.tap?.outputUID == uid {
                unit.needsRebuild = true
                rebuild = true
            }
            // Re-armed with the new format once the rebuilt taps are in.
            watch.listeners.forEach { $0.cancel() }
            deviceWatches[device] = nil
        }
        dirtyDevices = []
        if needsDeviceRescan {
            needsDeviceRescan = false
            if rescanDevices() { rebuild = true }
        }
        return rebuild
    }

    // MARK: Reconciling

    /// Every app with a tap, every controlled app, and (while the mixer is open) every playing one.
    private func reconcileAll() {
        var keys = Set(units.keys)
        for key in members.keys where settings(key).needsTap { keys.insert(key) }
        for key in keys { reconcileNow(key) }
    }

    /// Reconcile `key` right here, unless one is already queued or running for it (which then
    /// covers this change too).
    private func reconcileNow(_ key: String) {
        guard let token = tokens.request(key), tokens.begin(token) else { return }
        reconcile(token)
    }

    /// Reconcile `key` on a later turn of the queue, folding every request until then into one:
    /// for intents, where a slider drag delivers dozens.
    private func requestReconcile(_ key: String) {
        guard let token = tokens.request(key) else { return }
        queue.async { [self] in run(token) }
    }

    private func run(_ token: BuildTokens<String>.Token) {
        guard active, tokens.begin(token) else { return }
        reconcile(token)
    }

    /// Every reconcile path ends here exactly once.
    private func finish(_ token: BuildTokens<String>.Token) {
        if let next = tokens.finish(token) {
            queue.async { [self] in run(next) }
        }
        settle()
    }

    /// After a batch of changes, once per queue turn however many there were: listen to the
    /// devices taps render to, keep the health check and the meters running while taps play,
    /// and publish.
    private func settle() {
        guard !settlePending else { return }
        settlePending = true
        queue.async { [self] in
            settlePending = false
            guard active else { return }
            syncDeviceWatches()
            scheduleHealthCheck()
            syncMetering()
            publishIfChanged()
            publishRoutes()
        }
    }

    /// The app's processes Core Audio lists, in object order.
    private func liveMembers(_ key: String) -> [AudioObjectID] {
        (members[key] ?? []).filter { processes[$0] != nil }.sorted()
    }

    private func isPlaying(_ key: String) -> Bool {
        (members[key] ?? []).contains { processes[$0]?.runningOutput == true }
    }

    /// Make `key`'s tap match what it should be: none, or one on the right device, covering every
    /// process of the app, with the current gains, its IO running exactly while the app plays.
    /// Every path ends in `finish(token)`, at once or when a swap completes.
    private func reconcile(_ token: BuildTokens<String>.Token) {
        let key = token.key
        let objects = liveMembers(key)
        guard !objects.isEmpty else { return release(key, playing: false, playsTo: nil, token) }   // the app quit
        let settings = settings(key)
        let playing = isPlaying(key)
        let (target, playsTo) = resolveTarget(key, settings, playing: playing)
        guard AudioTapPolicy.needsTap(settings, target: target, playsTo: playsTo), let target else {
            return release(key, playing: playing, playsTo: playsTo, token)
        }
        let unit = units[key] ?? TapUnit(key: key, now: scheduler.now)
        if units[key] == nil {
            units[key] = unit
            // A new tap for an app the engine only now controls: follow its processes.
            for object in objects { syncFollow(object) }
        }
        unit.retry?.cancel()
        unit.retry = nil
        let wasReleasing = unit.releaseAt != nil
        unit.releaseWork?.cancel()
        unit.releaseWork = nil
        unit.releaseAt = nil
        let routeChanged = unit.route != settings.outputDeviceUID
        unit.route = settings.outputDeviceUID
        if unit.blocked {
            // Given up building until something changes; a tap that still works (a route change
            // that kept failing leaves the old one) keeps following the app.
            if let tap = unit.tap, tap.setProcesses(objects) {
                applyGainAndMute(tap, settings)
                syncIO(unit, playing: playing)
            }
            return finish(token)
        }

        if captureAccess() == .denied {
            // A tap would mute the app and hand us nothing but silence.
            unit.phase = .permissionDenied
            retire(unit)
            return finish(token)
        }

        if let tap = unit.tap, tap.outputUID == target, !unit.needsRebuild {
            // Same device: follow the app's processes in place (a helper came or went).
            if tap.setProcesses(objects) {
                applyGainAndMute(tap, settings)
                if routeChanged || wasReleasing { tap.state.deviceGain = deviceGain(route: unit.route, target: target) }
                if !playing && tap.muteMode == .whileReading { makePersistent(unit, objects, settings) }
                syncIO(unit, playing: playing)
                unit.phase = .live
                return finish(token)
            }
            unit.needsRebuild = true
        }
        build(unit, objects, target, settings, playing: playing, token)
    }

    /// Build a tap for `unit` on `target`. An idle app gets its persistent tap at once (nothing
    /// is playing, so nothing needs handing over). A playing app's first tap starts its IO right
    /// away; a replacement comes up silent beside the old tap and takes over once it runs.
    ///
    /// An idle app's tap sits on the device it is predicted to play to (`resolveTarget`). If it
    /// starts on another, the old tap's IO is never started: the app stays muted, and silent,
    /// until the replacement's first cycle (an aggregate build plus the 12-28 ms IO start), rather
    /// than playing its first moment on speakers it didn't pick.
    private func build(_ unit: TapUnit, _ objects: [AudioObjectID], _ target: String, _ settings: AppAudioSettings,
                       playing: Bool, _ token: BuildTokens<String>.Token) {
        let gain = deviceGain(route: unit.route, target: target)
        guard playing else {
            let fresh = ProcessTap(processObjects: objects, outputUID: target, muteMode: .always, initialGain: 0)
            prepare(fresh, settings, deviceGain: gain)
            guard reportingBuild(fresh, for: unit) else { return failed(unit, token) }
            // The new tap mutes the app before the old one lets go of it.
            unit.pending?.destroy()
            unit.pending = nil
            unit.tap?.destroy()
            installed(unit, fresh)
            return finish(token)
        }

        let old = unit.tap
        let oldAudible = old?.isRunning == true
        let fresh: ProcessTap
        if old != nil {
            // Build before teardown: the replacement comes up silent while the old tap keeps the
            // app muted (and audible through it, if its IO runs; it also keeps a Bluetooth link
            // streaming, so the target can't vanish because we let go of it). The old tap mutes
            // the app throughout, so the new one can be persistent from the start.
            fresh = ProcessTap(processObjects: objects, outputUID: target, muteMode: .always, initialGain: 0)
            fresh.state.fader = oldAudible ? 0 : 1
        } else {
            // Taking control of a playing app. `.whileReading`: the app is muted only once our IO
            // reads, so there's no gap; it becomes persistent when the app next goes quiet. An app
            // that has been playing was just heard at its own level, so the first buffer fades
            // from there; one that has only now started begins at the target, so a muted app's
            // first sound stays muted.
            let startedNow = objects.compactMap { processes[$0]?.outputSince }.max()
                .map { scheduler.now - $0 < Self.freshOutputWindow } ?? true
            let level = settings.muted ? 0 : settings.volume * gain
            fresh = ProcessTap(processObjects: objects, outputUID: target, muteMode: .whileReading,
                               initialGain: startedNow ? level : 1)
        }
        prepare(fresh, settings, deviceGain: gain)
        // A failed build leaves the old tap where it was; the retry comes 250 ms later.
        guard reportingBuild(fresh, for: unit), reportingStartIO(fresh, for: unit) else {
            fresh.destroy()
            return failed(unit, token)
        }
        guard old != nil else {
            installed(unit, fresh)
            unit.health.ioStarted(now: scheduler.now)
            return finish(token)
        }
        unit.pending = fresh
        unit.phase = .switching
        let handover = oldAudible ? handoverDelay(toUID: target) : 0
        whenCycles(of: fresh, passed: 0, deadline: scheduler.now + Self.firstCycleTimeout) { [weak self] ran in
            guard let self else { return }
            guard self.isSwapCurrent(unit, fresh, token) else { return fresh.destroy() }
            guard ran else {
                // Never ran: drop it, keep the old tap, try again shortly.
                unit.pending = nil
                unit.lastStatus = nil   // no call failed: it just never ran
                fresh.destroy()
                return self.failed(unit, token)
            }
            _ = self.scheduler.schedule(after: handover) { [weak self] in
                guard let self else { return }
                guard self.isSwapCurrent(unit, fresh, token) else { return fresh.destroy() }
                self.swap(unit, to: fresh, token)
            }
        }
    }

    private func prepare(_ tap: ProcessTap, _ settings: AppAudioSettings, deviceGain: Float) {
        applyGainAndMute(tap, settings)
        tap.state.deviceGain = deviceGain
        tap.state.meterEnabled.store(followingAll, ordering: .relaxed)
        tap.state.setStereoPair(deviceID(forUID: tap.outputUID).flatMap(caDevicePreferredStereoPair))
    }

    /// `fresh` is now the unit's tap.
    private func installed(_ unit: TapUnit, _ fresh: ProcessTap) {
        unit.tap = fresh
        unit.pending = nil
        unit.phase = .live
        unit.failure = nil
        unit.lastStatus = nil
        unit.needsRebuild = false
        unit.failures = 0
        unit.health.tapBuilt(now: scheduler.now)
    }

    /// The new tap runs: hand over in one step. Both faders move at once, so the old tap ramps
    /// down and the new one up across one buffer each; the old one is destroyed once it has
    /// rendered its ramp.
    private func swap(_ unit: TapUnit, to fresh: ProcessTap, _ token: BuildTokens<String>.Token) {
        let settings = settings(unit.key)
        unit.route = settings.outputDeviceUID
        applyGainAndMute(fresh, settings)
        fresh.state.deviceGain = deviceGain(route: unit.route, target: fresh.outputUID)
        fresh.state.fader = 1
        if let old = unit.tap { fadeOutAndDestroy(old) }
        installed(unit, fresh)
        unit.health.ioStarted(now: scheduler.now)
        finish(token)
    }

    /// A `.whileReading` tap on an app that went quiet: replace it with a persistent one now,
    /// while no audio is in flight, so the app's next sound starts muted. If the build fails the
    /// old tap stays (its IO stops, so the app isn't muted between sounds, as before persistent
    /// taps); the next quiet spell tries again.
    private func makePersistent(_ unit: TapUnit, _ objects: [AudioObjectID], _ settings: AppAudioSettings) {
        guard let old = unit.tap else { return }
        let fresh = ProcessTap(processObjects: objects, outputUID: old.outputUID, muteMode: .always, initialGain: 0)
        prepare(fresh, settings, deviceGain: old.state.deviceGain)
        guard reportingBuild(fresh, for: unit) else { return }
        old.destroy()
        installed(unit, fresh)
    }

    /// `tap.build()`, telling the mixer how it went (`onTapStart`) and keeping a failing call's
    /// OSStatus for `unit`'s failure reason.
    private func reportingBuild(_ tap: ProcessTap, for unit: TapUnit) -> Bool {
        let built = tap.build()
        record(tap.startReport, succeeded: built, in: unit)
        return built
    }

    /// `tap.startIO()`, reported as `reportingBuild` does.
    private func reportingStartIO(_ tap: ProcessTap, for unit: TapUnit) -> Bool {
        let started = tap.startIO()
        record(tap.startReport, succeeded: started, in: unit)
        return started
    }

    private func record(_ report: TapStartReport?, succeeded: Bool, in unit: TapUnit) {
        if let report { hooks.tapStart(report) }
        if !succeeded { unit.lastStatus = report?.status }
    }

    /// Run the tap's IO exactly while some process of the app plays.
    private func syncIO(_ unit: TapUnit, playing: Bool) {
        guard let tap = unit.tap, unit.pending == nil else { return }
        if playing && !tap.isRunning {
            // A persistent tap kept the app silent until now: fade in from there, so joining a
            // sound ~30 ms in can't click. A bridging tap whose app was audible fades from 1.
            tap.state.resetRamp(from: tap.muteMode == .always ? 0 : 1)
            guard reportingStartIO(tap, for: unit) else {
                if unit.blocked {
                    // Nothing will replace it: let the app play untouched rather than muted.
                    unit.phase = .failed
                    unit.failure = .setup(status: unit.lastStatus)
                    retire(unit)
                    return
                }
                unit.needsRebuild = true
                requestReconcile(unit.key)
                return
            }
            unit.health.ioStarted(now: scheduler.now)
        } else if !playing && tap.isRunning {
            tap.stopIO()
            unit.health.ioStopped()
            unit.peak = 0
        }
    }

    /// A swap still belongs to the engine's current state: not stopped, not superseded by a
    /// coreaudiod restart, and the unit still waiting on this very tap.
    private func isSwapCurrent(_ unit: TapUnit, _ fresh: ProcessTap, _ token: BuildTokens<String>.Token) -> Bool {
        active && tokens.isCurrent(token) && units[unit.key] === unit && unit.pending === fresh
    }

    /// How long to keep the old tap after the new one's first cycle. The new tap's first samples
    /// reach the ear only after the device's output latency, which for Bluetooth is long enough
    /// to hear as a gap; wired and built-in devices hand over at once.
    private func handoverDelay(toUID uid: String) -> TimeInterval {
        guard let device = deviceID(forUID: uid), let transport = caDeviceTransportType(device),
              transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
        else { return 0 }
        return min(0.5, caDeviceOutputLatency(device))
    }

    /// Calls `done(true)` once `tap` has run more than `mark` IO cycles, or `done(false)` at the
    /// deadline. Polls every 5 ms: only while a swap or a fade-out is in flight.
    private func whenCycles(of tap: ProcessTap, passed mark: UInt64, deadline: TimeInterval,
                            _ done: @escaping (Bool) -> Void) {
        if tap.state.callCount.load(ordering: .relaxed) > mark { return done(true) }
        if !active || scheduler.now >= deadline { return done(false) }
        _ = scheduler.schedule(after: 0.005) { [weak self] in
            self?.whenCycles(of: tap, passed: mark, deadline: deadline, done)
        }
    }

    /// Fade an old tap to silence over its next buffer, then destroy it (at most 250 ms later).
    private func fadeOutAndDestroy(_ tap: ProcessTap) {
        guard tap.isRunning else { return tap.destroy() }
        tap.state.fader = 0
        let id = ObjectIdentifier(tap)
        retiring[id] = tap
        // Two more cycles: the one that ramps to zero, and one fully silent after it.
        let mark = tap.state.callCount.load(ordering: .relaxed) + 1
        whenCycles(of: tap, passed: mark, deadline: scheduler.now + 0.25) { [weak self] _ in
            guard let self, self.retiring.removeValue(forKey: id) != nil else { return }
            tap.destroy()
        }
    }

    /// The app no longer needs a tap. One whose app left control while still playing, on the
    /// device it plays to anyway, keeps its tap briefly at the app's own level (a drag across
    /// 100% shouldn't rebuild per crossing); otherwise the tap goes now, and the app's own output
    /// takes over (a route removed moves the audio back at once).
    private func release(_ key: String, playing: Bool, playsTo: String?, _ token: BuildTokens<String>.Token) {
        guard let unit = units[key] else { return finish(token) }
        if playing, let tap = unit.tap, tap.isRunning, unit.pending == nil,
           unit.releaseAt != nil || tap.outputUID == playsTo {
            let now = scheduler.now
            if unit.releaseAt == nil {
                unit.releaseAt = now + Self.releaseDelay
                tap.state.gain = 1
                tap.state.muted = false
                tap.state.deviceGain = 1
                unit.releaseWork = scheduler.schedule(after: Self.releaseDelay) { [weak self] in
                    self?.requestReconcile(key)
                }
                return finish(token)
            }
            if let due = unit.releaseAt, now < due - 0.01 { return finish(token) }
        }
        units[key] = nil
        retire(unit)
        for object in members[key] ?? [] { syncFollow(object) }
        finish(token)
    }

    /// A build failed: retry shortly, a few times, then give up until something changes (the
    /// app's settings, its devices, the app restarting). A tap that still works keeps playing
    /// meanwhile; one known to be broken is dropped when the retries run out, so the app plays
    /// untouched rather than stuck silent.
    private func failed(_ unit: TapUnit, _ token: BuildTokens<String>.Token) {
        unit.failures += 1
        if unit.failures <= Self.retryDelays.count {
            unit.phase = .retrying
            let key = unit.key
            unit.retry = scheduler.schedule(after: Self.retryDelays[unit.failures - 1]) { [weak self] in
                self?.requestReconcile(key)
            }
        } else {
            unit.phase = .failed
            unit.failure = .setup(status: unit.lastStatus)
            unit.blocked = true
            if unit.needsRebuild, let broken = unit.tap {
                unit.tap = nil
                broken.destroy()
            }
            // A kept tap whose IO isn't running while the app plays renders nothing and only
            // keeps the app muted: the build that kept failing was a move (a new default output,
            // a route) begun while the app was idle, and the app started playing during the
            // retries, which all went through the playing path and never start the old tap's IO.
            // Nothing would reconcile again while the app kept playing, so it stayed silent under
            // a row saying "Playing untouched". Drop it: the app plays on its own, as the row says,
            // until a device, setting or process change clears `blocked` and tries again.
            if let kept = unit.tap, !kept.isRunning, unit.pending == nil, isPlaying(unit.key) {
                unit.tap = nil
                kept.destroy()
            }
        }
        finish(token)
    }

    /// Where the app's audio should go, and where its own output goes:
    /// - target: its saved route if a listener says that device exists; otherwise the device the
    ///   app itself plays to (an unrouted app follows the output it chose, or the default it
    ///   follows); otherwise the default output.
    /// - the app's own device: while it plays, what Core Audio says its processes play to. While
    ///   it is idle, where it will play: the default output (the alert device for system sounds),
    ///   unless it last played to a device of its own choosing (Zoom on the AirPods while the
    ///   default is the speakers), which it will likely pick again.
    /// Read fresh on every reconcile, and reconciles run when the app's devices or the defaults
    /// change.
    private func resolveTarget(_ key: String, _ settings: AppAudioSettings,
                               playing: Bool) -> (target: String?, playsTo: String?) {
        let available = Set(deviceOrder.compactMap { id in devices[id].flatMap { $0.isTarget ? $0.uid : nil } })
        let objects = liveMembers(key)
        let systemSounds = objects.contains { processes[$0]?.identity.isSystemSounds == true }
        let ownDefault = systemSounds ? (uid(defaultSystemOutput) ?? uid(defaultOutput)) : uid(defaultOutput)
        var appDevices: [String] = []
        if playing {
            for object in objects where processes[object]?.runningOutput == true {
                for device in caProcessOutputDevices(object) {
                    guard let uid = devices[device]?.uid, available.contains(uid), !appDevices.contains(uid) else { continue }
                    appDevices.append(uid)
                }
            }
        }
        if let first = appDevices.first {
            playedTo[key] = (first, ownDefault)
        } else if let seen = playedTo[key], seen.uid != seen.defaultUID, available.contains(seen.uid) {
            appDevices = [seen.uid]
        } else if let ownDefault {
            appDevices = [ownDefault]
        }
        let target = AudioTargetResolver.target(requested: settings.outputDeviceUID, appDevices: appDevices,
                                                defaultUID: ownDefault, available: available)
        return (target?.uid, appDevices.first)
    }

    private func applyGainAndMute(_ tap: ProcessTap, _ settings: AppAudioSettings) {
        tap.state.gain = settings.clampedVolume
        tap.state.muted = settings.muted
    }

    /// Only a routed app rendering to its route carries a device gain: the default device never
    /// gets a slider (Spec 9 §3), and a gain that followed the audio to a fallback would
    /// attenuate it with no row left in the mixer to undo it. `deviceGainFor` is a burst of HAL
    /// reads, so this runs on a build, a route change or a device-gain intent, not per slider event.
    private func deviceGain(route: String?, target: String) -> Float {
        (route != nil && route == target) ? hooks.deviceGain(target) : 1
    }

    /// The capture permission, re-read at most every few seconds (it's an XPC round trip).
    private func captureAccess() -> AudioCaptureAccess {
        let now = scheduler.now
        if let access, now - accessReadAt < Self.accessTTL { return access }
        let read = hooks.captureAccess()
        access = read
        accessReadAt = now
        return read
    }

    /// Drop a unit's taps now: stop their IO (a `.whileReading` app's own output comes straight
    /// back) and destroy them on the teardown pool.
    private func retire(_ unit: TapUnit) {
        unit.retry?.cancel()
        unit.retry = nil
        unit.releaseWork?.cancel()
        unit.releaseWork = nil
        unit.pending?.destroy()
        unit.pending = nil
        unit.tap?.destroy()
        unit.tap = nil
        unit.peak = 0
    }

    // MARK: Health

    /// While any tap's IO runs, look at each every 2 s (`TapHealth`): a stalled IOProc, or a tap
    /// that delivers nothing but digital zeros while its app plays, is rebuilt
    /// (build-before-teardown) with backoff. Given up on a stall, the tap is dropped so the app
    /// plays untouched rather than stuck silent. No IO running, no timer.
    private func scheduleHealthCheck() {
        guard healthWork == nil, units.values.contains(where: { $0.tap?.isRunning == true }) else { return }
        healthWork = scheduler.schedule(after: Self.healthInterval) { [weak self] in
            guard let self else { return }
            self.healthWork = nil
            self.checkHealth()
        }
    }

    private func checkHealth() {
        guard active else { return }
        let now = scheduler.now
        for unit in units.values {
            // A swap or a release in flight owns the tap for now.
            guard let tap = unit.tap, tap.isRunning, unit.pending == nil, unit.releaseAt == nil,
                  !unit.needsRebuild else { continue }
            let settings = settings(unit.key)
            let host = tap.state.lastSignalHostTime.load(ordering: .relaxed)
            let lastSignal = host == 0 ? nil : TimeInterval(AudioConvertHostTimeToNanos(host)) / 1_000_000_000
            let verdict = unit.health.check(now: now, cycles: tap.state.callCount.load(ordering: .relaxed),
                                            lastSignal: lastSignal,
                                            expectsAudio: !settings.muted && settings.volume > 0)
            switch verdict {
            case .ok:
                break
            case .rebuild(let problem):
                audioLog.notice("rebuilding the tap for \(unit.key, privacy: .public) (\(String(describing: problem), privacy: .public))")
                unit.needsRebuild = true
                requestReconcile(unit.key)
            case .giveUp(.stalled):
                // The app plays untouched rather than muted by a tap that can't run.
                audioLog.error("giving up on the tap for \(unit.key, privacy: .public): its IO keeps stalling")
                unit.phase = .failed
                unit.failure = .stalled
                unit.blocked = true
                unit.tap = nil
                tap.destroy()
            case .giveUp(let problem):
                audioLog.notice("the tap for \(unit.key, privacy: .public) stays but is no longer rebuilt (\(String(describing: problem), privacy: .public))")
            }
        }
        scheduleHealthCheck()
        settle()
    }

    // MARK: Metering

    /// While the mixer is open, taps keep their peak level, read here about 15 times a second
    /// while any controlled app plays. Closed, no tap meters and no timer runs.
    private func syncMetering() {
        for unit in units.values {
            unit.tap?.state.meterEnabled.store(followingAll, ordering: .relaxed)
            unit.pending?.state.meterEnabled.store(followingAll, ordering: .relaxed)
            if !followingAll || unit.tap?.isRunning != true { unit.peak = 0 }
        }
        let wanted = followingAll && units.values.contains { $0.tap?.isRunning == true }
        if !wanted {
            meterWork?.cancel()
            meterWork = nil
        } else if meterWork == nil {
            meterWork = scheduler.schedule(after: Self.meterInterval) { [weak self] in
                guard let self else { return }
                self.meterWork = nil
                self.readMeters()
            }
        }
    }

    private func readMeters() {
        guard active else { return }
        for unit in units.values {
            guard let tap = unit.tap, tap.isRunning else { unit.peak = 0; continue }
            // Three decimals is finer than any meter draws, and spares identical publishes.
            unit.peak = (min(tap.state.takePeak(), 1) * 1000).rounded() / 1000
        }
        syncMetering()
        publishIfChanged()
    }

    // MARK: Teardown

    private func teardownAll() {
        coalescer.cancel()
        healthWork?.cancel()
        healthWork = nil
        meterWork?.cancel()
        meterWork = nil
        mixerDemand.set("mixer", false)
        mixerDemand.skipGrace()
        followingAll = false
        for unit in units.values { retire(unit) }
        units = [:]
        for tap in retiring.values { tap.destroy() }
        retiring = [:]
        tokens.reset()
        systemListeners.forEach { $0.cancel() }
        systemListeners = []
        for process in processes.values { process.listeners.forEach { $0.cancel() } }
        processes = [:]
        members = [:]
        for watch in deviceWatches.values { watch.listeners.forEach { $0.cancel() } }
        deviceWatches = [:]
        devices = [:]
        deviceOrder = []
        defaultOutput = nil
        defaultSystemOutput = nil
        needsProcessRescan = false
        needsDeviceRescan = false
        dirtyProcesses = []
        dirtyDevices = []
        settingsCache = [:]
        playedTo = [:]
        scannedOnce = false
        access = nil
        identities.removeAll()
        lastPublished = nil
        RoutedOutputBoard.shared.publish([])
    }

    // MARK: Publishing

    /// Tells the speaker guard (Sound Devices, through `RoutedOutputBoard`) which devices apps are
    /// routed to and whether each is being served: control-path only, one small array per batch of
    /// changes, nothing in the render path. The guard has to know a route *before* its device
    /// leaves, because it acts on the device-list change at once while this engine is still
    /// coalescing that same change (200 ms) before it rebuilds the app's tap.
    ///
    /// Served: the app's tap renders to the route, or, with no tap needed (the route is the
    /// default output, which the app plays to natively), where the app plays is the route. A route
    /// whose device is away resolves to a fallback, so it is not served.
    private func publishRoutes() {
        var routes: [UnplugGuard.RoutedOutput] = []
        for key in members.keys {
            let settings = settings(key)
            guard let route = settings.outputDeviceUID, !settings.bypassed else { continue }
            let serving: Bool
            if let tap = units[key]?.tap {
                serving = tap.outputUID == route
            } else {
                let (target, playsTo) = resolveTarget(key, settings, playing: isPlaying(key))
                serving = target == route && playsTo == route
            }
            routes.append(UnplugGuard.RoutedOutput(appKey: key, deviceUID: route, serving: serving))
        }
        RoutedOutputBoard.shared.publish(routes)
    }

    private func publishIfChanged() {
        guard active else { return }
        var keys = Set(units.keys)
        if followingAll {
            // Every app playing, and every running app the user controls: a route to the device it
            // plays to anyway, or to one that is away, has no tap but belongs in the mixer.
            for process in processes.values where !process.isSelf && !keys.contains(process.key)
                && (process.runningOutput || settings(process.key).needsTap) {
                keys.insert(process.key)
            }
        }
        var groups: [AudioAppGroup] = []
        for key in keys {
            let procs = liveMembers(key).compactMap { processes[$0] }
            guard let first = procs.min(by: { $0.pid < $1.pid }) else { continue }
            let unit = units[key]
            let tap = unit.map {
                AudioTapStatus(phase: $0.phase, requestedOutputUID: $0.route, outputUID: $0.tap?.outputUID,
                               isRunning: $0.tap?.isRunning ?? false, failure: $0.failure)
            }
            groups.append(AudioAppGroup(key: key, name: identities.name(pid: first.pid, caBundleID: first.caBundleID),
                                        ownerPID: procs.map(\.identity.ownerPID).min() ?? first.pid,
                                        pids: Array(Set(procs.map(\.pid))).sorted(),
                                        isPlaying: procs.contains(where: \.runningOutput),
                                        tap: tap, peak: unit?.peak ?? 0))
        }
        groups.sort {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.key < $1.key : order == .orderedAscending
        }
        let outputs = deviceOrder.compactMap { id -> AudioOutputDevice? in
            guard let device = devices[id], device.isTarget else { return nil }
            return AudioOutputDevice(uid: device.uid, name: device.name, transport: device.transport)
        }
        let snapshot = AudioEngineSnapshot(groups: groups, isComplete: followingAll, outputDevices: outputs,
                                           defaultOutputUID: uid(defaultOutput),
                                           defaultSystemOutputUID: uid(defaultSystemOutput))
        guard snapshot != lastPublished else { return }
        lastPublished = snapshot
        publish(snapshot, session)
    }
}
