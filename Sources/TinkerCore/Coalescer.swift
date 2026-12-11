import Foundation

/// Folds bursts of change notifications into a few refreshes. The first trigger after a quiet
/// spell fires at once; every trigger landing within `window` of the last fire folds into ONE
/// trailing fire at the end of that window.
///
///     trigger  ●        ●  ● ●  ●                ●
///     fire     ●────────────────● (last + window) ●
///
/// The leading edge keeps an isolated change instant (a mute click, a device switch). The
/// trailing edge means the last change in a burst is never lost, and at most one fire runs per
/// window however many notifications arrive: Core Audio posts the process list twice per change
/// (E2), and a device switch posts a dozen properties. The trailing fire is pinned to the fire
/// that opened the window, not pushed back by later triggers, so a steady stream still refreshes
/// every `window` instead of starving.
///
/// Confined to the scheduler's context: call it there (the main queue, or the serial queue a
/// `QueueScheduler` wraps), and the action runs there, synchronously inside `trigger()` for the
/// leading edge. Triggering from inside the action books a trailing fire.
public final class Coalescer {
    public let window: TimeInterval
    private let scheduler: DelayScheduler
    private let action: () -> Void
    private var lastFire: TimeInterval?
    private var pending: ScheduledWork?

    public init(window: TimeInterval = 0.2, scheduler: DelayScheduler, action: @escaping () -> Void) {
        self.window = window
        self.scheduler = scheduler
        self.action = action
    }

    deinit { pending?.cancel() }

    /// True while a trailing fire is booked.
    public var isPending: Bool { pending != nil }

    /// Something changed: fire now if the last fire is at least `window` old, otherwise make sure
    /// exactly one trailing fire is booked for the end of the window.
    public func trigger() {
        guard pending == nil else { return }
        let now = scheduler.now
        if let last = lastFire, now - last < window {
            pending = scheduler.schedule(after: last + window - now) { [weak self] in
                guard let self else { return }
                self.pending = nil
                self.fire()
            }
        } else {
            fire()
        }
    }

    /// Fire immediately (say, when a popover opens and wants fresh data), absorbing any booked
    /// trailing fire. Still opens a window, so triggers right after this one coalesce.
    public func fireNow() {
        pending?.cancel()
        pending = nil
        fire()
    }

    /// Drop a booked trailing fire and forget the window: the next trigger fires at once. Call it
    /// when the thing being refreshed stops, so a stale fire can't land after the stop.
    public func cancel() {
        pending?.cancel()
        pending = nil
        lastFire = nil
    }

    private func fire() {
        lastFire = scheduler.now
        action()
    }
}
