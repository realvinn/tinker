import CoreAudio
import Foundation
import TinkerCore

/// "Is any process other than Tinker producing output audio?" (`AudioActivity`, TinkerCore),
/// pushed from Core Audio listeners instead of polled. It watches the process-object list and each
/// process's run state, coalesces bursts (200 ms), and publishes only when the set of players
/// changes.
///
/// It works only while someone observes: the first observer starts the listeners, and 2 s after
/// the last one leaves they are all removed (the grace spans a Touch Bar reload, which drops and
/// re-takes every widget's observation in one run-loop turn). With no observers it holds no
/// listeners and does nothing.
///
/// Threading: the API is main-actor only, and handlers run on main. Every Core Audio call (reads,
/// listener registration, the coalescer) happens on a private utility queue. Results reach main
/// tagged with a watch-session number, so a reading from before a stop never lands after it.
///
/// E2 (macOS 27.0) shapes the design. The HAL never posts IsRunningOutput itself. It posts
/// `kAudioProcessPropertyIsRunning` when the process's overall run state flips, and
/// `kAudioProcessPropertyDevices` when an IO starts or stops beside another, within about 1 ms.
/// A mic-using process starting output posts only the second. So each process gets both listeners
/// (see `HALListener.processIsRunning`), and IsRunningOutput is read *after* registering, so an
/// edge between the read and the registration can't be lost. Processes that exit drop out through
/// the process-list listener.
@MainActor
final class AudioActivityMonitor {
    static let shared = AudioActivityMonitor()

    /// The latest reading. `.silent` until the first reading after someone starts observing, and
    /// again after the watch stops.
    private(set) var activity: AudioActivity = .silent
    /// A reading has arrived for the current watch. Until then `activity` means "unknown".
    private(set) var hasReading = false
    /// Listeners are installed: from the first observer until 2 s after the last one leaves.
    var isWatching: Bool { demand.isRunning }

    private var observers: [UInt64: @MainActor (AudioActivity) -> Void] = [:]
    private var nextObserverID: UInt64 = 0
    private var session: UInt64 = 0
    private let demand = DemandSet<String>(stopGrace: 2, scheduler: QueueScheduler(queue: .main))
    private lazy var scanner = AudioActivityScanner { [weak self] players, session in
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self?.receive(players, session: session) }
        }
    }

    private init() {
        demand.onStart = { [weak self] in MainActor.assumeIsolated { self?.startWatching() } }
        demand.onStop = { [weak self] in MainActor.assumeIsolated { self?.stopWatching() } }
    }

    /// Calls `handler` with the current reading now if there is one, otherwise with the first
    /// reading as soon as it lands (milliseconds after the first observer), then on every change.
    func observe(_ handler: @escaping @MainActor (AudioActivity) -> Void) -> CancelHandle {
        add(handler)
    }

    /// Like `observe(_:)`, for one derived value, called only when it changes:
    /// `observe(\.isOtherAudioPlaying) { playing in … }`.
    func observe<Value: Equatable>(_ keyPath: KeyPath<AudioActivity, Value>,
                                   _ handler: @escaping @MainActor (Value) -> Void) -> CancelHandle {
        var last: Value?
        return add { activity in
            let value = activity[keyPath: keyPath]
            guard value != last else { return }
            last = value
            handler(value)
        }
    }

    private func add(_ handler: @escaping @MainActor (AudioActivity) -> Void) -> CancelHandle {
        nextObserverID += 1
        let id = nextObserverID
        observers[id] = handler
        let token = demand.acquire("observer")      // may start the watch: then no reading yet
        if hasReading { handler(activity) }
        return CancelHandle { [weak self] in
            Self.onMain {
                self?.observers[id] = nil
                token.release()
            }
        }
    }

    private func startWatching() {
        session += 1
        hasReading = false
        activity = .silent
        scanner.start(session: session)
    }

    private func stopWatching() {
        session += 1
        hasReading = false
        activity = .silent
        scanner.stop()
    }

    private func receive(_ players: [AudioPlayer], session: UInt64) {
        guard session == self.session, demand.isRunning else { return }
        let next = AudioActivity(players: players)
        let first = !hasReading
        hasReading = true
        guard first || next != activity else { return }
        activity = next
        // By ID, so an observer cancelled by an earlier handler isn't called.
        for id in Array(observers.keys) { observers[id]?(next) }
    }

    private nonisolated static func onMain(_ body: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(body)
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated(body) }
        }
    }
}

/// The Core Audio side of `AudioActivityMonitor`. Everything here runs on `queue`: `start` and
/// `stop` hop onto it, and every listener delivers onto it.
private final class AudioActivityScanner: @unchecked Sendable {
    private struct Tracked {
        var process: AudioActivityScan.Process
        /// Empty for Tinker itself: tracked only so re-scans don't re-read it.
        var listeners: [HALListener]
    }

    private let queue = DispatchQueue(label: "dev.tinker.app.audio-activity", qos: .utility)
    private let publish: (_ players: [AudioPlayer], _ session: UInt64) -> Void
    private let ownPID = getpid()

    private var active = false
    private var session: UInt64 = 0
    private var systemListeners: [HALListener] = []
    private var processes: [AudioObjectID: Tracked] = [:]
    private var dirty: Set<AudioObjectID> = []
    private var needsRescan = false
    private var lastPublished: [AudioPlayer]?
    private lazy var coalescer = Coalescer(scheduler: QueueScheduler(queue: queue)) { [unowned self] in
        self.refresh()
    }

    init(publish: @escaping (_ players: [AudioPlayer], _ session: UInt64) -> Void) {
        self.publish = publish
    }

    func start(session: UInt64) {
        queue.async { [self] in begin(session: session) }
    }

    func stop() {
        queue.async { [self] in teardown() }
    }

    // MARK: - On `queue`

    /// From a clean slate: listen to the process list, then read it at once (no coalescing delay).
    private func begin(session: UInt64) {
        teardown()
        active = true
        self.session = session
        installSystemListeners()
        needsRescan = true
        coalescer.fireNow()
    }

    private func teardown() {
        active = false
        coalescer.cancel()
        for listener in systemListeners { listener.cancel() }
        systemListeners = []
        for tracked in processes.values { for listener in tracked.listeners { listener.cancel() } }
        processes = [:]
        dirty = []
        needsRescan = false
        lastPublished = nil
    }

    private func installSystemListeners() {
        if let list = try? HALListener.processObjectList(queue: queue, handler: { [weak self] _ in
            guard let self, self.active else { return }
            self.needsRescan = true
            self.coalescer.trigger()
        }) { systemListeners.append(list) }
        if let restart = try? HALListener.serviceRestarted(queue: queue, handler: { [weak self] _ in
            self?.serviceRestarted()
        }) { systemListeners.append(restart) }
    }

    /// coreaudiod restarted: every process object ID is stale. Start over from a fresh list.
    private func serviceRestarted() {
        guard active else { return }
        begin(session: session)
    }

    private func refresh() {
        guard active else { return }
        if needsRescan {
            needsRescan = false
            rescan()
        }
        for object in dirty {
            processes[object]?.process.runningOutput = Self.isRunningOutput(object)
        }
        dirty = []

        let players = AudioActivityScan.players(processes.mapValues(\.process), excluding: ownPID)
        guard players != lastPublished else { return }
        lastPublished = players
        publish(players, session)
    }

    /// Diff the process list: drop the listeners of processes that are gone, and start tracking
    /// the new ones.
    private func rescan() {
        guard let list = HAL.readArray(AudioObjectID.self, HAL.systemObject,
                                       HAL.address(kAudioHardwarePropertyProcessObjectList)) else { return }
        let (removed, added) = AudioActivityScan.diff(known: processes.keys, current: list)
        for object in removed {
            // '!obj' on removal is expected here: the process is gone.
            processes.removeValue(forKey: object)?.listeners.forEach { $0.cancel() }
            dirty.remove(object)
        }
        for object in added { track(object) }
    }

    private func track(_ object: AudioObjectID) {
        guard let pid = HAL.read(pid_t.self, object, HAL.address(kAudioProcessPropertyPID)) else { return }
        guard pid != ownPID else {
            processes[object] = Tracked(process: .init(pid: pid, bundleID: nil, runningOutput: false),
                                        listeners: [])
            return
        }
        let changed: HALListener.Handler = { [weak self] _ in
            guard let self, self.active else { return }
            self.dirty.insert(object)
            self.coalescer.trigger()
        }
        // IsRunning and Devices(output) together see every output edge; neither does alone (E2).
        // If even IsRunning can't register, the process is gone.
        guard let running = try? HALListener.processIsRunning(object, queue: queue, handler: changed) else { return }
        var listeners = [running]
        if let devices = try? HALListener.processDevices(object, scope: kAudioObjectPropertyScopeOutput,
                                                         queue: queue, handler: changed) {
            listeners.append(devices)
        }
        let bundleID = HAL.readString(object, HAL.address(kAudioProcessPropertyBundleID))
        let process = AudioActivityScan.Process(pid: pid, bundleID: bundleID?.isEmpty == false ? bundleID : nil,
                                                runningOutput: Self.isRunningOutput(object))
        processes[object] = Tracked(process: process, listeners: listeners)
    }

    private static func isRunningOutput(_ object: AudioObjectID) -> Bool {
        (HAL.read(UInt32.self, object, HAL.address(kAudioProcessPropertyIsRunningOutput)) ?? 0) != 0
    }
}
