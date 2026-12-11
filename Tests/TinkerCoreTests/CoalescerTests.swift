import Foundation
import Testing
@testable import TinkerCore

// Times below are binary fractions (a 0.25 s window, 1/16 and 1/32 s steps) so the fake clock's
// sums are exact and "due at the window end" can't miss by one ulp.

/// A coalescer on a fake clock that records the time of every fire.
private final class Rig {
    let clock = ManualScheduler()
    var fires: [TimeInterval] = []
    lazy var coalescer = Coalescer(window: 0.25, scheduler: clock) { [unowned self] in
        self.fires.append(self.clock.now)
    }
}

@Test func coalescerDefaultWindowIs200ms() {
    #expect(Coalescer(scheduler: ManualScheduler()) {}.window == 0.2)
}

@Test func coalescerFirstTriggerFiresImmediately() {
    let r = Rig()
    r.coalescer.trigger()
    #expect(r.fires == [0])
    #expect(!r.coalescer.isPending)
}

@Test func coalescerBurstCollapsesToOneTrailingFireAtWindowEnd() {
    let r = Rig()
    r.coalescer.trigger()                                  // leading edge at 0
    for _ in 0..<5 { r.clock.advance(by: 0.03125); r.coalescer.trigger() }   // 1/32 … 5/32
    #expect(r.fires == [0])
    #expect(r.coalescer.isPending)
    #expect(r.clock.pendingCount == 1)                     // one booking, not five
    r.clock.advance(by: 1)
    #expect(r.fires == [0, 0.25])                          // pinned to the window end
}

@Test func coalescerTrailingFireIsNotPushedBackByLaterTriggers() {
    let r = Rig()
    r.coalescer.trigger()
    r.clock.advance(by: 0.1875); r.coalescer.trigger()     // late in the window
    r.clock.advance(by: 0.03125)                           // 0.21875: not yet due
    #expect(r.fires == [0])
    r.clock.advance(by: 0.03125)                           // 0.25: due, not 0.1875 + 0.25
    #expect(r.fires == [0, 0.25])
}

@Test func coalescerTriggerAfterQuietWindowFiresImmediatelyAgain() {
    let r = Rig()
    r.coalescer.trigger()
    r.clock.advance(by: 0.5)
    r.coalescer.trigger()
    #expect(r.fires == [0, 0.5])
    #expect(!r.coalescer.isPending)
}

@Test func coalescerSteadyStreamFiresOncePerWindow() {
    let r = Rig()
    // A trigger every 62.5 ms for one second: the leading fire, then one per window, never starved.
    for _ in 0..<16 {
        r.coalescer.trigger()
        r.clock.advance(by: 0.0625)
    }
    r.clock.advance(by: 1)
    #expect(r.fires == [0, 0.25, 0.5, 0.75, 1.0])
}

@Test func coalescerCancelDropsTrailingFireAndResetsWindow() {
    let r = Rig()
    r.coalescer.trigger()
    r.clock.advance(by: 0.0625); r.coalescer.trigger()
    r.coalescer.cancel()
    #expect(!r.coalescer.isPending)
    r.clock.advance(by: 1)
    #expect(r.fires == [0])                                // the booked trailing fire never ran
    r.coalescer.trigger()
    #expect(r.fires == [0, 1.0625])                        // and the next trigger is a leading edge
}

@Test func coalescerCancelInsideWindowMakesNextTriggerImmediate() {
    let r = Rig()
    r.coalescer.trigger()
    r.clock.advance(by: 0.0625)
    r.coalescer.cancel()
    r.coalescer.trigger()                                  // still inside the old window
    #expect(r.fires == [0, 0.0625])
}

@Test func coalescerFireNowAbsorbsBookedTrailingFire() {
    let r = Rig()
    r.coalescer.trigger()
    r.clock.advance(by: 0.0625); r.coalescer.trigger()     // books a trailing fire at 0.25
    r.clock.advance(by: 0.0625); r.coalescer.fireNow()     // 0.125: fires, cancels the booking
    #expect(r.fires == [0, 0.125])
    #expect(r.clock.pendingCount == 0)
    r.clock.advance(by: 0.0625); r.coalescer.trigger()     // 0.1875 is inside fireNow's window
    r.clock.advance(by: 1)
    #expect(r.fires == [0, 0.125, 0.375])
}

@Test func coalescerHonoursConfiguredWindow() {
    let clock = ManualScheduler()
    var fires: [TimeInterval] = []
    let c = Coalescer(window: 1.0, scheduler: clock) { fires.append(clock.now) }
    c.trigger()
    clock.advance(by: 0.25); c.trigger()
    clock.advance(by: 5)
    #expect(fires == [0, 1.0])
}

@Test func coalescerTriggerFromInsideActionBooksTrailingFire() {
    let clock = ManualScheduler()
    var fires = 0
    var c: Coalescer!
    c = Coalescer(window: 0.25, scheduler: clock) {
        fires += 1
        if fires == 1 { c.trigger() }                      // a refresh that finds more to do
    }
    c.trigger()
    #expect(fires == 1 && c.isPending)
    clock.advance(by: 0.25)
    #expect(fires == 2 && !c.isPending)
}

@Test func coalescerDeinitCancelsBookedFire() {
    let clock = ManualScheduler()
    var fires = 0
    var c: Coalescer? = Coalescer(window: 0.25, scheduler: clock) { fires += 1 }
    c?.trigger(); c?.trigger()
    #expect(clock.pendingCount == 1)
    c = nil
    #expect(clock.pendingCount == 0)
    clock.advance(by: 1)
    #expect(fires == 1)
}

@Test func queueSchedulerRunsAndCancels() async {
    // The production scheduler: one action runs, a cancelled one doesn't, and `now` moves.
    let queue = DispatchQueue(label: "QueueSchedulerTest")
    let scheduler = QueueScheduler(queue: queue)
    let start = scheduler.now
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        queue.async {
            var ran: [String] = []
            let cancelled = scheduler.schedule(after: 0.01) { ran.append("cancelled") }
            _ = scheduler.schedule(after: 0.02) {
                ran.append("kept")
                #expect(ran == ["kept"])
                #expect(scheduler.now - start >= 0.02)
                done.resume()
            }
            cancelled.cancel()
        }
    }
}

@Test func cancelHandleRunsOnceOnCancelOrDeinit() {
    var runs = 0
    let h = CancelHandle { runs += 1 }
    h.cancel(); h.cancel()
    #expect(runs == 1 && h.isCancelled)
    var dropped: CancelHandle? = CancelHandle { runs += 1 }
    dropped = nil
    #expect(runs == 2)
    _ = dropped
}
