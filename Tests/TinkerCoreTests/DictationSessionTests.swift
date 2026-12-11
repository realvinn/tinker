import Testing
@testable import TinkerCore

/// Drives a session through events and returns every effect, in order.
private func run(_ session: inout DictationSession, _ events: [DictationEvent]) -> [DictationEffect] {
    events.flatMap { session.handle($0) }
}

// MARK: Toggle

@Test func aToggleStartsListensAndFinishesOnTheSecondPress() {
    var session = DictationSession()
    #expect(session.phase == .idle)
    #expect(session.handle(.togglePressed) == [.begin(.toggle)])
    #expect(session.phase == .preparing)
    #expect(session.isActive)
    #expect(session.handle(.ready) == [])
    #expect(session.phase == .listening)
    #expect(session.handle(.togglePressed) == [.finish])
    #expect(session.phase == .finishing)
    #expect(session.handle(.finished(text: "Hello there.")) == [.insert("Hello there."), .hide])
    #expect(session.phase == .idle)
    #expect(!session.isActive)
}

@Test func aSecondToggleWhileGettingReadyFinishesTheMomentItIsReady() {
    var session = DictationSession()
    _ = session.handle(.togglePressed)
    #expect(session.handle(.togglePressed) == [])           // remembered, nothing to stop yet
    #expect(session.phase == .preparing)
    #expect(session.handle(.ready) == [.finish])
    #expect(session.phase == .finishing)
}

@Test func pressesWhileFinishingAreIgnored() {
    var session = DictationSession()
    _ = run(&session, [.togglePressed, .ready, .togglePressed])
    #expect(session.phase == .finishing)
    #expect(session.handle(.togglePressed) == [])
    #expect(session.handle(.holdPressed) == [])
    #expect(session.phase == .finishing)
}

// MARK: Hold to talk

@Test func holdToTalkListensWhileTheKeyIsDown() {
    var session = DictationSession()
    #expect(session.handle(.holdPressed) == [.begin(.hold)])
    #expect(session.trigger == .hold)
    _ = session.handle(.ready)
    #expect(session.phase == .listening)
    #expect(session.handle(.holdReleased) == [.finish])
    #expect(session.phase == .finishing)
    #expect(session.handle(.finished(text: "Yes")) == [.insert("Yes"), .hide])
}

@Test func releasingBeforeTheRecogniserIsReadyStillFinishesOnceItIs() {
    var session = DictationSession()
    _ = session.handle(.holdPressed)
    #expect(session.handle(.holdReleased) == [])
    #expect(session.handle(.ready) == [.finish])
    #expect(session.phase == .finishing)
}

@Test func aHoldReleaseMeansNothingToAToggleSessionOrWhenIdle() {
    var session = DictationSession()
    #expect(session.handle(.holdReleased) == [])
    _ = run(&session, [.togglePressed, .ready])
    #expect(session.handle(.holdReleased) == [])
    #expect(session.phase == .listening)
}

@Test func aHoldPressWhileListeningIsAStrayRepeat() {
    var session = DictationSession()
    _ = run(&session, [.holdPressed, .ready])
    #expect(session.handle(.holdPressed) == [])
    #expect(session.phase == .listening)
}

@Test func aTogglePressEndsAHoldSessionToo() {
    var session = DictationSession()
    _ = run(&session, [.holdPressed, .ready])
    #expect(session.handle(.togglePressed) == [.finish])
    #expect(session.phase == .finishing)
}

// MARK: Cancel

@Test func escapeCancelsAtEveryActiveStageWithoutInserting() {
    for stage in [[], [DictationEvent.ready], [.ready, .togglePressed]] {
        var session = DictationSession()
        _ = session.handle(.togglePressed)
        _ = run(&session, stage)
        #expect(session.handle(.cancelRequested) == [.abort, .hide])
        #expect(session.phase == .idle)
        // A result that was already on its way is dropped.
        #expect(session.handle(.finished(text: "late words")) == [])
        #expect(session.handle(.ready) == [])
    }
}

@Test func escapeWhileIdleDoesNothingAndDismissesAnError() {
    var session = DictationSession()
    #expect(session.handle(.cancelRequested) == [])
    _ = run(&session, [.togglePressed, .failed(.microphoneMuted)])
    #expect(session.phase == .failed(.microphoneMuted))
    #expect(session.handle(.cancelRequested) == [.hide])
    #expect(session.phase == .idle)
}

@Test func aCancelledHoldSessionIgnoresTheKeyComingUp() {
    var session = DictationSession()
    _ = run(&session, [.holdPressed, .ready, .cancelRequested])
    #expect(session.handle(.holdReleased) == [])
    #expect(session.phase == .idle)
}

// MARK: Failure

@Test func aFailureTearsDownAndShowsTheError() {
    var session = DictationSession()
    _ = session.handle(.togglePressed)
    #expect(session.handle(.failed(.microphoneMuted)) == [.abort, .showError(.microphoneMuted)])
    #expect(session.phase == .failed(.microphoneMuted))
    #expect(!session.isActive)
    #expect(session.handle(.errorDismissed) == [.hide])
    #expect(session.phase == .idle)
}

@Test func aFailureMidListeningDropsWhatWasHeard() {
    var session = DictationSession()
    _ = run(&session, [.togglePressed, .ready])
    #expect(session.handle(.failed(.recognizerFailed)) == [.abort, .showError(.recognizerFailed)])
    #expect(session.handle(.finished(text: "partial")) == [])
}

@Test func aFailureWhenIdleIsIgnored() {
    var session = DictationSession()
    #expect(session.handle(.failed(.recognizerFailed)) == [])
    #expect(session.phase == .idle)
}

@Test func anErrorDismissalOnlyMattersWhileTheErrorShows() {
    var session = DictationSession()
    #expect(session.handle(.errorDismissed) == [])
    _ = run(&session, [.togglePressed, .failed(.noMicrophone)])
    // Starting again replaces the error.
    #expect(session.handle(.togglePressed) == [.begin(.toggle)])
    #expect(session.phase == .preparing)
    // The old error's timer firing now must not tear the new session down.
    #expect(session.handle(.errorDismissed) == [])
    #expect(session.phase == .preparing)
}

@Test func aHoldCanStartFromAnErrorToo() {
    var session = DictationSession()
    _ = run(&session, [.togglePressed, .failed(.microphoneDenied)])
    #expect(session.handle(.holdPressed) == [.begin(.hold)])
    #expect(session.trigger == .hold)
}

// MARK: Nothing heard

@Test func finishingWithNothingHeardIsAGentleError() {
    var session = DictationSession()
    _ = run(&session, [.togglePressed, .ready, .togglePressed])
    #expect(session.handle(.finished(text: "  \n ")) == [.abort, .showError(.nothingHeard)])
    #expect(session.phase == .failed(.nothingHeard))
}

@Test func aFinishThatArrivesBeforeAnyStopStillInsertsWhatWasHeard() {
    // The recogniser ended by itself (the input went away mid-way, with words heard).
    var session = DictationSession()
    _ = run(&session, [.togglePressed, .ready])
    #expect(session.handle(.finished(text: "Kept words")) == [.insert("Kept words"), .hide])
    #expect(session.phase == .idle)
}

// MARK: Limit

@Test func theTimeLimitFinishesLikeASecondPress() {
    var session = DictationSession()
    _ = run(&session, [.holdPressed, .ready])
    #expect(session.handle(.limitReached) == [.finish])
    #expect(session.phase == .finishing)
    #expect(session.handle(.limitReached) == [])
}

@Test func theTimeLimitWhileGettingReadyWaitsForReady() {
    var session = DictationSession()
    _ = session.handle(.togglePressed)
    #expect(session.handle(.limitReached) == [])
    #expect(session.handle(.ready) == [.finish])
}

@Test func theTimeLimitWhenIdleDoesNothing() {
    var session = DictationSession()
    #expect(session.handle(.limitReached) == [])
}

// MARK: Stale events

@Test func readyAndFinishedWhenIdleAreIgnored() {
    var session = DictationSession()
    #expect(session.handle(.ready) == [])
    #expect(session.handle(.finished(text: "x")) == [])
    #expect(session.phase == .idle)
}

@Test func aFreshSessionAfterAFinishStartsClean() {
    var session = DictationSession()
    _ = run(&session, [.holdPressed, .holdReleased])   // release remembered, then...
    _ = session.handle(.cancelRequested)               // ...cancelled before it was ready
    // The remembered stop must not leak into the next session.
    _ = session.handle(.togglePressed)
    #expect(session.handle(.ready) == [])
    #expect(session.phase == .listening)
}

// MARK: Copy

@Test func everyFailureHasAPlainTitleDetailAndSymbol() {
    let all: [DictationFailure] = [.microphoneDenied, .microphoneMuted, .noMicrophone, .recognizerFailed, .nothingHeard,
                                   .serverUnreachable(.noAddress), .serverUnreachable(.unreachable),
                                   .serverUnreachable(.certificate), .serverError("The connection dropped")]
    for failure in all {
        #expect(!failure.title.isEmpty)
        #expect(!failure.detail.isEmpty)
        #expect(!failure.symbol.isEmpty)
    }
    #expect(DictationFailure.microphoneMuted.title == "Microphone is muted")
}
