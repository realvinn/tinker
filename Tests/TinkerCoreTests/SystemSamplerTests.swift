import Foundation
import Testing
@testable import TinkerCore

/// A collector on the fake clock. Every pass records what it was asked for and returns counters
/// that advance with the clock, so the maths downstream has something real to chew on: the CPU's
/// one core is busy 50% of the time, and the network moves 1000 bytes down per second.
private final class FakeCollector: SystemCollecting {
    var begun = 0, ended = 0
    var passes: [(at: TimeInterval, readings: Set<SystemReading>)] = []
    var isOpen: Bool { begun > ended }

    func begin() { begun += 1 }
    func end() { ended += 1 }

    func collect(_ readings: Set<SystemReading>, at: TimeInterval) -> RawSample {
        passes.append((at, readings))
        var raw = RawSample(at: at)
        if readings.contains(.cpu) {
            let t = UInt32(at * 100)
            raw.cpu = CPUCounters(cores: [CoreTicks(user: t / 2, system: 0, idle: t - t / 2, nice: 0)])
        }
        if readings.contains(.network) {
            raw.network = NetworkCounters(interfaces: ["en0": InterfaceCounters(bytesIn: UInt64(at * 1000), bytesOut: 0)])
        }
        if readings.contains(.disk) { raw.disk = DiskCounters(availableBytes: 10, totalBytes: 100) }
        if readings.contains(.temperature) {
            // Warms a degree a second, so a test can tell a fresh read from a repeated one.
            raw.sensors = [SensorValue(name: "PMU tdie1", celsius: 40 + at)]
        }
        if readings.contains(.memory) {
            raw.memory = MemoryCounters(pageSize: 4096, totalBytes: 1 << 30, freePages: 0, activePages: 0, inactivePages: 0,
                                        wiredPages: 10, compressedPages: 0, purgeablePages: 0, internalPages: 10, externalPages: 0)
        }
        return raw
    }
}

private final class Rig {
    let clock = ManualScheduler()
    let collector = FakeCollector()
    let sampler: SystemSampler
    var received: [Int: [SystemSnapshot]] = [:]

    init() { sampler = SystemSampler(collector: collector, scheduler: clock) }

    @discardableResult
    func add(_ tag: Int, _ readings: Set<SystemReading>, every interval: TimeInterval) -> Int {
        sampler.add(readings: readings, interval: interval) { [unowned self] in self.received[tag, default: []].append($0) }
    }
}

@Test func samplerDoesNothingWithNoSubscribers() {
    let r = Rig()
    #expect(!r.sampler.isRunning && !r.sampler.isTimerBooked)
    r.clock.advance(by: 600)
    #expect(r.collector.passes.isEmpty && r.collector.begun == 0 && r.clock.pendingCount == 0)
}

@Test func firstSubscriberOpensTheCollectorReadsAtOnceAndBooksOneTimer() {
    let r = Rig()
    r.add(1, [.disk, .memory], every: 5)
    #expect(r.collector.begun == 1 && r.collector.isOpen)
    #expect(r.collector.passes.count == 1 && r.collector.passes[0].readings == [.disk, .memory])
    #expect(r.received[1]?.count == 1 && r.received[1]?[0].disk != nil, "values arrive without waiting an interval")
    #expect(r.clock.pendingCount == 1 && r.sampler.isRunning)
}

@Test func lastSubscriberLeavingStopsEverythingAndDropsState() {
    let r = Rig()
    let a = r.add(1, [.cpu], every: 2)
    let b = r.add(2, [.disk], every: 10)
    r.sampler.remove(a)
    #expect(r.collector.isOpen && r.sampler.isRunning)
    r.sampler.remove(b)
    #expect(!r.collector.isOpen && r.collector.ended == 1)
    #expect(!r.sampler.isRunning && !r.sampler.isTimerBooked && r.clock.pendingCount == 0)
    #expect(r.sampler.latest == SystemSnapshot(), "nothing of the past is kept")
    let passesBefore = r.collector.passes.count
    r.clock.advance(by: 600)
    #expect(r.collector.passes.count == passesBefore, "no tick after the last subscriber left")
}

@Test func removingTwiceOrAnUnknownIdIsHarmless() {
    let r = Rig()
    let a = r.add(1, [.disk], every: 5)
    r.sampler.remove(a)
    r.sampler.remove(a)
    r.sampler.remove(999)
    #expect(r.collector.ended == 1)
}

@Test func timerTicksAtTheSubscribersInterval() {
    let r = Rig()
    r.add(1, [.disk], every: 5)
    r.clock.advance(by: 4.9)
    #expect(r.collector.passes.count == 1)
    r.clock.advance(by: 0.2)
    #expect(r.collector.passes.count == 2)
    r.clock.advance(by: 10)
    #expect(r.collector.passes.count == 4)
    #expect(r.received[1]?.count == 4)
}

@Test func aRateReadingGetsItsSecondSampleAfterTheWarmUpNotAFullInterval() {
    let r = Rig()
    r.add(1, [.cpu, .network], every: 5)
    #expect(r.received[1]?[0].cpu == nil && r.received[1]?[0].network == nil)
    r.clock.advance(by: SystemSampler.warmUp + 0.01)
    let second = r.received[1]?.last
    #expect(r.received[1]?.count == 2)
    #expect(second?.cpu?.total == 0.5)
    #expect(second?.network == NetworkRate(downBytesPerSecond: 1_000, upBytesPerSecond: 0))
    // From then on, the interval.
    let count = r.received[1]!.count
    r.clock.advance(by: 4)
    #expect(r.received[1]!.count == count)
    r.clock.advance(by: 1.1)
    #expect(r.received[1]!.count == count + 1)
}

@Test func aSlowSubscriberDoesNotMakeTheFastOneWaitAndGetsOnlyItsOwnReadings() {
    let r = Rig()
    r.add(1, [.cpu], every: 1)
    r.add(2, [.disk], every: 5)
    r.clock.advance(by: 10.5)
    // The fast one is served about every second; the slow one about every five.
    #expect((r.received[1]?.count ?? 0) >= 10)
    #expect(r.received[2]?.count == 3)               // immediate, ~5, ~10
    #expect(r.received[1]?.allSatisfy { $0.disk == nil } == true)
    #expect(r.received[2]?.allSatisfy { $0.cpu == nil } == true)
}

@Test func aTickReadsOnlyWhatTheDueSubscribersAskedFor() {
    let r = Rig()
    r.add(1, [.cpu], every: 1)
    r.add(2, [.disk], every: 30)
    r.collector.passes.removeAll()
    r.clock.advance(by: 5)
    #expect(!r.collector.passes.isEmpty)
    #expect(r.collector.passes.allSatisfy { $0.readings == [.cpu] }, "the disk was not due")
}

@Test func subscribersDueWithinASliceOfEachOtherShareOnePass() {
    let r = Rig()
    r.add(1, [.disk], every: 5)
    r.clock.advance(by: 0.3)
    r.add(2, [.memory], every: 5)          // due 0.3 s after the first, inside the 0.5 s slack
    r.collector.passes.removeAll()
    r.clock.advance(by: 5.0)
    #expect(r.collector.passes.count == 1, "one wake-up served both")
    #expect(r.collector.passes[0].readings == [.disk, .memory])
    #expect(r.received[1]?.count == 2 && r.received[2]?.count == 2)
}

@Test func aNewSubscriberWantingAReadingSomeoneAlreadyHasIsHandedItWithoutAnExtraPass() {
    let r = Rig()
    r.add(1, [.disk], every: 5)
    let passes = r.collector.passes.count
    r.add(2, [.disk], every: 5)
    #expect(r.collector.passes.count == passes)
    #expect(r.received[2]?.first?.disk != nil)
}

@Test func aNewSubscriberWithANewReadingTriggersAPassForJustThatReading() {
    let r = Rig()
    r.add(1, [.disk], every: 5)
    r.add(2, [.memory], every: 5)
    #expect(r.collector.passes.last?.readings == [.memory])
}

@Test func aFasterSubscriberPullsTheTimerIn() {
    let r = Rig()
    r.add(1, [.disk], every: 30)
    r.add(2, [.memory], every: 1)
    #expect(r.sampler.shortestInterval == 1)
    #expect(r.clock.nextDeadline.map { $0 - r.clock.now } == 1)
}

@Test func theFastSubscriberLeavingLetsTheTimerRelax() {
    let r = Rig()
    r.add(1, [.disk], every: 30)
    let fast = r.add(2, [.memory], every: 1)
    r.sampler.remove(fast)
    #expect(r.sampler.shortestInterval == 30)
    #expect(r.clock.pendingCount == 1)
    #expect((r.clock.nextDeadline ?? 0) - r.clock.now > 20)
}

@Test func aReadingNobodyWantsAnyMoreStartsFromScratchWhenSomeoneAsksAgain() {
    let r = Rig()
    r.add(1, [.disk], every: 5)
    let net = r.add(2, [.network], every: 1)
    r.clock.advance(by: 3)
    #expect(r.sampler.latest.network != nil)
    r.sampler.remove(net)
    #expect(r.sampler.latest.network == nil)
    r.clock.advance(by: 100)
    r.add(3, [.network], every: 1)
    #expect(r.received[3]?.first?.network == nil, "no baseline survives, so no rate over a 100 s gap")
    r.clock.advance(by: 1)
    #expect(r.received[3]?.last?.network?.downBytesPerSecond == 1_000)
}

@Test func intervalsBelowTheFloorAreRaisedToIt() {
    let r = Rig()
    r.add(1, [.disk], every: 0.01)
    #expect(r.sampler.shortestInterval == SystemSampler.minInterval)
    r.add(2, [.memory], every: -5)
    #expect(r.sampler.shortestInterval == SystemSampler.minInterval)
}

@Test func aDeliveryMayUnsubscribeItselfAndTheSamplerStopsCleanly() {
    let r = Rig()
    var id = 0
    var calls = 0
    id = r.sampler.add(readings: [.disk], interval: 1) { [unowned r] _ in
        calls += 1
        if calls == 2 { r.sampler.remove(id) }
    }
    r.clock.advance(by: 1.1)
    #expect(calls == 2)
    #expect(!r.sampler.isRunning && r.collector.ended == 1 && r.clock.pendingCount == 0)
    r.clock.advance(by: 60)
    #expect(calls == 2)
}

@Test func aDeliveryMayUnsubscribeAnotherDueSubscriberWhichThenGetsNothing() {
    let r = Rig()
    var other = 0
    r.sampler.add(readings: [.disk], interval: 1) { [unowned r] _ in
        if r.received[2]?.count == 1 { r.sampler.remove(other) }
    }
    other = r.add(2, [.disk], every: 1)
    r.clock.advance(by: 1.1)
    #expect(r.received[2]?.count == 1, "removed before its delivery in the same tick")
    #expect(r.sampler.subscriberCount == 1)
}

@Test func removeAllStopsEverythingAtOnce() {
    let r = Rig()
    r.add(1, [.disk], every: 1)
    r.add(2, [.cpu], every: 2)
    r.sampler.removeAll()
    #expect(!r.sampler.isRunning && r.clock.pendingCount == 0 && r.collector.ended == 1)
    r.sampler.removeAll()
    #expect(r.collector.ended == 1)
}

@Test func restartingAfterAFullStopOpensTheCollectorAgain() {
    let r = Rig()
    r.sampler.remove(r.add(1, [.disk], every: 1))
    r.add(2, [.disk], every: 1)
    #expect(r.collector.begun == 2 && r.collector.ended == 1 && r.collector.isOpen)
}

@Test func wantedReadingsIsTheUnionOfEverySubscription() {
    let r = Rig()
    r.add(1, [.cpu, .memory], every: 2)
    r.add(2, [.memory, .disk], every: 5)
    #expect(r.sampler.wantedReadings == [.cpu, .memory, .disk])
}

@Test func aSlowRateSubscriberStillGetsItsRateOnEveryTick() {
    // The menu-bar readout offers refreshes up to 60 s; a rate over that window is still a rate.
    let r = Rig()
    r.add(1, [.cpu, .network], every: 60)
    r.clock.advance(by: SystemSampler.warmUp + 0.01)
    #expect(r.received[1]?.last?.cpu != nil)
    for _ in 0..<3 {
        r.clock.advance(by: 60)
        #expect(r.received[1]?.last?.cpu?.total == 0.5, "the baseline is a minute old, not stale")
        #expect(r.received[1]?.last?.network?.downBytesPerSecond == 1_000)
    }
}

// MARK: Slow readings

@Test func slowReadingsAreReadAboutEveryFiveSecondsHoweverOftenTheyAreAskedFor() {
    // The open Tinker menu: everything, every second.
    let r = Rig()
    r.add(1, Set(SystemReading.allCases), every: 1)
    r.clock.advance(by: 12.5)
    func reads(of reading: SystemReading) -> [TimeInterval] {
        r.collector.passes.filter { $0.readings.contains(reading) }.map(\.at)
    }
    // The rates pull the second tick in to the warm-up, so the ticks fall on the half second and
    // a slow reading is taken on the tick nearest its five seconds.
    #expect(reads(of: .temperature) == [0, 4.5, 9.5], "the sensors: at once, then on their own cadence")
    #expect(reads(of: .disk) == [0, 4.5, 9.5])
    #expect(reads(of: .memory).count == 14, "the cheap ones on every tick")
    #expect(reads(of: .battery).count == 14)
    #expect(reads(of: .cpu).count == 14)
    // Every delivery still carries a temperature and a disk reading: the last one read.
    #expect(r.received[1]?.count == 14)
    #expect(r.received[1]?.allSatisfy { $0.temperature != nil && $0.disk != nil } == true)
    #expect(r.received[1]?.last?.temperature?.hottest == 49.5, "the value read at 9.5 s, repeated since")
}

@Test func aTickWithOnlySlowReadingsDueDeliversWithoutTouchingTheHardware() {
    let r = Rig()
    r.add(1, [.temperature], every: 1)
    #expect(r.collector.passes.count == 1)
    r.clock.advance(by: 4.2)
    #expect(r.collector.passes.count == 1, "four ticks, no read")
    #expect(r.received[1]?.count == 5, "and five deliveries, each with the first value")
    #expect(r.received[1]?.allSatisfy { $0.temperature?.hottest == 40 } == true)
    r.clock.advance(by: 1)
    #expect(r.collector.passes.count == 2)
    #expect(r.received[1]?.last?.temperature?.hottest == 45)
}

@Test func aSlowReadingAskedForSlowerThanItsFloorKeepsItsOwnInterval() {
    let r = Rig()
    r.add(1, [.temperature], every: 30)
    r.clock.advance(by: 61)
    #expect(r.collector.passes.map(\.at) == [0, 30, 60])
}

@Test func aSlowReadingsFloorIsForgottenWithItsLastSubscriber() {
    let r = Rig()
    r.add(1, [.memory], every: 1)
    let temperature = r.add(2, [.temperature], every: 1)
    r.clock.advance(by: 1.5)
    r.sampler.remove(temperature)
    r.clock.advance(by: 1)
    // Asked for again two seconds after its last read: nobody holds a value, so it is read now
    // rather than handed nothing until the floor has passed.
    r.add(3, [.temperature], every: 1)
    #expect(r.received[3]?.first?.temperature?.hottest == 42.5)
    // A full stop forgets it too.
    r.sampler.removeAll()
    r.clock.advance(by: 1)
    r.add(4, [.temperature], every: 1)
    #expect(r.received[4]?.first?.temperature?.hottest == 43.5)
}

@Test func onlyTheSlowReadingsHaveAFloor() {
    #expect(SystemReading.allCases.filter { $0.minimumReadInterval > 0 } == [.temperature, .disk])
    #expect(SystemReading.temperature.minimumReadInterval == 5)
    #expect(!SystemReading.temperature.needsTwoSamples && !SystemReading.disk.needsTwoSamples,
            "a rate needs every sample; a floor on one would stretch its window")
}
