import Foundation
import Testing
@testable import TinkerCore

/// A tap built at 0 whose IO started at 0: the common starting point.
private func running(at t: TimeInterval = 0) -> TapHealth {
    var h = TapHealth(now: t)
    h.ioStarted(now: t)
    return h
}

@Test func aTapDeliveringAudioIsHealthy() {
    var h = running()
    #expect(h.check(now: 2, cycles: 180, lastSignal: 1.9, expectsAudio: true) == .ok)
    #expect(h.check(now: 4, cycles: 370, lastSignal: 3.9, expectsAudio: true) == .ok)
    #expect(h.check(now: 30, cycles: 2800, lastSignal: 29.9, expectsAudio: true) == .ok)
}

@Test func aStalledCallbackIsRebuiltAtOnce() {
    var h = running()
    #expect(h.check(now: 2, cycles: 180, lastSignal: 1.9, expectsAudio: true) == .ok)
    #expect(h.check(now: 4, cycles: 180, lastSignal: 1.9, expectsAudio: true) == .rebuild(.stalled))
}

@Test func aJustStartedIOIsNotCalledStalled() {
    var h = running(at: 10)
    #expect(h.check(now: 10.2, cycles: 0, lastSignal: nil, expectsAudio: true) == .ok)
    #expect(h.check(now: 10.5, cycles: 0, lastSignal: nil, expectsAudio: true) == .ok)   // < stallGrace
    #expect(h.check(now: 11.5, cycles: 0, lastSignal: nil, expectsAudio: true) == .rebuild(.stalled))
}

@Test func idleIOIsNeverJudged() {
    var h = TapHealth(now: 0)   // built while the app was quiet: no IO yet
    #expect(h.check(now: 100, cycles: 0, lastSignal: nil, expectsAudio: true) == .ok)
    h.ioStarted(now: 100)
    h.ioStopped()
    #expect(h.check(now: 200, cycles: 5, lastSignal: nil, expectsAudio: true) == .ok)
}

@Test func digitalSilenceWhilePlayingIsTheZeroBufferBug() {
    var h = running()
    #expect(h.check(now: 2, cycles: 180, lastSignal: 1, expectsAudio: true) == .ok)
    #expect(h.check(now: 8.5, cycles: 800, lastSignal: 1, expectsAudio: true) == .ok)       // 7.5 s silent
    #expect(h.check(now: 9.5, cycles: 900, lastSignal: 1, expectsAudio: true) == .rebuild(.silent))
}

@Test func aTapThatNeverDeliveredIsCaughtFromItsIOStart() {
    var h = running(at: 5)
    #expect(h.check(now: 12, cycles: 600, lastSignal: nil, expectsAudio: true) == .ok)
    #expect(h.check(now: 13, cycles: 700, lastSignal: nil, expectsAudio: true) == .rebuild(.neverDelivered))
}

@Test func silenceCountsFromTheLatestIOStart() {
    // The app played at 1, went quiet (IO stopped), and started again at 50: a fresh 8 s.
    var h = running()
    _ = h.check(now: 2, cycles: 100, lastSignal: 1, expectsAudio: true)
    h.ioStopped()
    h.ioStarted(now: 50)
    #expect(h.check(now: 57, cycles: 700, lastSignal: 1, expectsAudio: true) == .ok)
    #expect(h.check(now: 58.5, cycles: 850, lastSignal: 1, expectsAudio: true) == .rebuild(.silent))
}

@Test func aMutedAppIsOnlyCheckedForStalls() {
    var h = running()
    #expect(h.check(now: 20, cycles: 1900, lastSignal: nil, expectsAudio: false) == .ok)
    #expect(h.check(now: 22, cycles: 1900, lastSignal: nil, expectsAudio: false) == .rebuild(.stalled))
}

@Test func rebuildsBackOffEightSixteenThirtyTwoSixty() {
    #expect([1, 2, 3, 4, 5, 6].map(TapHealth.backoff(after:)) == [8, 16, 32, 60, 60, 60])
    var h = running()
    var t: TimeInterval = 9
    var rebuilds: [TimeInterval] = []
    // A tap that never delivers: each rebuild's replacement is just as silent. Checks every 1 s.
    while t < 300 {
        if case .rebuild = h.check(now: t, cycles: UInt64(t * 100), lastSignal: nil, expectsAudio: true) {
            rebuilds.append(t)
            h.tapBuilt(now: t)
            h.ioStarted(now: t)
        }
        t += 1
    }
    // First at 9 (8 s after the IO start), then no sooner than 8, 16, 32, 60 s later: a fresh
    // tap also needs its own 8 s of silence, so the first gap is the silence limit.
    #expect(rebuilds == [9, 17, 33, 65, 125])
    #expect(h.attempts == TapHealth.maxAttempts)
}

@Test func afterTheAttemptsRunOutTheVerdictIsGiveUp() {
    var h = running()
    var t: TimeInterval = 9
    var verdicts: [TapHealth.Verdict] = []
    while t < 400 {
        let v = h.check(now: t, cycles: UInt64(t * 100), lastSignal: nil, expectsAudio: true)
        if v != .ok { verdicts.append(v) }
        if case .rebuild = v { h.tapBuilt(now: t); h.ioStarted(now: t) }
        t += 1
    }
    #expect(verdicts.filter { $0 == .rebuild(.neverDelivered) }.count == 5)
    // Given up on silence: said once, then quiet (the tap stays; the app may just be playing nothing).
    #expect(verdicts.last == .giveUp(.neverDelivered))
    #expect(verdicts.filter { $0 == .giveUp(.neverDelivered) }.count == 1)
    #expect(h.gaveUp == .neverDelivered)
}

@Test func theFirstRealSampleResetsTheBackoff() {
    var h = running()
    #expect(h.check(now: 9, cycles: 900, lastSignal: nil, expectsAudio: true) == .rebuild(.neverDelivered))
    h.tapBuilt(now: 9)
    h.ioStarted(now: 9)
    #expect(h.attempts == 1)
    // The rebuilt tap carries audio.
    #expect(h.check(now: 11, cycles: 1100, lastSignal: 10.5, expectsAudio: true) == .ok)
    #expect(h.attempts == 0)
    // A later silent spell starts the count again, with no backoff owed.
    #expect(h.check(now: 19, cycles: 1900, lastSignal: 10.5, expectsAudio: true) == .rebuild(.silent))
    #expect(h.attempts == 1)
}

@Test func aStallAfterGivingUpOnSilenceIsStillRebuilt() {
    // An app holding its output open while playing nothing spends the silence budget; when its
    // tap then stalls (a wake), the stall gets rebuilds of its own before any give-up.
    var h = running()
    var t: TimeInterval = 9
    var cycles: UInt64 = 0
    while h.gaveUp == nil && t < 400 {
        cycles += 100
        if case .rebuild = h.check(now: t, cycles: cycles, lastSignal: nil, expectsAudio: true) {
            h.tapBuilt(now: t); h.ioStarted(now: t)
        }
        t += 1
    }
    #expect(h.gaveUp == .neverDelivered)
    // The IO stops advancing.
    var verdicts: [TapHealth.Verdict] = []
    while t < 800 {
        let v = h.check(now: t, cycles: cycles, lastSignal: nil, expectsAudio: true)
        if v != .ok { verdicts.append(v) }
        if case .rebuild = v { h.tapBuilt(now: t); h.ioStarted(now: t) }
        if case .giveUp = v { break }
        t += 1
    }
    #expect(Array(verdicts.prefix(5)) == [TapHealth.Verdict](repeating: .rebuild(.stalled), count: 5))
    #expect(verdicts.last == .giveUp(.stalled))
    #expect(verdicts.count == 6)
}

@Test func silenceAndStallsBackOffSeparately() {
    // A silence rebuild doesn't hold back the rebuild of a stall seen right after it.
    var h = running()
    #expect(h.check(now: 9, cycles: 900, lastSignal: nil, expectsAudio: true) == .rebuild(.neverDelivered))
    h.tapBuilt(now: 9)
    h.ioStarted(now: 9)
    #expect(h.check(now: 11, cycles: 1100, lastSignal: nil, expectsAudio: true) == .ok)
    #expect(h.check(now: 13, cycles: 1100, lastSignal: nil, expectsAudio: true) == .rebuild(.stalled))
    #expect(h.attempts == 2)
}

@Test func aSampleAfterGivingUpResumesChecking() {
    var h = running()
    var t: TimeInterval = 9
    while h.gaveUp == nil && t < 400 {
        if case .rebuild = h.check(now: t, cycles: UInt64(t * 100), lastSignal: nil, expectsAudio: true) {
            h.tapBuilt(now: t); h.ioStarted(now: t)
        }
        t += 1
    }
    #expect(h.gaveUp == .neverDelivered)
    _ = h.check(now: t, cycles: UInt64(t * 100), lastSignal: t - 0.5, expectsAudio: true)
    #expect(h.gaveUp == nil)
    #expect(h.attempts == 0)
}

@Test func aSignalFromBeforeTheTapWasBuiltDoesNotCount() {
    // A stale reading from the replaced tap (clock earlier than this tap's birth) resets nothing.
    var h = running()
    #expect(h.check(now: 9, cycles: 900, lastSignal: nil, expectsAudio: true) == .rebuild(.neverDelivered))
    h.tapBuilt(now: 9)
    h.ioStarted(now: 9)
    #expect(h.check(now: 10, cycles: 1000, lastSignal: 8, expectsAudio: true) == .ok)
    #expect(h.attempts == 1)
}

@Test func resetForgetsEverything() {
    var h = running()
    _ = h.check(now: 9, cycles: 900, lastSignal: nil, expectsAudio: true)
    #expect(h.attempts == 1)
    h.reset()
    #expect(h.attempts == 0 && h.gaveUp == nil)
}
