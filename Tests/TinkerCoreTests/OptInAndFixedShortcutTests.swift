import Testing
@testable import TinkerCore

// Opt-in toys (left out of the first-run preset) and fixed shortcut keys (Quit Guard's ⌘Q), which
// the manager shows as taken, claims like any key, and lets a live toy step aside from.

private let cmdQ = KeyCombo(keyCode: 0x0C, modifiers: [.command])
private let ctrlOptG = KeyCombo(keyCode: 0x05, modifiers: [.control, .option])
private let optCmdK = KeyCombo(keyCode: 0x28, modifiers: [.option, .command])

private final class SpyOptIn: SpyToy {
    override class var descriptor: ToyDescriptor {
        ToyDescriptor(metadata: ToyMetadata(id: "optin", name: "optin", symbol: "gear", summary: ""),
                      restCost: .idle, optIn: true)
    }
}

/// A toy built around one key the user cannot change, like Quit Guard.
private final class SpyFixed: SpyToy {
    override class var descriptor: ToyDescriptor {
        .spy("fixed", shortcuts: [ToyShortcutSpec(id: "q", title: "Guard", defaultKey: cmdQ, isFixed: true)])
    }
}

private final class SpyMore: SpyToy {
    override class var descriptor: ToyDescriptor {
        .spy("more", shortcuts: [ToyShortcutSpec(id: "go", title: "Go", defaultKey: ctrlOptG)])
    }
}

private let fixed = ShortcutRef(toyId: "fixed", shortcutId: "q")
private let go = ShortcutRef(toyId: "more", shortcutId: "go")

@MainActor private func fixedManager(_ store: InMemoryStore = InMemoryStore(), keys: FakeHotkeys = FakeHotkeys(),
                                     on: Bool = false) -> ToyManager {
    let mgr = ToyManager(store: store, hotkeys: keys, scheduler: ManualScheduler())
    mgr.register(SpyFixed.self) { SpyFixed() }
    mgr.register(SpyMore.self) { SpyMore() }
    mgr.bootstrap(firstRun: ToyPreset(name: "", enabledIDs: on ? ["fixed"] : []))
    return mgr
}

// MARK: Opt-in

@Test func optInToysStayOutOfTheEssentialsPreset() {
    let descriptors = [SpyA.descriptor, SpyOptIn.descriptor]
    #expect(SpyOptIn.descriptor.restCost == .idle)
    #expect(SpyOptIn.descriptor.optIn)
    #expect(!SpyA.descriptor.optIn)   // off by default for the flag, so every old toy is unchanged
    #expect(ToyPreset.essentials(descriptors).enabledIDs == ["a"])
    // `plus` is an explicit request, so it still wins.
    #expect(ToyPreset.essentials(descriptors, plus: ["optin"]).enabledIDs == ["a", "optin"])
}

@MainActor @Test func firstRunLeavesAnOptInToyOffAndSavesThat() {
    let store = InMemoryStore()
    let mgr = ToyManager(store: store, scheduler: ManualScheduler())
    mgr.register(SpyA.self) { SpyA() }; mgr.register(SpyOptIn.self) { SpyOptIn() }
    mgr.bootstrap(firstRun: .essentials(mgr.descriptors))
    #expect(mgr.isEnabled(id: "a"))
    #expect(!mgr.isEnabled(id: "optin"))
    #expect(store.bools["toy.optin.enabled"] == false)
    mgr.setEnabled(true, id: "optin")   // switching it on by hand works as for any toy
    #expect(mgr.isEnabled(id: "optin"))
}

@MainActor @Test func aSwitchedOnOptInToyStaysOnAtTheNextLaunch() {
    let store = InMemoryStore()
    do {
        let mgr = ToyManager(store: store, scheduler: ManualScheduler())
        mgr.register(SpyOptIn.self) { SpyOptIn() }
        mgr.bootstrap(firstRun: .essentials(mgr.descriptors))
        mgr.setEnabled(true, id: "optin")
        mgr.shutdown()
    }
    let again = ToyManager(store: store, scheduler: ManualScheduler())
    again.register(SpyOptIn.self) { SpyOptIn() }
    again.bootstrap(firstRun: .essentials(again.descriptors))
    #expect(again.isEnabled(id: "optin"))
}

@Test func optInNoteSaysItIsOffUntilSwitchedOn() {
    #expect(ToyDescriptor.optInExplanation.hasPrefix("Stays off until you switch it on"))
    #expect(SpyOptIn.descriptor.optInNote == ToyDescriptor.optInExplanation)
    #expect(SpyA.descriptor.optInNote == nil, "nothing to say about a toy that is not opt-in")
    // A toy whose reason is not "it changes how your Mac behaves" gives its own.
    let probing = ToyDescriptor(metadata: SpyOptIn.descriptor.metadata, restCost: .idle, optIn: true,
                                optInReason: "it asks monitors what they support.")
    #expect(probing.optInNote == "Stays off until you switch it on: it asks monitors what they support.")
    // A reason alone does not make a toy opt-in.
    #expect(ToyDescriptor(metadata: SpyA.descriptor.metadata, restCost: .idle, optInReason: "x").optInNote == nil)
}

// MARK: Fixed keys

@MainActor @Test func aFixedKeyCannotBeRebound() {
    let store = InMemoryStore()
    let mgr = fixedManager(store)
    #expect(mgr.binding(for: fixed) == cmdQ)
    #expect(mgr.setBinding(optCmdK, for: fixed) == .fixed(fixed))
    #expect(mgr.setBinding(nil, for: fixed) == .fixed(fixed))
    #expect(mgr.resetBinding(for: fixed) == .fixed(fixed))
    #expect(mgr.binding(for: fixed) == cmdQ)
    #expect(store.strings[fixed.storageKey] == nil)
}

@MainActor @Test func aSavedChoiceForAFixedKeyIsIgnored() {
    let store = InMemoryStore()
    store.setString("none", forKey: fixed.storageKey)   // hand-edited defaults
    let mgr = fixedManager(store, on: true)
    #expect(mgr.binding(for: fixed) == cmdQ)
}

@MainActor @Test func aFixedKeyIsTakenWhetherOrNotItsToyIsOn() {
    let mgr = fixedManager()   // off
    #expect(mgr.owner(of: cmdQ) == fixed)
    #expect(mgr.setBinding(cmdQ, for: go) == .taken(cmdQ, by: fixed))
    #expect(mgr.binding(for: go) == ctrlOptG)
}

@MainActor @Test func aFixedKeyIsClaimedWhileOnAndReleasedWhenOff() {
    let keys = FakeHotkeys()
    let mgr = fixedManager(keys: keys)
    #expect(keys.bound.isEmpty)
    mgr.setEnabled(true, id: "fixed")
    #expect(keys.bound["fixed/q"] == cmdQ)
    mgr.setEnabled(false, id: "fixed")
    #expect(keys.bound["fixed/q"] == nil)
}

@MainActor @Test func aFixedKeyIsDeliveredToItsToyAsPressAndRelease() {
    let keys = FakeHotkeys()
    let mgr = fixedManager(keys: keys, on: true)
    let router = HotkeyRouter(manager: mgr)
    router.route(globalId: "fixed/q")
    router.routeRelease(globalId: "fixed/q")
    let toy = mgr.toy(id: "fixed") as? SpyToy
    #expect(toy?.handledShortcuts == ["q"])
    #expect(toy?.handledReleases == ["q"])
}

// MARK: Pausing a key

@MainActor @Test func pausingAShortcutReleasesItAndResumingClaimsItAgain() {
    let keys = FakeHotkeys()
    let mgr = fixedManager(keys: keys, on: true)
    mgr.setShortcutPaused(true, for: fixed)
    #expect(keys.bound["fixed/q"] == nil)
    #expect(mgr.owner(of: cmdQ) == fixed)           // paused is still taken
    #expect(mgr.binding(for: fixed) == cmdQ)
    mgr.setShortcutPaused(true, for: fixed)         // idempotent: no second release
    #expect(keys.log == ["+fixed/q", "-fixed/q"])
    mgr.setShortcutPaused(false, for: fixed)
    #expect(keys.bound["fixed/q"] == cmdQ)
}

@MainActor @Test func aPauseSurvivesSuspensionAndIsForgottenWhenTheToyGoesOff() {
    let keys = FakeHotkeys()
    let mgr = fixedManager(keys: keys, on: true)
    mgr.setShortcutPaused(true, for: fixed)
    let handle = mgr.suspendHotkeys()
    handle.cancel()                                  // the recorder closing must not revive a paused key
    #expect(keys.bound["fixed/q"] == nil)
    mgr.setEnabled(false, id: "fixed")
    mgr.setEnabled(true, id: "fixed")                // a fresh instance starts unpaused
    #expect(keys.bound["fixed/q"] == cmdQ)
}

@MainActor @Test func pausingDuringSuspensionClaimsNothingUntilResumed() {
    let keys = FakeHotkeys()
    let mgr = fixedManager(keys: keys, on: true)
    let handle = mgr.suspendHotkeys()
    mgr.setShortcutPaused(true, for: fixed)
    mgr.setShortcutPaused(false, for: fixed)
    #expect(keys.bound["fixed/q"] == nil)            // still suspended
    handle.cancel()
    #expect(keys.bound["fixed/q"] == cmdQ)
}

@MainActor @Test func pausingForAnOffToyIsIgnoredSoItCannotLeakIntoTheNextRun() {
    let keys = FakeHotkeys()
    let mgr = fixedManager(keys: keys)               // off
    mgr.setShortcutPaused(true, for: fixed)
    mgr.setShortcutPaused(true, for: ShortcutRef(toyId: "nope", shortcutId: "x"))
    mgr.setEnabled(true, id: "fixed")
    #expect(keys.bound["fixed/q"] == cmdQ)
}

// MARK: Keys held for a moment

@MainActor @Test func aHeldKeyIsClaimedUntilItsHandleIsCancelled() {
    let keys = FakeHotkeys()
    let mgr = fixedManager(keys: keys)
    let esc = KeyCombo(keyCode: 0x35, modifiers: [])
    let handle = mgr.holdKey(esc, globalId: "dictation/cancel")
    #expect(keys.bound["dictation/cancel"] == esc)
    handle?.cancel()
    #expect(keys.bound["dictation/cancel"] == nil)
}

@MainActor @Test func aHeldKeyStepsAsideForARecorderAndComesBack() {
    let keys = FakeHotkeys()
    let mgr = fixedManager(keys: keys, on: true)
    let esc = KeyCombo(keyCode: 0x35, modifiers: [])
    let hold = mgr.holdKey(esc, globalId: "dictation/cancel")
    let recorder = mgr.suspendHotkeys()
    #expect(keys.bound.isEmpty, "Escape must reach the recorder")
    recorder.cancel()
    #expect(keys.bound["dictation/cancel"] == esc)
    #expect(keys.bound["fixed/q"] == cmdQ)
    hold?.cancel()
    #expect(keys.bound["dictation/cancel"] == nil)
}

@MainActor @Test func aKeyHeldWhileARecorderListensIsClaimedOnlyOnResume() {
    let keys = FakeHotkeys()
    let mgr = fixedManager(keys: keys)
    let esc = KeyCombo(keyCode: 0x35, modifiers: [])
    let recorder = mgr.suspendHotkeys()
    let hold = mgr.holdKey(esc, globalId: "dictation/cancel")
    #expect(keys.bound.isEmpty)
    recorder.cancel()
    #expect(keys.bound["dictation/cancel"] == esc)
    hold?.cancel()
    #expect(keys.bound.isEmpty)
}

@MainActor @Test func cancellingAReplacedHoldLeavesTheNewOneAlone() {
    let keys = FakeHotkeys()
    let mgr = fixedManager(keys: keys)
    let esc = KeyCombo(keyCode: 0x35, modifiers: [])
    let first = mgr.holdKey(esc, globalId: "dictation/cancel")
    let second = mgr.holdKey(esc, globalId: "dictation/cancel")
    first?.cancel()
    #expect(keys.bound["dictation/cancel"] == esc)
    second?.cancel()
    #expect(keys.bound["dictation/cancel"] == nil)
}

// MARK: Is the key held right now

@MainActor @Test func aKeyIsClaimedOnlyWhileItsToyHoldsIt() {
    // What the status menu asks before drawing ⌘Q beside "Quit Tinker".
    let keys = FakeHotkeys()
    let mgr = fixedManager(keys: keys)
    #expect(!mgr.isClaimed(cmdQ), "the toy is off: taken (nobody else may have it) but not held")
    #expect(mgr.owner(of: cmdQ) == fixed)
    mgr.setEnabled(true, id: "fixed")
    #expect(mgr.isClaimed(cmdQ))
    mgr.setShortcutPaused(true, for: fixed)          // an app that must see ⌘Q is in front
    #expect(!mgr.isClaimed(cmdQ))
    mgr.setShortcutPaused(false, for: fixed)
    #expect(mgr.isClaimed(cmdQ))
    let recording = mgr.suspendHotkeys()             // a shortcut recorder is open
    #expect(!mgr.isClaimed(cmdQ))
    recording.cancel()
    #expect(mgr.isClaimed(cmdQ))
    mgr.setEnabled(false, id: "fixed")
    #expect(!mgr.isClaimed(cmdQ))
    #expect(!mgr.isClaimed(ctrlOptG), "another toy's key, with that toy off")
}

@MainActor @Test func aKeyTheSystemRefusedIsNotClaimed() {
    let keys = FakeHotkeys()
    keys.refused = ["fixed/q"]
    let mgr = fixedManager(keys: keys, on: true)
    #expect(!mgr.isClaimed(cmdQ))
}

// MARK: Presets and the fixed key

@MainActor @Test func aPresetCannotTakeAFixedKeyOrRebindIt() {
    let mgr = fixedManager()                         // Quit Guard off: its key is taken all the same
    // Another toy's preset that wants ⌘Q is refused, and says whose key it is.
    let greedy = ShortcutPreset(toyId: "more", entries: [.init(shortcutId: "go", key: cmdQ)])
    #expect(!greedy.isApplied(in: mgr))
    let outcome = greedy.apply(to: mgr)
    #expect(outcome.bound == 0)
    #expect(outcome.refused.map(\.refusal) == [.taken(cmdQ, by: fixed)])
    #expect(mgr.binding(for: go) == ctrlOptG, "left as it was")
    #expect(greedy.report(outcome, in: mgr).contains("is the shortcut for fixed › Guard"))
    // A preset for the fixed shortcut itself cannot move it, even by first clearing it to make
    // room for another of its entries.
    let mover = ShortcutPreset(toyId: "fixed", entries: [.init(shortcutId: "q", key: optCmdK)])
    let moved = mover.apply(to: mgr)
    #expect(moved.refused.map(\.refusal) == [.fixed(fixed)])
    #expect(mgr.binding(for: fixed) == cmdQ)
    #expect(mover.report(moved, in: mgr).contains("its key is fixed"))
}

@Test func noShippedPresetOrRecommendationWantsQuitGuardsKey() {
    #expect(QuitGuardKey.combo == cmdQ)
    let all = DictationShortcuts.recommended + ClipboardShortcuts.recommended + WindowLayoutPreset.recommended
    #expect(!all.contains { $0.key == QuitGuardKey.combo })
    // Nor the same physical key with ⌘ and anything else that a slip of a finger turns into ⌘Q.
    #expect(!all.contains { $0.key.keyCode == QuitGuardKey.combo.keyCode && $0.key.modifiers == [.command, .shift] })
}
