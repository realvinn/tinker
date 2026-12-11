import Foundation
import Testing
@testable import TinkerCore

/// A demand set whose callbacks append to a log, on a fake clock.
private final class Rig {
    let clock = ManualScheduler()
    var log: [String] = []
    let demand: DemandSet<String>

    init(grace: TimeInterval = 0) {
        demand = DemandSet(stopGrace: grace, scheduler: clock)
        demand.onStart = { [unowned self] in self.log.append("start") }
        demand.onStop = { [unowned self] in self.log.append("stop") }
    }
}

@Test func demandFirstAcquireStartsAndLaterOnesDoNot() {
    let r = Rig()
    let a = r.demand.acquire("mixerOpen")
    #expect(r.log == ["start"])
    let b = r.demand.acquire("visualizerVisible")
    let c = r.demand.acquire("visualizerVisible")
    #expect(r.log == ["start"])                            // 1→2→3 is not a transition
    #expect(r.demand.total == 3 && r.demand.isRunning)
    _ = (a, b, c)
}

@Test func demandStopsOnlyWhenTheLastDemandGoes() {
    let r = Rig()
    let a = r.demand.acquire("mixerOpen")
    let b = r.demand.acquire("visualizerVisible")
    a.release()
    #expect(r.log == ["start"] && r.demand.isRunning)
    b.release()
    #expect(r.log == ["start", "stop"])
    #expect(!r.demand.isRunning && !r.demand.isDemanded && r.demand.total == 0)
}

@Test func demandRestartsAfterAFullStop() {
    let r = Rig()
    r.demand.acquire("a").release()
    let again = r.demand.acquire("a")
    #expect(r.log == ["start", "stop", "start"])
    _ = again
}

@Test func demandDuplicateReleaseIsANoOp() {
    let r = Rig()
    let a = r.demand.acquire("visualizerVisible")
    let b = r.demand.acquire("visualizerVisible")
    a.release()
    a.release()                                            // must not eat b's demand
    #expect(a.isReleased)
    #expect(r.demand.count(for: "visualizerVisible") == 1)
    #expect(r.log == ["start"] && r.demand.isRunning)
    b.release()
    b.release()
    #expect(r.log == ["start", "stop"])
    #expect(r.demand.total == 0)                           // never goes negative
}

@Test func demandDroppingTheTokenReleasesIt() {
    let r = Rig()
    var token: DemandToken? = r.demand.acquire("mixerOpen")
    #expect(r.demand.isRunning)
    token = nil
    #expect(r.log == ["start", "stop"])
    _ = token
}

@Test func demandTracksCountsPerReason() {
    let r = Rig()
    let a = r.demand.acquire("mixerOpen")
    let b = r.demand.acquire("visualizerVisible")
    let c = r.demand.acquire("visualizerVisible")
    #expect(r.demand.reasons == ["mixerOpen", "visualizerVisible"])
    #expect(r.demand.count(for: "visualizerVisible") == 2)
    #expect(r.demand.count(for: "nobody") == 0)
    b.release()
    a.release()
    #expect(r.demand.reasons == ["visualizerVisible"])
    _ = c
}

@Test func demandGraceDelaysTheStop() {
    let r = Rig(grace: 3)
    r.demand.acquire("visualizerVisible").release()
    #expect(r.log == ["start"])
    #expect(r.demand.isRunning && !r.demand.isDemanded)    // idle, but inside the grace
    r.clock.advance(by: 2.75)
    #expect(r.log == ["start"])
    r.clock.advance(by: 0.25)
    #expect(r.log == ["start", "stop"] && !r.demand.isRunning)
}

@Test func demandReacquireInsideGraceCancelsTheStop() {
    let r = Rig(grace: 3)
    r.demand.acquire("visualizerVisible").release()
    r.clock.advance(by: 1)
    let back = r.demand.acquire("visualizerVisible")       // a Touch Bar reload re-takes demand
    #expect(r.log == ["start"])                            // no stop, and no second start
    #expect(r.clock.pendingCount == 0)                     // the grace stop is gone
    r.clock.advance(by: 10)
    #expect(r.log == ["start"] && r.demand.isRunning)
    back.release()
    r.clock.advance(by: 3)
    #expect(r.log == ["start", "stop"])
}

@Test func demandGraceRestartsFromTheLatestRelease() {
    let r = Rig(grace: 3)
    r.demand.acquire("a").release()
    r.clock.advance(by: 2)
    r.demand.acquire("a").release()                        // a fresh 3 s from here
    r.clock.advance(by: 2)
    #expect(r.log == ["start"])
    r.clock.advance(by: 1)
    #expect(r.log == ["start", "stop"])
}

@Test func demandSkipGraceStopsAtOnce() {
    let r = Rig(grace: 30)
    r.demand.acquire("a").release()
    r.demand.skipGrace()
    #expect(r.log == ["start", "stop"] && r.clock.pendingCount == 0)
    r.demand.skipGrace()                                   // nothing pending: no-op
    #expect(r.log == ["start", "stop"])
}

@Test func demandSkipGraceIgnoresLiveDemand() {
    let r = Rig(grace: 30)
    let a = r.demand.acquire("a")
    r.demand.skipGrace()
    #expect(r.log == ["start"] && r.demand.isRunning)
    _ = a
}

@Test func demandSetIsIdempotentPerReason() {
    let r = Rig()
    r.demand.set("mixerOpen", true)
    r.demand.set("mixerOpen", true)
    #expect(r.demand.count(for: "mixerOpen") == 1)
    r.demand.set("mixerOpen", false)
    #expect(r.log == ["start", "stop"])
    r.demand.set("mixerOpen", false)                       // already off: no-op
    #expect(r.log == ["start", "stop"] && r.demand.total == 0)
}

@Test func demandSetAndTokensShareTheCount() {
    let r = Rig()
    r.demand.set("mixerOpen", true)
    let t = r.demand.acquire("mixerOpen")
    r.demand.set("mixerOpen", false)
    #expect(r.demand.count(for: "mixerOpen") == 1 && r.demand.isRunning)
    t.release()
    #expect(r.log == ["start", "stop"])
}

@Test func demandWithoutGraceNeedsNoScheduler() {
    var log: [String] = []
    let d = DemandSet<Int>(onStart: { log.append("start") }, onStop: { log.append("stop") })
    d.acquire(1).release()
    #expect(log == ["start", "stop"])
}

@Test func demandTokenOutlivingItsSetIsHarmless() {
    var d: DemandSet<Int>? = DemandSet<Int>()
    let t = d!.acquire(1)
    d = nil
    t.release()                                            // weak link: nothing to release into
    #expect(t.isReleased)
}

@Test func demandCallbacksMayReenter() {
    // onStop taking demand again (e.g. a stop that finds new work) must see settled state.
    let clock = ManualScheduler()
    var log: [String] = []
    var retake: DemandToken?
    let d = DemandSet<String>(scheduler: clock)
    d.onStart = { log.append("start") }
    d.onStop = {
        log.append("stop")
        if retake == nil { retake = d.acquire("followUp") }
    }
    d.acquire("a").release()
    #expect(log == ["start", "stop", "start"])
    #expect(d.isRunning && d.reasons == ["followUp"])
}

@Test func demandSetMayBeDroppedFromOnStart() {
    // A popover that closes while its own open is starting the work (onStart → close handler →
    // set(false)) must stop it, not leave the demand held with nothing to release it.
    var log: [String] = []
    var dropped = false
    let d = DemandSet<String>()
    d.onStart = {
        log.append("start")
        if !dropped { dropped = true; d.set("popover", false) }
    }
    d.onStop = { log.append("stop") }
    d.set("popover", true)
    #expect(log == ["start", "stop"])
    #expect(!d.isRunning && d.total == 0 && d.count(for: "popover") == 0)
    d.set("popover", true)                                 // nothing stale left behind
    #expect(log == ["start", "stop", "start"] && d.count(for: "popover") == 1)
}
