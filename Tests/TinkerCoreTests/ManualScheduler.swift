import Foundation
@testable import TinkerCore

/// A fake-clock `DelayScheduler`: time moves only when a test calls `advance(by:)`, which runs
/// every due action in deadline order, with `now` set to that action's deadline while it runs.
/// Shared by every test that needs time (Coalescer, DemandSet, and later units' health checks).
final class ManualScheduler: DelayScheduler {
    private(set) var now: TimeInterval = 0
    private var queue: [(id: Int, at: TimeInterval, action: () -> Void)] = []
    private var nextID = 0

    /// Actions booked and not yet run or cancelled.
    var pendingCount: Int { queue.count }

    /// When the next booked action is due, if any.
    var nextDeadline: TimeInterval? { queue.map(\.at).min() }

    func schedule(after delay: TimeInterval, _ action: @escaping () -> Void) -> ScheduledWork {
        nextID += 1
        let id = nextID
        queue.append((id, now + max(0, delay), action))
        return ScheduledWork { [weak self] in self?.queue.removeAll { $0.id == id } }
    }

    /// Move the clock forward, running what falls due (including actions those actions book).
    func advance(by seconds: TimeInterval) {
        let end = now + seconds
        while let next = queue.filter({ $0.at <= end }).min(by: { ($0.at, $0.id) < ($1.at, $1.id) }) {
            queue.removeAll { $0.id == next.id }
            now = next.at
            next.action()
        }
        now = end
    }
}
