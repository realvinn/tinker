import Foundation

/// Reads the Mac. The raw collectors (host_processor_info, IOPowerSources, the HID sensor
/// services, ...) live in the app layer behind this seam, so the sampler's scheduling and the maths
/// on its output are tested without touching a Mac. Called only on the sampler's context, which is
/// never the main thread.
public protocol SystemCollecting: AnyObject {
    /// The first subscriber arrived: open whatever handles reading needs (a HID client, say).
    func begin()
    /// The last one left: close them. Nothing may stay open or running after this.
    func end()
    /// One pass over the readings asked for, stamped `at`. A reading the Mac cannot give stays nil.
    func collect(_ readings: Set<SystemReading>, at: TimeInterval) -> RawSample
}

/// The demand-driven heart of System Monitor: it samples ONLY while someone is displaying a
/// reading. Consumers (the menu while it is open, the menu-bar readout, a Touch Bar widget while
/// the bar is visible) `add` a subscription naming the readings and the interval they need, and
/// the sampler runs one coalesced one-shot timer for all of them:
///
/// - nothing is scheduled, opened or remembered with no subscriber (`isRunning` is false, the
///   collector is told to `end()`, the previous counters are dropped);
/// - the timer always fires for the earliest due subscriber, and subscribers due within a tenth of
///   their interval of that moment share the tick, so a 2 s and a 2.2 s consumer cost one wake-up;
/// - a tick reads only the union of what the *due* subscribers asked for, so a 5 s menu-bar CPU
///   readout does not make a 1 s menu pay for the temperature sensors, and vice versa;
/// - a slow reading is read no more often than its own floor (`SystemReading.minimumReadInterval`:
///   about every 5 s for the temperature sensors and the disk) whoever asks and however often; in
///   between, its subscribers are handed the last value, so the open menu's 1 s tick costs what its
///   cheap readings cost;
/// - a new subscriber gets the current values at once (readings nobody had been reading are read
///   immediately), and a rate that needs a second sample (CPU, network) gets it after a short
///   warm-up rather than a whole interval.
///
/// Confined to the context of its `DelayScheduler` (a serial queue in the app, never main; the
/// test clock in tests): call every method there. Deliveries run there too, synchronously, and
/// may add or remove subscriptions. The app's `SystemMonitorHub` hops results to main.
public final class SystemSampler {
    /// The fastest anyone can ask for. Below this a sample costs more than it tells.
    public static let minInterval: TimeInterval = 0.5
    /// How soon a rate's second sample is taken after its baseline.
    public static let warmUp: TimeInterval = 0.5

    private struct Subscriber {
        let id: Int
        let readings: Set<SystemReading>
        let interval: TimeInterval
        var nextDue: TimeInterval
        let deliver: (SystemSnapshot) -> Void
    }

    private let collector: SystemCollecting
    private let scheduler: DelayScheduler
    private var subscribers: [Subscriber] = []
    private var builder = SystemSnapshotBuilder()
    /// When each reading was last read from the hardware, for `minimumReadInterval`.
    private var lastRead: [SystemReading: TimeInterval] = [:]
    private var timer: ScheduledWork?
    private var nextID = 0
    /// Counts passes over the hardware, for tests and the log.
    public private(set) var passCount = 0

    public init(collector: SystemCollecting, scheduler: DelayScheduler) {
        self.collector = collector
        self.scheduler = scheduler
    }

    deinit { timer?.cancel() }

    /// True while anything is subscribed: the collector is open and a timer is booked.
    public var isRunning: Bool { !subscribers.isEmpty }
    public var subscriberCount: Int { subscribers.count }
    public var isTimerBooked: Bool { timer != nil }

    /// What the next pass would read if everyone were due: the union of all subscriptions.
    public var wantedReadings: Set<SystemReading> {
        subscribers.reduce(into: Set<SystemReading>()) { $0.formUnion($1.readings) }
    }

    /// The shortest interval among the subscriptions, nil with none.
    public var shortestInterval: TimeInterval? { subscribers.map(\.interval).min() }

    /// The latest values, whatever anyone has been handed.
    public var latest: SystemSnapshot { builder.latest }

    /// Subscribe. `deliver` is called now with what is already known, then each time this
    /// subscription falls due. Returns an id for `remove`.
    @discardableResult
    public func add(readings: Set<SystemReading>, interval: TimeInterval,
                    deliver: @escaping (SystemSnapshot) -> Void) -> Int {
        nextID += 1
        let id = nextID
        let interval = max(Self.minInterval, interval)
        let now = scheduler.now
        if subscribers.isEmpty {
            collector.begin()
            builder.reset()
        }
        // Readings nobody has been reading have no value and no baseline: take them now.
        let fresh = readings.subtracting(wantedReadings)
        if !fresh.isEmpty { pass(fresh, at: now) }
        let waitsForRate = readings.contains { $0.needsTwoSamples && !builder.latest.has($0) }
        subscribers.append(Subscriber(id: id, readings: readings, interval: interval,
                                      nextDue: now + (waitsForRate ? min(interval, Self.warmUp) : interval),
                                      deliver: deliver))
        deliver(builder.latest.restricted(to: readings))
        // `deliver` may have removed this very subscription.
        reschedule()
        return id
    }

    public func remove(_ id: Int) {
        guard let index = subscribers.firstIndex(where: { $0.id == id }) else { return }
        let gone = subscribers[index].readings
        subscribers.remove(at: index)
        if subscribers.isEmpty {
            stop()
            return
        }
        // A reading nobody wants any more must not keep a baseline that will be stale by the time
        // someone asks for it again.
        let stillWanted = wantedReadings
        for reading in gone.subtracting(stillWanted) {
            builder.forget(reading)
            lastRead[reading] = nil
        }
        reschedule()
    }

    public func removeAll() {
        guard !subscribers.isEmpty else { return }
        subscribers.removeAll()
        stop()
    }

    private func stop() {
        timer?.cancel()
        timer = nil
        builder.reset()
        lastRead.removeAll()
        collector.end()
    }

    private func pass(_ readings: Set<SystemReading>, at now: TimeInterval) {
        passCount += 1
        builder.ingest(collector.collect(readings, at: now), wanted: readings)
        for reading in readings { lastRead[reading] = now }
    }

    /// Whether a due reading is read on this tick or served from its last value: true unless it
    /// has a floor and was read more recently than that (less the slack a tick may be early by).
    private func isDueForARead(_ reading: SystemReading, at now: TimeInterval) -> Bool {
        let floor = reading.minimumReadInterval
        guard floor > 0, let last = lastRead[reading] else { return true }
        return now - last >= floor - Self.slack(for: floor)
    }

    private func reschedule() {
        timer?.cancel()
        timer = nil
        guard let next = subscribers.map(\.nextDue).min() else { return }
        timer = scheduler.schedule(after: max(0, next - scheduler.now)) { [weak self] in self?.tick() }
    }

    private func tick() {
        timer = nil
        guard !subscribers.isEmpty else { return }
        let now = scheduler.now
        let due = subscribers.filter { $0.nextDue - Self.slack(for: $0.interval) <= now }
        guard !due.isEmpty else { reschedule(); return }
        let wanted = due.reduce(into: Set<SystemReading>()) { $0.formUnion($1.readings) }
            .filter { isDueForARead($0, at: now) }
        // Nothing to read when every due reading is a slow one read a moment ago: the subscribers
        // still get their delivery, with the values they had.
        if !wanted.isEmpty { pass(wanted, at: now) }
        let snapshot = builder.latest
        // Book the next due time before delivering: a delivery may add or remove subscriptions.
        for subscriber in due {
            if let index = subscribers.firstIndex(where: { $0.id == subscriber.id }) {
                subscribers[index].nextDue = now + subscriber.interval
            }
        }
        for subscriber in due where subscribers.contains(where: { $0.id == subscriber.id }) {
            subscriber.deliver(snapshot.restricted(to: subscriber.readings))
        }
        // A delivery may have removed the last subscriber, which already stopped everything.
        if !subscribers.isEmpty { reschedule() }
    }

    /// How early a subscription may be served so it can share a tick: a tenth of its interval, at
    /// most half a second.
    static func slack(for interval: TimeInterval) -> TimeInterval { min(interval * 0.1, 0.5) }
}
