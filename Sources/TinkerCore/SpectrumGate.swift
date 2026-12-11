import Foundation

/// The decisions behind the Touch Bar visualizer's live capture (TinkerApp's `SpectrumService`),
/// apart from Core Audio so they can be tested on a fake clock: when the capture IO runs, what
/// becomes of the tap chain when it stops, and what the visualizers are told. The service turns
/// each `Command` into Core Audio calls and feeds the inputs back in.
///
/// The IO runs while all of these hold:
/// - a visualizer is on screen (`acquireViewer()`). The demand outlives the last viewer by
///   `viewerGrace`, which spans a bar reload: every subscription drops and returns in one turn;
/// - the Touch Bar can be seen and the Mac isn't saving power (`setPresence(_:)`);
/// - a process other than Tinker is playing (`setActivity(_:)`);
/// - capture is available: the permission check passed, and no failure is waiting out its retry;
/// - the capture isn't latched silent.
///
/// Losing the bar, the viewers or the power budget stops the IO at once. The last other player
/// stopping stops it after `silenceTimeout`, so its tail still shows.
///
/// **Silence.** `silenceTimeout` without a loud frame latches the capture silent and stops the IO,
/// keeping the chain (no rebuild per listen). Listens (`listenWindow` of IO) follow at
/// `firstListen`, then double up to `maxListen`, for apps that resume on a stream they kept open.
/// Sound resets the backoff. The latch ends early when the set of players changes, on a playback
/// hint (`noteLikelyPlayback()`), or with a listen as soon as the bar is back.
///
/// **Dead chains.** A chain that delivers no audio at all for a whole window is dead, not quiet
/// (after a wake, say). It is rebuilt at once; a second dead chain in a row is discarded and the
/// capture latches, so the next listen builds a fresh one.
///
/// **Failures.** When the chain can't be built or started (`captureFailed()`), capture is
/// unavailable until a retry, which comes by itself: `firstRetry` after the first failure and
/// `retryDelay` after later ones in a row. Delivered audio resets the count.
///
/// Without the permission nothing can run until a relaunch, so nothing is watched either.
///
/// Confined to the scheduler's context (main in the app). Commands run synchronously through
/// `perform` once the gate's state is settled, so a handler may call back in (the presence
/// observation delivers its first value from inside `.watch(true)`).
public final class SpectrumGate {
    public enum Command: Equatable {
        /// Start (true) or stop (false) observing presence and audio activity.
        case watch(Bool)
        /// Start the capture IO, building the chain if there is none, and the frame tick.
        case startIO
        /// Stop the IO and the frame tick; the fate says what becomes of the chain.
        case stopIO(ChainFate)
        /// The chain kept through a silence stop isn't needed any more: tear it down when idle.
        case releaseChain
        /// The chain delivers nothing: destroy it and build a fresh one. The IO stays on.
        case rebuildChain
        /// Tell the visualizers: no frames for now (`.paused`), or no live capture at all
        /// (`.unavailable`, so they animate decoratively).
        case status(Status)
    }

    /// What becomes of the tap chain when the IO stops.
    public enum ChainFate: Equatable {
        /// Kept for the next listen: the stop was for silence alone.
        case keep
        /// Destroyed after the idle teardown, unless the IO starts again first.
        case tearDownWhenIdle
        /// Destroyed now: it delivered nothing even after a rebuild.
        case discard
    }

    public enum Status: Equatable {
        case live, paused, unavailable
    }

    public static let viewerGrace: TimeInterval = 1
    /// Silence this long stops the IO; also the IO's grace after the last other player stops.
    public static let silenceTimeout: TimeInterval = 4
    /// How long a listen after a silence stop runs before giving up again.
    public static let listenWindow: TimeInterval = 1
    public static let firstListen: TimeInterval = 15
    public static let maxListen: TimeInterval = 60
    /// Quick, for a device switch caught mid-way; later failures in a row wait longer.
    public static let firstRetry: TimeInterval = 5
    public static let retryDelay: TimeInterval = 60
    /// Peaks at or below this are silence. 1e-4 is −80 dBFS: paused streams write exact zeros.
    public static let silenceThreshold: Float = 1e-4

    public var perform: ((Command) -> Void)?

    private let scheduler: DelayScheduler
    private let checkPermission: () -> Bool
    private let viewers: DemandSet<String>
    private let io: DemandSet<String>

    /// A visualizer is on screen, or was within `viewerGrace`.
    public private(set) var isWatching = false
    /// `.watch(true)` was sent and not yet undone.
    private var observing = false
    private var hasPermission = true
    private var presenceOK = false
    private var players: [AudioPlayer] = []

    private var failures = 0
    private var retryWork: ScheduledWork?

    public private(set) var isSilenceLatched = false
    /// The IO running now is a listen (a short window) rather than a capture that heard sound.
    public private(set) var isListening = false
    /// The wait before the next listen after a silence stop.
    public private(set) var nextListenDelay = SpectrumGate.firstListen
    private var listenWork: ScheduledWork?

    private var quietSince: TimeInterval = 0
    private var lastDelivery: TimeInterval = 0
    private var rebuiltDeadChain = false
    private var discardOnStop = false
    /// The IO is stopped with the chain kept for a listen.
    private var chainKept = false

    /// `checkPermission` runs each time watching starts (System Audio Recording not known to be
    /// off, in the app); false keeps capture unavailable until the next time.
    public init(scheduler: DelayScheduler, checkPermission: @escaping () -> Bool) {
        self.scheduler = scheduler
        self.checkPermission = checkPermission
        viewers = DemandSet(stopGrace: Self.viewerGrace, scheduler: scheduler)
        io = DemandSet(stopGrace: Self.silenceTimeout, scheduler: scheduler)
        viewers.onStart = { [weak self] in self?.startWatching() }
        viewers.onStop = { [weak self] in self?.stopWatching() }
        io.onStart = { [weak self] in self?.ioStarted() }
        io.onStop = { [weak self] in self?.ioStopped() }
    }

    deinit {
        listenWork?.cancel()
        retryWork?.cancel()
    }

    /// The permission check passed and no failure is waiting out its retry.
    public var isAvailable: Bool { hasPermission && retryWork == nil }

    /// The capture IO is running (including its grace after the last other player stopped).
    public var isCapturing: Bool { io.isRunning }

    public var status: Status { !isAvailable ? .unavailable : io.isRunning ? .live : .paused }

    // MARK: - Inputs

    /// One visualizer on screen. Keep the token while it is; releasing or dropping it lets go.
    public func acquireViewer() -> DemandToken { viewers.acquire("visualizer") }

    public func setPresence(_ presence: Presence) {
        let ok = presence.touchBarVisible && presence.shouldDoVisualWork
        guard isWatching, ok != presenceOK else { return }
        presenceOK = ok
        if !ok {
            listenWork?.cancel()   // nobody to listen for; the bar coming back listens at once
            listenWork = nil
            update()
            io.skipGrace()         // the bar went dark or the Mac is saving power: stop now
        } else if isSilenceLatched {
            listen()               // back at the bar: listen now rather than at the backed-off time
        } else {
            update()
        }
    }

    public func setActivity(_ activity: AudioActivity) {
        guard isWatching else { return }
        if activity.players != players {
            players = activity.players
            unlatch()              // someone started or stopped: capture again
        }
        update()
    }

    /// Playback probably just started (a now-playing source flipped to playing). Ends a silence
    /// latch now instead of at the next listen, for players that resume on a stream they kept open.
    public func noteLikelyPlayback() {
        guard isSilenceLatched else { return }
        unlatch()
        update()
    }

    /// One frame tick while the IO runs. `delivered`: audio arrived since the last tick. `peak`:
    /// the newest audio's peak |sample|, 0…1 at full scale.
    public func frame(delivered: Bool, peak: Float) {
        guard io.isRunning else { return }
        let now = scheduler.now
        if delivered {
            lastDelivery = now
            failures = 0
            rebuiltDeadChain = false
            if peak > Self.silenceThreshold {   // false for NaN too
                quietSince = now
                isListening = false
                nextListenDelay = Self.firstListen
            }
        }
        let window = isListening ? Self.listenWindow : Self.silenceTimeout
        if now - lastDelivery >= window {
            if rebuiltDeadChain {
                latch(discard: true)
            } else {
                rebuiltDeadChain = true
                lastDelivery = now
                quietSince = now
                perform?(.rebuildChain)
            }
        } else if now - quietSince >= window {
            latch(discard: false)
        }
    }

    /// The chain couldn't be built or started. Capture is unavailable until the retry, booked here.
    /// Returns the wait, or nil when nobody is watching (the next watcher starts afresh).
    @discardableResult
    public func captureFailed() -> TimeInterval? {
        guard isWatching else { return nil }
        failures += 1
        let delay = failures == 1 ? Self.firstRetry : Self.retryDelay
        let wasCapturing = io.isRunning
        retryWork?.cancel()
        retryWork = scheduler.schedule(after: delay) { [weak self] in self?.retry() }
        update()
        io.skipGrace()             // the stop tells the visualizers
        if !wasCapturing { perform?(.status(.unavailable)) }
        return delay
    }

    // MARK: - Decisions

    /// Everything but the silence latch allows the IO.
    private var canCapture: Bool { isWatching && presenceOK && !players.isEmpty && isAvailable }

    /// Re-derives whether the IO runs, and lets go of a kept chain once no listen can use it.
    private func update() {
        io.set("capture", canCapture && !isSilenceLatched)
        if chainKept && !io.isRunning && !(isSilenceLatched && canCapture) {
            chainKept = false
            perform?(.releaseChain)
        }
    }

    private func startWatching() {
        isWatching = true
        hasPermission = checkPermission()
        guard hasPermission else { return }
        observing = true
        perform?(.watch(true))
    }

    private func stopWatching() {
        isWatching = false
        if observing {
            observing = false
            perform?(.watch(false))
        }
        presenceOK = false
        players = []
        unlatch()
        failures = 0
        retryWork?.cancel()        // the next viewer tries afresh
        retryWork = nil
        update()
        io.skipGrace()
    }

    private func ioStarted() {
        let now = scheduler.now
        quietSince = now
        lastDelivery = now
        rebuiltDeadChain = false
        chainKept = false
        perform?(.startIO)
    }

    private func ioStopped() {
        let fate: ChainFate
        if discardOnStop {
            fate = .discard
        } else if isSilenceLatched && canCapture {
            fate = .keep
        } else {
            fate = .tearDownWhenIdle
        }
        chainKept = fate == .keep
        perform?(.stopIO(fate))
        perform?(.status(isAvailable ? .paused : .unavailable))
    }

    /// Stops the IO for silence and books the next listen.
    private func latch(discard: Bool) {
        isSilenceLatched = true
        isListening = false
        discardOnStop = discard
        update()
        io.skipGrace()             // already quiet for the whole window
        discardOnStop = false
        listenWork?.cancel()
        listenWork = scheduler.schedule(after: nextListenDelay) { [weak self] in self?.listen() }
        nextListenDelay = min(Self.maxListen, nextListenDelay * 2)
    }

    private func listen() {
        listenWork?.cancel()
        listenWork = nil
        guard isSilenceLatched else { return }
        isSilenceLatched = false
        isListening = true
        update()
    }

    private func unlatch() {
        isSilenceLatched = false
        isListening = false
        nextListenDelay = Self.firstListen
        listenWork?.cancel()
        listenWork = nil
    }

    private func retry() {
        retryWork = nil
        guard isWatching else { return }
        if isAvailable { perform?(.status(.paused)) }   // back from `.unavailable`: live mode again
        update()
    }
}
