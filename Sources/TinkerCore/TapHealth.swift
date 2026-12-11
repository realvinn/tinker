import Foundation

/// Watches one app's tap for the ways a running tap fails while the app plays, and says when to
/// rebuild it, with backoff, and when to stop trying.
///
/// - **Stalled:** our IO is supposed to be running but its cycle count hasn't moved between two
///   checks (an aggregate can come back from sleep that way). The app is muted by the tap and
///   nothing re-renders it, so it is silent.
/// - **Silent / never delivered:** the IO runs but every buffer the tap hands over is exact
///   digital zero (the tap's zero-buffer bug), for `silenceLimit` since the IO started or since
///   the last real sample. A tap that never delivered a sample at all is caught the same way,
///   from its IO start. A call counter can't see this one: the callbacks keep coming.
///
/// Rebuilds back off: the first comes as soon as a problem is seen, then at least 8, 16, 32 and
/// 60 s apart, up to `maxAttempts`. Stalls and silence each have their own budget: an app that
/// holds its output open while playing nothing (a quiet call, a game, a WebAudio page) spends the
/// silence budget in a couple of minutes, and a stall after that (a wake, say) must still be
/// rebuilt rather than given up on at once. The first non-zero buffer from any tap of the app
/// resets both. Past the limit the verdict is `giveUp`: for a stall the engine drops the tap (the
/// app plays untouched rather than stuck silent); for silence it keeps the tap and stops checking
/// for silence, since an app playing nothing looks exactly like the bug.
///
/// Pure and clock-injected: every call takes `now` (monotonic seconds, the engine clock), so
/// tests drive it with plain numbers. One per app, kept across its rebuilds; `tapBuilt` starts a
/// new tap's watch without forgetting the backoff.
public struct TapHealth {
    public enum Problem: Equatable {
        case stalled
        case silent
        case neverDelivered
    }

    public enum Verdict: Equatable {
        case ok
        case rebuild(Problem)
        case giveUp(Problem)
    }

    /// Digital silence this long while the IO runs is the zero-buffer bug (or an app playing
    /// nothing; the backoff keeps that cheap).
    public static let silenceLimit: TimeInterval = 8
    /// IO this young isn't judged stalled: the first cycles can take a moment to come.
    public static let stallGrace: TimeInterval = 1
    /// Rebuilds before giving up.
    public static let maxAttempts = 5

    /// One kind of problem's rebuilds since the tap last delivered a real sample.
    private struct Budget {
        var attempts = 0
        /// No rebuild for this kind before this (engine clock).
        var nextRebuildAt: TimeInterval = -.infinity
    }

    /// Rebuilds since the tap last delivered a real sample, stalls and silence together.
    public var attempts: Int { stalls.attempts + silence.attempts }
    /// The last problem whose attempts ran out, until a real sample or `reset()`.
    public private(set) var gaveUp: Problem?

    private var stalls = Budget()
    private var silence = Budget()
    /// Silence ran out of attempts: it is no longer judged (stalls still are).
    private var silenceGivenUp = false

    private var born: TimeInterval
    private var ioSince: TimeInterval?
    private var lastCycles: UInt64?
    private var lastSignal: TimeInterval?

    public init(now: TimeInterval) {
        born = now
    }

    /// Delay before rebuild number `attempt + 1`, after `attempt` rebuilds: 8, 16, 32, 60, 60…
    public static func backoff(after attempt: Int) -> TimeInterval {
        guard attempt > 0 else { return 0 }
        return min(60, 8 * pow(2, Double(attempt - 1)))
    }

    /// A new tap replaced the old one (or the first one was built). The backoff carries over.
    public mutating func tapBuilt(now: TimeInterval) {
        born = now
        ioSince = nil
        lastCycles = nil
        lastSignal = nil
    }

    /// The tap's IO started (the app began playing).
    public mutating func ioStarted(now: TimeInterval) {
        ioSince = max(now, born)
        lastCycles = nil
    }

    /// The tap's IO stopped (the app went quiet). Nothing is judged until it starts again.
    public mutating func ioStopped() {
        ioSince = nil
        lastCycles = nil
    }

    /// The user changed the app's settings, or its devices changed: whatever failed may work
    /// now, so start afresh.
    public mutating func reset() {
        stalls = Budget()
        silence = Budget()
        gaveUp = nil
        silenceGivenUp = false
    }

    /// One periodic look at the tap.
    /// - `cycles`: the IOProc's call count.
    /// - `lastSignal`: when the tap last delivered a non-zero sample (engine clock), nil if never.
    /// - `expectsAudio`: false while the app is muted; silence is then what the user asked for,
    ///   so only a stall is judged.
    public mutating func check(now: TimeInterval, cycles: UInt64, lastSignal signal: TimeInterval?,
                               expectsAudio: Bool) -> Verdict {
        if let signal, signal > (lastSignal ?? -.infinity) {
            lastSignal = signal
            if signal >= born { reset() }   // a real sample: every problem so far is over
        }
        guard let ioSince else { return .ok }
        let previous = lastCycles
        lastCycles = cycles

        var problem: Problem?
        if let previous, cycles == previous, now - ioSince >= Self.stallGrace {
            problem = .stalled
        } else if expectsAudio, !silenceGivenUp {
            let heard = lastSignal.map { $0 >= born ? $0 : -.infinity } ?? -.infinity
            if now - max(ioSince, heard) >= Self.silenceLimit {
                problem = heard.isFinite ? .silent : .neverDelivered
            }
        }
        guard let problem else { return .ok }
        let stalled = problem == .stalled
        var budget = stalled ? stalls : silence
        defer { if stalled { stalls = budget } else { silence = budget } }
        if budget.attempts >= Self.maxAttempts {
            gaveUp = problem
            if !stalled { silenceGivenUp = true }
            return .giveUp(problem)
        }
        guard now >= budget.nextRebuildAt else { return .ok }
        budget.attempts += 1
        budget.nextRebuildAt = now + Self.backoff(after: budget.attempts)
        return .rebuild(problem)
    }
}
