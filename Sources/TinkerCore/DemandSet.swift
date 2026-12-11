import Foundation

/// Reference-counted demand for one piece of optional work (a tap, a poller, a listener set),
/// kept per reason so you can see *why* it is running: `"mixerOpen"`, `"visualizerVisible"`, …
/// `onStart` runs on the first demand (0→1) and `onStop` when the last one goes (→0), so the work
/// runs exactly while someone needs it. `ActivationRefCount` does the same for the Dock icon only.
///
/// With a `stopGrace`, the stop waits that long and is called off if demand returns in time: a
/// Touch Bar reload drops and re-takes every widget's demand in one run-loop turn, and should not
/// tear a tap down and rebuild it.
///
/// Two ways to hold demand:
/// - `acquire(_:)` returns a `DemandToken`. Many tokens may share a reason; each releases once,
///   on `release()` or when dropped.
/// - `set(_:_:)` holds at most one demand per reason, for state that is already a Bool
///   (a popover is open or not). Setting the same value twice is a no-op.
///
/// Confined to one context, like `Coalescer`: create, acquire, release (including dropping the
/// last reference to a token) and set on the scheduler's queue, usually main. Callbacks run
/// there, and the state is settled before they run, so they may acquire or release themselves.
/// Deinit fires no callbacks: an owner going away stops its own work.
public final class DemandSet<Reason: Hashable> {
    public var onStart: (() -> Void)?
    public var onStop: (() -> Void)?
    public let stopGrace: TimeInterval
    private let scheduler: DelayScheduler?

    private var counts: [Reason: Int] = [:]
    private var held: [Reason: DemandToken] = [:]
    private var graceStop: ScheduledWork?

    /// True from `onStart` until `onStop`, including a stop grace in progress.
    public private(set) var isRunning = false
    /// Live demands across all reasons.
    public private(set) var total = 0

    /// `scheduler` is required when `stopGrace > 0`: that is the only thing it is used for.
    public init(stopGrace: TimeInterval = 0, scheduler: DelayScheduler? = nil,
                onStart: (() -> Void)? = nil, onStop: (() -> Void)? = nil) {
        precondition(stopGrace <= 0 || scheduler != nil, "DemandSet: a stop grace needs a scheduler")
        self.stopGrace = max(0, stopGrace)
        self.scheduler = scheduler
        self.onStart = onStart
        self.onStop = onStop
    }

    deinit { graceStop?.cancel() }

    /// True while anything demands the work (false during a stop grace).
    public var isDemanded: Bool { total > 0 }

    /// Reasons with at least one live demand.
    public var reasons: Set<Reason> { Set(counts.keys) }

    public func count(for reason: Reason) -> Int { counts[reason] ?? 0 }

    /// Take one demand for `reason`. Keep the token: dropping it releases the demand.
    public func acquire(_ reason: Reason) -> DemandToken {
        let (token, starting) = take(reason)
        if starting { onStart?() }
        return token
    }

    /// Hold (`true`) or drop (`false`) this reason's single Bool-style demand. Idempotent.
    public func set(_ reason: Reason, _ wanted: Bool) {
        if wanted {
            guard held[reason] == nil else { return }
            // File the token before `onStart` runs, so a `set(reason, false)` from inside it
            // finds the demand to drop.
            let (token, starting) = take(reason)
            held[reason] = token
            if starting { onStart?() }
        } else {
            held.removeValue(forKey: reason)?.release()
        }
    }

    /// The bookkeeping half of taking a demand: count it and make its token. `starting` says the
    /// caller must run `onStart` next, once it has stored the token.
    private func take(_ reason: Reason) -> (token: DemandToken, starting: Bool) {
        counts[reason, default: 0] += 1
        total += 1
        var starting = false
        if total == 1 {
            if let grace = graceStop {
                // Demand came back inside the grace: the work never stopped, so no callbacks.
                grace.cancel()
                graceStop = nil
            } else if !isRunning {
                isRunning = true
                starting = true
            }
        }
        return (DemandToken { [weak self] in self?.release(reason) }, starting)
    }

    /// If the work is idle but still inside its stop grace, stop it now (going to sleep, say).
    public func skipGrace() {
        guard let grace = graceStop else { return }
        grace.cancel()
        graceStop = nil
        stop()
    }

    private func release(_ reason: Reason) {
        guard let n = counts[reason], n > 0 else { return }
        counts[reason] = n > 1 ? n - 1 : nil
        total -= 1
        guard total == 0, isRunning else { return }
        if stopGrace > 0, let scheduler {
            graceStop = scheduler.schedule(after: stopGrace) { [weak self] in
                guard let self else { return }
                self.graceStop = nil
                if self.total == 0 { self.stop() }
            }
        } else {
            stop()
        }
    }

    private func stop() {
        guard isRunning else { return }
        isRunning = false
        onStop?()
    }
}

/// One unit of demand from a `DemandSet`. Released exactly once: by `release()` (later calls do
/// nothing) or on deinit. Release it on the set's context.
public final class DemandToken {
    private var onRelease: (() -> Void)?

    init(onRelease: @escaping () -> Void) { self.onRelease = onRelease }

    public var isReleased: Bool { onRelease == nil }

    public func release() {
        let release = onRelease
        onRelease = nil
        release?()
    }

    deinit { release() }
}
