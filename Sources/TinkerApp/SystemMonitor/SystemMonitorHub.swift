import Foundation
import os
import TinkerCore

/// How anything in the app reads the Mac's vitals, and the whole of the Touch Bar widget API.
///
///     // A widget, while the bar is visible (take the subscription on show, drop it on hide):
///     guard let hub = SystemMonitorToy.hub(in: manager) else { /* toy is off: show nothing */ return }
///     subscription = hub.subscribe([.cpu, .network], interval: 2) { snapshot in
///         // main thread; snapshot.cpu?.total (0...1), snapshot.cpu?.clusters, snapshot.network?.downBytesPerSecond, ...
///         // text for it: SystemReadout.segments(for:style:snapshot:), SystemFormat.menuValue(_:_:)
///     }
///     // later, on hide or in deinit: subscription = nil   (or subscription?.cancel())
///
/// The hub samples ONLY while at least one subscription is alive. Each subscription names the
/// readings and the interval it needs; one coalesced timer on a private utility queue serves them
/// all (`SystemSampler`), reads only what the due subscribers asked for, and stops completely, with
/// the collector's handles closed and the previous counters dropped, when the last one is
/// cancelled. A new subscriber gets the current values straight away; CPU and network rates need
/// two samples, so those two read nil in that first delivery and arrive half a second later.
///
/// Handlers run on the main thread. They are delivered with `DispatchQueue.main.async`, which is
/// serviced in the common run-loop modes, so readings keep arriving while a menu is being tracked
/// (`NSEventTrackingRunLoopMode`); a plain `Timer` would not. A cancelled subscription is never
/// called again, even for a result already on its way to main.
///
/// The hub belongs to the live toy instance (`SystemMonitorToy`): switching the toy off shuts it
/// down and every subscription ends with it. Nothing here outlives the toy.
@MainActor
final class SystemMonitorHub {
    /// Slowest interval the widget-facing API lets through: below the sampler's own floor it
    /// would be clamped anyway; stated here so callers see it.
    static let minInterval = SystemSampler.minInterval

    private let queue = DispatchQueue(label: "dev.tinker.system-monitor", qos: .utility)
    /// Confined to `queue`: only ever touched from blocks submitted to it.
    private let sampler: QueueConfined<SystemSampler>
    private let alive = OSAllocatedUnfairLock(initialState: true)
    /// Live subscriptions, counted on main (the sampler's own count is on its queue).
    private(set) var subscriptionCount = 0 {
        didSet {
            if (oldValue > 0) != (subscriptionCount > 0) { onDemandChange?(subscriptionCount > 0) }
        }
    }
    /// Bumped by `shutdown()`, so a handle cancelled afterwards does not count itself out of a
    /// total that was already reset.
    private var generation = 0
    /// Called on main when demand starts (0 to 1) and stops (1 to 0), for logging and tests.
    var onDemandChange: ((Bool) -> Void)?

    init(collector: SystemCollecting = HardwareCollector()) {
        sampler = QueueConfined(SystemSampler(collector: collector, scheduler: QueueScheduler(queue: queue)))
    }

    /// Subscribe for `readings` about every `interval` seconds (at least `minInterval`). The handler
    /// is called on main now-ish with what is already known, then each time the subscription falls
    /// due. Keep the returned handle for as long as you are displaying the readings; dropping or
    /// cancelling it (any thread) ends the subscription, and with the last one, all sampling.
    func subscribe(_ readings: Set<SystemReading>, interval: TimeInterval,
                   handler: @escaping @MainActor (SystemSnapshot) -> Void) -> CancelHandle {
        guard alive.withLock({ $0 }), !readings.isEmpty else { return CancelHandle {} }
        let ticket = Ticket()
        let generation = self.generation
        subscriptionCount += 1
        let alive = self.alive
        queue.async { [sampler] in
            guard !ticket.isCancelled else { return }
            ticket.samplerID = sampler.value.add(readings: readings, interval: interval) { snapshot in
                DispatchQueue.main.async {
                    guard !ticket.isCancelled, alive.withLock({ $0 }) else { return }
                    MainActor.assumeIsolated { handler(snapshot) }
                }
            }
        }
        return CancelHandle { [weak self, queue, sampler] in
            ticket.cancel()
            queue.async {
                if let id = ticket.samplerID { sampler.value.remove(id) }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let self, self.generation == generation { self.subscriptionCount -= 1 }
                }
            }
        }
    }

    /// End every subscription and sampling with it. After this the hub hands out inert handles.
    func shutdown() {
        alive.withLock { $0 = false }
        queue.async { [sampler] in sampler.value.removeAll() }
        generation += 1
        subscriptionCount = 0
    }

    /// One subscription's state. `isCancelled` is read from the queue and from main; `samplerID`
    /// is only touched on the queue.
    private final class Ticket: @unchecked Sendable {
        private let cancelled = OSAllocatedUnfairLock(initialState: false)
        var samplerID: Int?
        var isCancelled: Bool { cancelled.withLock { $0 } }
        func cancel() { cancelled.withLock { $0 = true } }
    }
}

/// A reference that is only used on one queue, which is how `SystemSampler` is meant to be used.
/// Wrapping it says so to the compiler, which cannot see queue confinement.
private final class QueueConfined<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
