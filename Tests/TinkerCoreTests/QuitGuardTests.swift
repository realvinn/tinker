import Testing
@testable import TinkerCore

// Quit Guard's pure half: the hold state machine with injected time, the exclusion rules and the
// saved choices. Synthetic targets only.

private let safari = QuitGuardTarget(pid: 100, bundleID: "com.example.browser", name: "Browser")
private let notes = QuitGuardTarget(pid: 200, bundleID: "com.example.notes", name: "Notes")

private func hold(_ seconds: Double = 0.6) -> QuitGuardHold { QuitGuardHold(holdSeconds: seconds) }

// MARK: A hold

@Test func aQuickPressShowsTheHintAndQuitsNothing() {
    var h = hold()
    #expect(h.press(target: safari, now: 0) == .began(safari))
    #expect(h.isActive)
    #expect(h.tick(now: 0.04, commandDown: true, frontmostPID: 100) == .progress(safari, fraction: 0.04 / 0.6))
    #expect(h.release(now: 0.1) == .cancelled(safari, .released))
    #expect(!h.isActive)
    // Nothing later quits it either.
    #expect(h.tick(now: 1.0, commandDown: true, frontmostPID: 100) == .none)
}

@Test func holdingForTheFullTimeQuitsOnce() {
    var h = hold()
    _ = h.press(target: safari, now: 10)
    guard case .progress(_, let half) = h.tick(now: 10.3, commandDown: true, frontmostPID: 100) else {
        Issue.record("expected progress"); return
    }
    #expect(abs(half - 0.5) < 1e-9)
    #expect(h.tick(now: 10.6, commandDown: true, frontmostPID: 100) == .quit(safari))
    #expect(h.tick(now: 10.64, commandDown: true, frontmostPID: 100) == .none)   // not twice
    #expect(h.tick(now: 11.0, commandDown: true, frontmostPID: 100) == .none)
    #expect(h.release(now: 11.2) == .finished)
    #expect(!h.isActive)
}

@Test func theHoldTimeIsTheConfiguredOne() {
    var h = hold(1.5)
    _ = h.press(target: safari, now: 0)
    #expect(h.tick(now: 1.0, commandDown: true, frontmostPID: 100) == .progress(safari, fraction: 1.0 / 1.5))
    #expect(h.tick(now: 1.49, commandDown: true, frontmostPID: 100) != .quit(safari))
    #expect(h.tick(now: 1.5, commandDown: true, frontmostPID: 100) == .quit(safari))
}

@Test func aLateTickStillQuitsAndNeverReportsMoreThanFull() {
    var h = hold()
    _ = h.press(target: safari, now: 0)
    #expect(h.tick(now: 5, commandDown: true, frontmostPID: 100) == .quit(safari))   // the main thread stalled
}

// MARK: Auto-repeat

@Test func repeatedPressesDoNotRestartOrRepeatTheHold() {
    var h = hold()
    #expect(h.press(target: safari, now: 0) == .began(safari))
    #expect(h.press(target: safari, now: 0.2) == .none)       // auto-repeat mid-hold
    #expect(h.tick(now: 0.6, commandDown: true, frontmostPID: 100) == .quit(safari))   // from the first press
    #expect(h.press(target: safari, now: 0.7) == .none)       // auto-repeat after the quit
    #expect(h.release(now: 0.9) == .finished)
    #expect(h.press(target: safari, now: 1.5) == .began(safari))   // a fresh press after the key came up
}

// MARK: Key-up that never comes

@Test func commandLiftedFirstCancelsWithoutARelease() {
    var h = hold()
    _ = h.press(target: safari, now: 0)
    #expect(h.tick(now: 0.2, commandDown: false, frontmostPID: 100) == .cancelled(safari, .commandReleased))
    #expect(!h.isActive)
}

@Test func aCompletedHoldWhoseReleaseNeverArrivesFinishesWhenCommandIsUp() {
    var h = hold()
    _ = h.press(target: safari, now: 0)
    _ = h.tick(now: 0.6, commandDown: true, frontmostPID: 100)
    #expect(h.tick(now: 0.8, commandDown: false, frontmostPID: 100) == .finished)
    #expect(!h.isActive)
}

@Test func aCompletedHoldIsForgottenAfterTheTimeoutEvenIfEverythingStaysDown() {
    var h = hold()
    _ = h.press(target: safari, now: 0)
    _ = h.tick(now: 0.6, commandDown: true, frontmostPID: 100)
    #expect(h.tick(now: 0.6 + QuitGuardHold.quitSentTimeout + 0.1, commandDown: true, frontmostPID: 100) == .finished)
    #expect(h.press(target: notes, now: 5) == .began(notes))
}

@Test func aPressLongAfterAQuitWithNoTickIsAFreshPress() {
    var h = hold()
    _ = h.press(target: safari, now: 0)
    _ = h.tick(now: 0.6, commandDown: true, frontmostPID: 100)
    #expect(h.press(target: notes, now: 0.6 + QuitGuardHold.quitSentTimeout + 1) == .began(notes))
}

// MARK: The app changing

@Test func aHoldIsForTheAppItStartedOn() {
    var h = hold()
    _ = h.press(target: safari, now: 0)
    #expect(h.tick(now: 0.3, commandDown: true, frontmostPID: 200) == .cancelled(safari, .appChanged))
    #expect(!h.isActive)
    #expect(h.tick(now: 0.7, commandDown: true, frontmostPID: 200) == .none)   // and nothing quits Notes
}

@Test func noFrontmostAppAtPressDoesNothing() {
    var h = hold()
    #expect(h.press(target: nil, now: 0) == .none)
    #expect(!h.isActive)
}

@Test func noFrontmostAppMidHoldCancels() {
    var h = hold()
    _ = h.press(target: safari, now: 0)
    #expect(h.tick(now: 0.1, commandDown: true, frontmostPID: nil) == .cancelled(safari, .appChanged))
}

@Test func resetDropsAHold() {
    var h = hold()
    _ = h.press(target: safari, now: 0)
    h.reset()
    #expect(!h.isActive)
    #expect(h.release(now: 0.1) == .none)
}

@Test func releaseAndTickWithNothingRunningDoNothing() {
    var h = hold()
    #expect(h.release(now: 0) == .none)
    #expect(h.tick(now: 1, commandDown: true, frontmostPID: 100) == .none)
}

// MARK: Which apps are guarded

@Test func appsAreGuardedUnlessListedOrBuiltIn() {
    #expect(QuitGuardRules.guards(bundleID: "com.example.browser", neverGuard: []))
    #expect(!QuitGuardRules.guards(bundleID: "com.example.browser", neverGuard: ["com.example.browser"]))
    #expect(!QuitGuardRules.guards(bundleID: "COM.Example.Browser", neverGuard: ["com.example.browser"]))   // case
    #expect(QuitGuardRules.guards(bundleID: "com.example.notes", neverGuard: ["com.example.browser"]))
}

@Test func finderTheSystemAndTinkerAreNeverGuarded() {
    for id in ["com.apple.finder", "com.apple.dock", "com.apple.loginwindow", "dev.tinker.app", "com.apple.Finder"] {
        #expect(!QuitGuardRules.guards(bundleID: id, neverGuard: []))
        #expect(QuitGuardRules.isAlwaysPassThrough(bundleID: id))
    }
    #expect(!QuitGuardRules.isAlwaysPassThrough(bundleID: "com.example.browser"))
    #expect(!QuitGuardRules.isAlwaysPassThrough(bundleID: nil))
}

@Test func anAppWithoutABundleIDIsGuarded() {
    #expect(QuitGuardRules.guards(bundleID: nil, neverGuard: QuitGuardSettings.defaultNeverGuard))
}

@Test func theDefaultListIsLowerCaseAndHasNoDuplicates() {
    let list = QuitGuardSettings.defaultNeverGuard
    #expect(list.allSatisfy { $0 == $0.lowercased() })
    #expect(Set(list).count == list.count)
    #expect(list.contains("tv.parsec.www"))
    // Everything on it is something ⌘Q is meant to reach.
    #expect(list.allSatisfy { QuitGuardRules.guards(bundleID: $0, neverGuard: []) })
}

// MARK: Saved choices

@Test func settingsDefaultWhenNothingIsSaved() {
    let s = QuitGuardSettingsStore(store: InMemoryStore()).load()
    #expect(s.holdSeconds == 0.6)
    #expect(s.neverGuard == QuitGuardSettings.defaultNeverGuard)
}

@Test func settingsRoundTrip() {
    let store = InMemoryStore()
    let saved = QuitGuardSettings(holdSeconds: 0.9, neverGuard: ["com.Example.Game", "com.example.vm"])
    QuitGuardSettingsStore(store: store).save(saved)
    let loaded = QuitGuardSettingsStore(store: store).load()
    #expect(loaded.holdSeconds == 0.9)
    #expect(loaded.neverGuard == ["com.example.game", "com.example.vm"])
}

@Test func anEmptyListStaysEmptyRatherThanReturningToTheDefaults() {
    let store = InMemoryStore()
    QuitGuardSettingsStore(store: store).save(QuitGuardSettings(neverGuard: []))
    #expect(QuitGuardSettingsStore(store: store).load().neverGuard.isEmpty)
}

@Test func savingDropsDuplicatesAndBlanks() {
    let store = InMemoryStore()
    QuitGuardSettingsStore(store: store).save(QuitGuardSettings(neverGuard: ["a.b", "A.B", "", "c.d"]))
    #expect(QuitGuardSettingsStore(store: store).load().neverGuard == ["a.b", "c.d"])
}

@Test func aHandEditedListWithDuplicatesLoadsWithoutThem() {
    let store = InMemoryStore()
    store.setString("a.b\nA.B\n\nc.d\na.b", forKey: "quit-guard.neverGuard")
    #expect(QuitGuardSettingsStore(store: store).load().neverGuard == ["a.b", "c.d"])
}

@Test func theHoldTimeStaysInRange() {
    #expect(QuitGuardSettings(holdSeconds: 0).holdSeconds == QuitGuardSettings.holdRange.lowerBound)
    #expect(QuitGuardSettings(holdSeconds: 99).holdSeconds == QuitGuardSettings.holdRange.upperBound)
    #expect(QuitGuardSettings(holdSeconds: .nan).holdSeconds == QuitGuardSettings.holdRange.lowerBound)
    let store = InMemoryStore()
    store.setFloat(40, forKey: "quit-guard.holdSeconds")   // hand-edited defaults
    #expect(QuitGuardSettingsStore(store: store).load().holdSeconds == QuitGuardSettings.holdRange.upperBound)
}

@Test func quitGuardWordsNameTheApp() {
    #expect(QuitGuardText.hint("Safari") == "Hold ⌘Q to quit Safari")
    #expect(QuitGuardText.quitting("Safari") == "Quitting Safari")
    #expect(QuitGuardText.menuRow(appName: "Safari", isGuarded: true) == "Stop Guarding Safari")
    #expect(QuitGuardText.menuRow(appName: "Safari", isGuarded: false) == "Guard Safari Again")
    #expect(QuitGuardText.seconds(0.6) == "0.6 seconds")
    #expect(QuitGuardText.seconds(1.0) == "1 second")
}
