import Foundation
import Testing
@testable import TinkerCore

// Frame ticks are 1/4 s (binary-exact, so "4 s of silence" lands on a tick rather than one ulp
// short); the app ticks at 20 Hz, which only makes the edges finer.

private let spotify = AudioActivity(players: [AudioPlayer(pid: 501, bundleID: "com.spotify.client", processObject: 90)])
private let spotifyAndChrome = AudioActivity(players: [
    AudioPlayer(pid: 501, bundleID: "com.spotify.client", processObject: 90),
    AudioPlayer(pid: 777, bundleID: "com.google.Chrome.helper", processObject: 91),
])

/// A gate on a fake clock that logs every command, with the permission granted.
private final class Rig {
    let clock = ManualScheduler()
    var log: [SpectrumGate.Command] = []
    var permission = true
    var permissionChecks = 0
    lazy var gate: SpectrumGate = {
        let gate = SpectrumGate(scheduler: clock) { [unowned self] in
            self.permissionChecks += 1
            return self.permission
        }
        gate.perform = { [unowned self] in self.log.append($0) }
        return gate
    }()

    /// A visualizer on a visible bar with Spotify playing: the IO is running. The log is cleared.
    func live() -> DemandToken {
        let token = gate.acquireViewer()
        gate.setPresence(Presence())
        gate.setActivity(spotify)
        log.removeAll()
        return token
    }

    /// Frame ticks for `seconds`, each delivering audio at `peak` (or nothing).
    func frames(for seconds: TimeInterval, peak: Float = 0, delivered: Bool = true) {
        for _ in 0..<Int(seconds * 4) {
            clock.advance(by: 0.25)
            if gate.isCapturing { gate.frame(delivered: delivered, peak: peak) }
        }
    }

    /// Latch the capture silent (4 s of silence) and clear the log.
    func latch() {
        frames(for: SpectrumGate.silenceTimeout)
        log.removeAll()
    }

    var starts: Int { log.filter { $0 == .startIO }.count }
    var stops: [SpectrumGate.Command] { log.filter { if case .stopIO = $0 { return true } else { return false } } }
}

// MARK: - When the IO runs

@Test func spectrumGateRunsOnlyWhenEveryConditionHolds() {
    let r = Rig()
    let token = r.gate.acquireViewer()
    #expect(r.log == [.watch(true)])
    r.gate.setPresence(Presence())
    #expect(!r.gate.isCapturing)                           // nothing else is playing
    r.gate.setActivity(spotify)
    #expect(r.gate.isCapturing && r.gate.status == .live)
    #expect(r.log == [.watch(true), .startIO])
    _ = token
}

@Test func spectrumGateIgnoresInputsWhileNobodyWatches() {
    let r = Rig()
    r.gate.setPresence(Presence())
    r.gate.setActivity(spotify)
    #expect(!r.gate.isCapturing && r.log.isEmpty)
}

@Test func spectrumGateBarReloadKeepsTheIO() {
    let r = Rig()
    let before = r.live()
    before.release()                                       // the reload drops every subscription…
    let after = r.gate.acquireViewer()                     // …and takes them again in the same turn
    r.frames(for: 2, peak: 0.3)
    #expect(r.gate.isCapturing)
    #expect(r.log.isEmpty)                                 // no stop, no restart, no re-watch
    _ = after
}

@Test func spectrumGateLastViewerLeavingStopsAfterTheGrace() {
    let r = Rig()
    let token = r.live()
    token.release()
    r.clock.advance(by: 0.5)
    #expect(r.gate.isCapturing)
    r.clock.advance(by: 0.5)
    #expect(!r.gate.isCapturing)
    #expect(r.log == [.watch(false), .stopIO(.tearDownWhenIdle), .status(.paused)])
}

@Test func spectrumGatePresenceLossStopsAtOnce() {
    for away in [Presence(screensAsleep: true), Presence(lidClosed: true), Presence(lowPowerMode: true),
                 Presence(thermalState: .serious)] {
        let r = Rig()
        let token = r.live()
        r.gate.setPresence(away)
        #expect(!r.gate.isCapturing)                       // no 4 s grace
        #expect(r.log == [.stopIO(.tearDownWhenIdle), .status(.paused)])
        r.gate.setPresence(Presence())
        #expect(r.gate.isCapturing)                        // back: capture again
        _ = token
    }
}

@Test func spectrumGateLastPlayerStoppingKeepsTheTailForTheGrace() {
    let r = Rig()
    let token = r.live()
    r.gate.setActivity(.silent)
    r.frames(for: 3.75, peak: 0.3)                        // the tail is still sounding
    #expect(r.gate.isCapturing)
    r.clock.advance(by: 0.25)
    #expect(!r.gate.isCapturing)
    #expect(r.stops == [.stopIO(.tearDownWhenIdle)])
    _ = token
}

// MARK: - Silence

@Test func spectrumGateSilenceLatchesAfterFourSeconds() {
    let r = Rig()
    let token = r.live()
    r.frames(for: 3.75)
    #expect(r.gate.isCapturing)
    r.frames(for: 0.25)
    #expect(!r.gate.isCapturing && r.gate.isSilenceLatched)
    #expect(r.log == [.stopIO(.keep), .status(.paused)]) // the chain waits for the next listen
    _ = token
}

@Test func spectrumGateSoundKeepsTheCaptureRunning() {
    let r = Rig()
    let token = r.live()
    r.frames(for: 3, peak: 0.2)
    r.frames(for: 3)                                       // a 3 s pause in the music
    r.frames(for: 3, peak: 0.2)
    #expect(r.gate.isCapturing && r.log.isEmpty)
    _ = token
}

@Test func spectrumGateTreatsQuietAndBrokenPeaksAsSilence() {
    for peak: Float in [0, 5e-5, SpectrumGate.silenceThreshold, .nan] {
        let r = Rig()
        let token = r.live()
        r.frames(for: 4, peak: peak)
        #expect(r.gate.isSilenceLatched, "peak \(peak)")
        _ = token
    }
}

@Test func spectrumGateListensAt15Then30ThenEvery60Seconds() {
    let r = Rig()
    let token = r.live()
    r.latch()                                              // t = 4
    var listens: [TimeInterval] = []
    r.gate.perform = { [unowned r] command in
        r.log.append(command)
        if command == .startIO { listens.append(r.clock.now) }
    }
    r.frames(for: 300)                                     // silence throughout
    #expect(listens == [19, 50, 111, 172, 233, 294])       // each listen lasts 1 s, then waits
    #expect(r.stops.allSatisfy { $0 == .stopIO(.keep) })   // the chain is reused, never rebuilt
    #expect(!r.log.contains(.releaseChain))
    _ = token
}

@Test func spectrumGateSoundDuringAListenResumesCaptureAndResetsTheBackoff() {
    let r = Rig()
    let token = r.live()
    r.latch()                                              // t = 4
    r.clock.advance(by: 15)                                // t = 19: the first listen
    r.frames(for: 1)                                       // silent: latched again at 20
    #expect(r.gate.isSilenceLatched && r.gate.nextListenDelay == 60)
    r.clock.advance(by: 30)                                // t = 50: the second listen
    #expect(r.gate.isListening && r.gate.isCapturing)
    r.frames(for: 0.5, peak: 0.4)                          // the app resumed on its open stream
    #expect(!r.gate.isListening && r.gate.nextListenDelay == SpectrumGate.firstListen)
    r.frames(for: 2)                                       // the full timeout applies again, not 1 s
    #expect(r.gate.isCapturing)
    _ = token
}

@Test func spectrumGatePlayerChangeEndsTheLatch() {
    let r = Rig()
    let token = r.live()
    r.latch()
    r.gate.setActivity(spotifyAndChrome)                   // a browser starts playing
    #expect(r.gate.isCapturing && !r.gate.isSilenceLatched && !r.gate.isListening)
    #expect(r.gate.nextListenDelay == SpectrumGate.firstListen)
    #expect(r.log == [.startIO])
    r.clock.advance(by: 60)                                // the booked listen was dropped
    #expect(r.log == [.startIO])
    _ = token
}

@Test func spectrumGatePlaybackHintEndsTheLatch() {
    let r = Rig()
    let token = r.live()
    r.gate.noteLikelyPlayback()                            // not latched: nothing to do
    #expect(r.log.isEmpty)
    r.latch()
    r.gate.noteLikelyPlayback()
    #expect(r.gate.isCapturing && !r.gate.isListening)
    _ = token
}

@Test func spectrumGateBarReturningListensAtOnce() {
    let r = Rig()
    let token = r.live()
    r.latch()
    r.gate.setPresence(Presence(screensAsleep: true))
    #expect(r.log == [.releaseChain])                      // no listen can use the kept chain now
    #expect(r.clock.pendingCount == 0)                     // and none is booked while dark
    r.gate.setPresence(Presence())
    #expect(r.gate.isCapturing && r.gate.isListening)
    _ = token
}

// MARK: - The kept chain

@Test func spectrumGateReleasesTheKeptChainWhenTheLatchCanNoLongerListen() {
    let r = Rig()
    let token = r.live()
    r.latch()
    r.gate.setActivity(.silent)                            // the paused player closed its stream
    #expect(r.log == [.releaseChain])
    #expect(!r.gate.isCapturing)
    _ = token
}

@Test func spectrumGateReleasesTheKeptChainWhenTheViewersGo() {
    let r = Rig()
    let token = r.live()
    r.latch()
    token.release()
    r.clock.advance(by: 1)
    #expect(r.log == [.watch(false), .releaseChain])
}

// MARK: - Dead chains

@Test func spectrumGateRebuildsADeadChainAtOnce() {
    let r = Rig()
    let token = r.live()
    r.frames(for: 4, delivered: false)                     // not one buffer since the start
    #expect(r.log == [.rebuildChain])
    #expect(r.gate.isCapturing && !r.gate.isSilenceLatched)
    r.frames(for: 10, peak: 0.3)                           // the new chain delivers
    #expect(r.log == [.rebuildChain] && r.gate.isCapturing)
    _ = token
}

@Test func spectrumGateCatchesAChainThatDiesMidSession() {
    let r = Rig()
    let token = r.live()
    r.frames(for: 10, peak: 0.3)
    r.frames(for: 4, delivered: false)                     // stops delivering after a wake, say
    #expect(r.log == [.rebuildChain])
    _ = token
}

@Test func spectrumGateDiscardsASecondDeadChainAndLatches() {
    let r = Rig()
    let token = r.live()
    r.frames(for: 8, delivered: false)
    #expect(r.log == [.rebuildChain, .stopIO(.discard), .status(.paused)])
    #expect(r.gate.isSilenceLatched)
    r.log.removeAll()
    r.clock.advance(by: 15)
    #expect(r.log == [.startIO])                           // the listen builds a fresh chain
    _ = token
}

@Test func spectrumGateListenOnADeadChainRebuildsWithinItsWindow() {
    let r = Rig()
    let token = r.live()
    r.latch()
    r.clock.advance(by: 15)
    r.log.removeAll()
    r.frames(for: 1, delivered: false)
    #expect(r.log == [.rebuildChain])
    _ = token
}

// MARK: - Failures

@Test func spectrumGateRetriesAfterAFailureWithoutAnyOtherEvent() {
    let r = Rig()
    let token = r.live()
    #expect(r.gate.captureFailed() == SpectrumGate.firstRetry)
    #expect(r.gate.status == .unavailable && !r.gate.isCapturing)
    #expect(r.log == [.stopIO(.tearDownWhenIdle), .status(.unavailable)])
    r.log.removeAll()
    r.clock.advance(by: 4.75)
    #expect(r.log.isEmpty)
    r.clock.advance(by: 0.25)                              // steady playback, nothing else changes
    #expect(r.log == [.status(.paused), .startIO])
    #expect(r.gate.status == .live)
    _ = token
}

@Test func spectrumGateFailuresInARowWaitLonger() {
    let r = Rig()
    let token = r.live()
    r.gate.captureFailed()
    r.clock.advance(by: SpectrumGate.firstRetry)
    #expect(r.gate.captureFailed() == SpectrumGate.retryDelay)
    r.clock.advance(by: 59)
    #expect(!r.gate.isCapturing)
    r.clock.advance(by: 1)
    #expect(r.gate.isCapturing)
    r.frames(for: 1, peak: 0.3)                            // delivered audio clears the count
    #expect(r.gate.captureFailed() == SpectrumGate.firstRetry)
    _ = token
}

@Test func spectrumGateFailureWhileStoppedStillSaysUnavailable() {
    let r = Rig()
    let token = r.live()
    r.latch()
    r.gate.captureFailed()                                 // a late report from the capture queue
    #expect(r.log == [.releaseChain, .status(.unavailable)])
    _ = token
}

@Test func spectrumGateFailureAfterTheViewersLeftIsIgnored() {
    let r = Rig()
    r.live().release()
    r.clock.advance(by: 1)
    r.log.removeAll()
    #expect(r.gate.captureFailed() == nil)
    #expect(r.log.isEmpty && r.clock.pendingCount == 0)
}

@Test func spectrumGateNextViewerStartsAfreshAfterAFailure() {
    let r = Rig()
    r.live().release()
    r.gate.captureFailed()                                 // inside the viewer grace
    r.clock.advance(by: 1)                                 // the viewers go: the retry is dropped
    #expect(r.clock.pendingCount == 0)
    let token = r.live()
    #expect(r.gate.status == .live)
    _ = token
}

// MARK: - Permission

@Test func spectrumGateWithoutPermissionWatchesNothing() {
    let r = Rig()
    r.permission = false
    let token = r.gate.acquireViewer()
    #expect(r.log.isEmpty)                                 // no presence, no audio-activity listeners
    #expect(r.gate.status == .unavailable)
    token.release()
    r.clock.advance(by: 1)
    #expect(r.log.isEmpty)
    r.permission = true                                    // checked again for the next viewer
    let again = r.gate.acquireViewer()
    #expect(r.permissionChecks == 2 && r.log == [.watch(true)] && r.gate.status == .paused)
    _ = again
}
