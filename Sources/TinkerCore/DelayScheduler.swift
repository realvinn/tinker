import Dispatch
import Foundation

/// A clock plus a one-shot timer. Time-based logic (`Coalescer`, `DemandSet`) takes one of these
/// instead of calling `asyncAfter` itself, so tests drive it with a fake clock and the app runs
/// it on a dispatch queue.
///
/// Confinement, not locking: a scheduler runs every action on one serial context, and whatever
/// uses it must be called on that same context (for `QueueScheduler`, its queue).
public protocol DelayScheduler: AnyObject {
    /// Monotonic seconds. Only differences mean anything.
    var now: TimeInterval { get }
    /// Runs `action` once, `delay` seconds from now, unless the returned work is cancelled first.
    /// Keep the returned `ScheduledWork` only if you might cancel: dropping it does not cancel.
    func schedule(after delay: TimeInterval, _ action: @escaping () -> Void) -> ScheduledWork
}

/// A pending `DelayScheduler` action. `cancel()` is idempotent, and a no-op once the action ran.
public final class ScheduledWork {
    private var onCancel: (() -> Void)?

    public init(onCancel: @escaping () -> Void) { self.onCancel = onCancel }

    public func cancel() {
        let cancel = onCancel
        onCancel = nil
        cancel?()
    }
}

/// `DelayScheduler` on a dispatch queue. `now` is uptime (it pauses while the Mac sleeps, as the
/// `asyncAfter` deadlines do), and `asyncAfter` already grants the timer 10% leeway, so these
/// one-shots coalesce with other wakeups without asking. Immutable, so any thread may call it;
/// the actions still run only on `queue`.
public final class QueueScheduler: DelayScheduler, Sendable {
    public let queue: DispatchQueue

    public init(queue: DispatchQueue = .main) { self.queue = queue }

    public var now: TimeInterval { TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 }

    public func schedule(after delay: TimeInterval, _ action: @escaping () -> Void) -> ScheduledWork {
        let item = DispatchWorkItem(block: action)
        queue.asyncAfter(deadline: .now() + max(0, delay), execute: item)
        return ScheduledWork { item.cancel() }
    }
}

/// Runs its cancel action exactly once: on the first `cancel()`, or on deinit if nobody called it.
/// The handle for subscriptions (PresenceMonitor, AudioActivityMonitor): keep it for as long as
/// you want callbacks, and drop or cancel it to stop them.
public final class CancelHandle {
    private var onCancel: (() -> Void)?

    public init(_ onCancel: @escaping () -> Void) { self.onCancel = onCancel }

    public var isCancelled: Bool { onCancel == nil }

    public func cancel() {
        let cancel = onCancel
        onCancel = nil
        cancel?()
    }

    deinit { cancel() }
}
