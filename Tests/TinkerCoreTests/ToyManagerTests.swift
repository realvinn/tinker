import Observation
import Testing
@testable import TinkerCore

// The manager is main-thread-confined and builds toys with `MainActor.assumeIsolated`, so every
// test that switches a toy on runs on the main actor.

/// Counts factory calls and keeps the instances made, per toy type.
private final class Factory<T: SpyToy> {
    private(set) var made: [T] = []
    let build: () -> T
    init(_ build: @escaping () -> T) { self.build = build }
    func make() -> T { let toy = build(); made.append(toy); return toy }
    var count: Int { made.count }
}

// MARK: Two layers: registered vs live

@MainActor @Test func registeringCreatesNothing() {
    let mgr = ToyManager(store: InMemoryStore())
    let a = Factory { SpyA() }
    mgr.register(SpyA.self, make: a.make)
    #expect(mgr.descriptors.map(\.id) == ["a"])
    #expect(a.count == 0)
    #expect(!mgr.isEnabled(id: "a")); #expect(mgr.toy(id: "a") == nil)
}

@MainActor @Test func registeredTypeIsKnownWhileOff() {
    let mgr = ToyManager(store: InMemoryStore(), scheduler: ManualScheduler())
    let a = Factory { SpyA() }
    mgr.register(SpyA.self, make: a.make); mgr.bootstrap()
    #expect(mgr.toyType(id: "a") == SpyA.self)   // off: the type, still no instance
    #expect(a.count == 0)
    mgr.setEnabled(true, id: "a"); mgr.setEnabled(false, id: "a")
    #expect(mgr.toyType(id: "a") == SpyA.self)
    #expect(mgr.toyType(id: "nope") == nil)
}

@MainActor @Test func disabledToysAreNeverCreated() {
    let store = InMemoryStore()
    store.setBool(true, forKey: "toy.a.enabled"); store.setBool(false, forKey: "toy.b.enabled")
    let mgr = ToyManager(store: store)
    let a = Factory { SpyA() }; let b = Factory { SpyB() }
    mgr.register(SpyA.self, make: a.make); mgr.register(SpyB.self, make: b.make)
    mgr.bootstrap(firstRun: ToyPreset(name: "All", enabledIDs: ["a", "b"]))
    #expect(a.count == 1); #expect(a.made[0].activations == 1); #expect(a.made[0].isEnabled)
    #expect(b.count == 0)                               // saved off beats the preset
    #expect(mgr.liveToys.count == 1)
    #expect(mgr.descriptors.map(\.id) == ["a", "b"])   // still listed while off
}

@MainActor @Test func setEnabledTogglesAndPersists() {
    let store = InMemoryStore()
    let mgr = ToyManager(store: store, scheduler: ManualScheduler())
    let a = Factory { SpyA() }
    mgr.register(SpyA.self, make: a.make); mgr.bootstrap()
    mgr.setEnabled(true, id: "a")
    #expect(mgr.isEnabled(id: "a")); #expect(a.made[0].activations == 1)
    #expect(store.bool(forKey: "toy.a.enabled") == true)
    mgr.setEnabled(false, id: "a")
    #expect(!mgr.isEnabled(id: "a")); #expect(mgr.toy(id: "a") == nil)
    #expect(a.made[0].deactivations == 1); #expect(!a.made[0].isEnabled)
    #expect(store.bool(forKey: "toy.a.enabled") == false)
}

@MainActor @Test func redundantSetEnabledDoesNothing() {
    let mgr = ToyManager(store: InMemoryStore(), scheduler: ManualScheduler())
    let a = Factory { SpyA() }
    mgr.register(SpyA.self, make: a.make); mgr.bootstrap()
    mgr.setEnabled(false, id: "a")
    mgr.setEnabled(true, id: "a"); mgr.setEnabled(true, id: "a")
    #expect(a.count == 1); #expect(a.made[0].activations == 1)
    mgr.setEnabled(true, id: "nope")   // unknown id is ignored
}

@MainActor @Test func disablingDropsTheInstance() {
    let mgr = ToyManager(store: InMemoryStore(), scheduler: ManualScheduler())
    mgr.register(SpyA.self) { SpyA() }; mgr.bootstrap()
    mgr.setEnabled(true, id: "a")
    weak let instance = mgr.toy(SpyA.self)
    #expect(instance != nil)
    mgr.setEnabled(false, id: "a")
    #expect(instance == nil)   // the manager held the only reference
}

@MainActor @Test func enableDisableEnableRecreates() {
    let mgr = ToyManager(store: InMemoryStore(), scheduler: ManualScheduler())
    let a = Factory { SpyA() }
    mgr.register(SpyA.self, make: a.make); mgr.bootstrap()
    mgr.setEnabled(true, id: "a")
    mgr.setEnabled(false, id: "a")
    mgr.setEnabled(true, id: "a")
    #expect(a.count == 2)
    #expect(a.made[0] !== a.made[1])
    #expect(a.made[0].activations == 1); #expect(a.made[0].deactivations == 1)
    #expect(a.made[1].activations == 1); #expect(a.made[1].deactivations == 0)
    #expect(mgr.toy(SpyA.self) === a.made[1])
}

@MainActor @Test func typedLookupAndInstanceMetadataComeFromTheDescriptor() {
    let mgr = ToyManager(store: InMemoryStore())
    mgr.register(SpyA.self) { SpyA() }; mgr.register(SpyB.self) { SpyB() }
    mgr.bootstrap(firstRun: ToyPreset(name: "", enabledIDs: ["a", "b"]))
    #expect(mgr.toy(SpyA.self)?.metadata.id == "a")
    #expect(mgr.toy(SpyB.self)?.metadata.id == "b")   // the subclass's descriptor, not the base's
    #expect(mgr.liveToys.map { $0.metadata.id } == ["a", "b"])
    #expect(mgr.descriptor(id: "b")?.restCost == .periodic)
}

@MainActor @Test func deactivateSeesTheToyAsAlreadyOff() {
    let mgr = ToyManager(store: InMemoryStore(), scheduler: ManualScheduler())
    mgr.register(SpyA.self) { SpyA() }; mgr.bootstrap()
    mgr.setEnabled(true, id: "a")
    var seenEnabled: Bool?
    mgr.toy(SpyA.self)?.onDeactivate = { [unowned mgr] in seenEnabled = mgr.isEnabled(id: "a") }
    mgr.setEnabled(false, id: "a")
    #expect(seenEnabled == false)   // a menu rebuild from inside deactivate() drops the toy
}

// MARK: Hotkeys

@MainActor @Test func hotkeysAreClaimedOnlyWhileEnabled() {
    let keys = FakeHotkeys()
    let mgr = ToyManager(store: InMemoryStore(), hotkeys: keys, scheduler: ManualScheduler())
    mgr.register(SpyKeys.self) { SpyKeys() }
    mgr.bootstrap()                                     // off: nothing claimed
    #expect(keys.log.isEmpty)
    mgr.setEnabled(true, id: "keys")
    #expect(keys.bound == ["keys/toggle": SpyKeys.toggleKey])   // the unbound spec is skipped
    mgr.setEnabled(false, id: "keys")
    #expect(keys.bound.isEmpty)
    #expect(keys.log == ["+keys/toggle", "-keys/toggle"])
}

@MainActor @Test func disableReleasesHotkeysBeforeDeactivating() {
    let keys = FakeHotkeys()
    let mgr = ToyManager(store: InMemoryStore(), hotkeys: keys, scheduler: ManualScheduler())
    mgr.register(SpyKeys.self) { SpyKeys() }
    mgr.bootstrap(firstRun: ToyPreset(name: "", enabledIDs: ["keys"]))
    var boundDuringDeactivate: [String: KeyCombo]?
    mgr.toy(SpyKeys.self)?.onDeactivate = { boundDuringDeactivate = keys.bound }
    mgr.setEnabled(false, id: "keys")
    #expect(boundDuringDeactivate?.isEmpty == true)
}

@MainActor @Test func reEnablingClaimsHotkeysAgain() {
    let keys = FakeHotkeys()
    let mgr = ToyManager(store: InMemoryStore(), hotkeys: keys, scheduler: ManualScheduler())
    mgr.register(SpyKeys.self) { SpyKeys() }
    mgr.bootstrap(firstRun: ToyPreset(name: "", enabledIDs: ["keys"]))
    mgr.setEnabled(false, id: "keys"); mgr.setEnabled(true, id: "keys")
    #expect(keys.log == ["+keys/toggle", "-keys/toggle", "+keys/toggle"])
    #expect(keys.bound["keys/toggle"] == SpyKeys.toggleKey)
}

@MainActor @Test func aRefusedKeyDoesNotStopTheToy() {
    let keys = FakeHotkeys(); keys.refused = ["keys/toggle"]
    let mgr = ToyManager(store: InMemoryStore(), hotkeys: keys)
    mgr.register(SpyKeys.self) { SpyKeys() }
    mgr.bootstrap(firstRun: ToyPreset(name: "", enabledIDs: ["keys"]))
    #expect(mgr.isEnabled(id: "keys"))
    #expect(keys.bound.isEmpty)
}

// MARK: First run and migration

@MainActor @Test func firstRunAppliesThePresetAndSavesIt() {
    let store = InMemoryStore()
    let mgr = ToyManager(store: store)
    mgr.register(SpyA.self) { SpyA() }; mgr.register(SpyB.self) { SpyB() }
    mgr.bootstrap(firstRun: ToyPreset(name: "", enabledIDs: ["a"]))
    #expect(mgr.isEnabled(id: "a")); #expect(!mgr.isEnabled(id: "b"))
    #expect(store.bools == ["toy.a.enabled": true, "toy.b.enabled": false])

    // Next launch, with a different preset: the saved answer wins.
    let next = ToyManager(store: store)
    next.register(SpyA.self) { SpyA() }; next.register(SpyB.self) { SpyB() }
    next.bootstrap(firstRun: ToyPreset(name: "", enabledIDs: ["b"]))
    #expect(next.isEnabled(id: "a")); #expect(!next.isEnabled(id: "b"))
}

/// Before this change every toy was switched on at first launch and saved, so every existing
/// user has a saved state for all six ids. Those must come back exactly, whatever the preset.
@MainActor @Test func migrationKeepsExistingStatesExactly() {
    let saved: [String: Bool] = [
        "toy.always-on-top.enabled": true, "toy.per-app-audio.enabled": false,
        "toy.eject-helper.enabled": true, "toy.auto-clicker.enabled": false,
        "toy.touch-bar.enabled": true, "toy.clean-mode.enabled": false,
    ]
    let store = InMemoryStore(); store.bools = saved
    let mgr = ToyManager(store: store)
    final class AOT: SpyToy { override class var descriptor: ToyDescriptor { .spy("always-on-top") } }
    final class PAA: SpyToy { override class var descriptor: ToyDescriptor { .spy("per-app-audio", cost: .audio) } }
    final class EJ: SpyToy { override class var descriptor: ToyDescriptor { .spy("eject-helper") } }
    final class AC: SpyToy { override class var descriptor: ToyDescriptor { .spy("auto-clicker") } }
    final class TB: SpyToy { override class var descriptor: ToyDescriptor { .spy("touch-bar", cost: .periodic) } }
    final class CM: SpyToy { override class var descriptor: ToyDescriptor { .spy("clean-mode") } }
    mgr.register(AOT.self) { AOT() }; mgr.register(PAA.self) { PAA() }; mgr.register(EJ.self) { EJ() }
    mgr.register(AC.self) { AC() }; mgr.register(TB.self) { TB() }; mgr.register(CM.self) { CM() }
    var presetAsked = false
    func preset() -> ToyPreset {
        presetAsked = true
        return ToyPreset(name: "", enabledIDs: Set(mgr.descriptors.map(\.id)))
    }
    mgr.bootstrap(firstRun: preset())
    #expect(!presetAsked)              // every toy had a saved state
    #expect(store.bools == saved)      // nothing rewritten
    #expect(Set(mgr.liveToys.map { $0.metadata.id }) == ["always-on-top", "eject-helper", "touch-bar"])
}

@MainActor @Test func aToyAddedLaterGetsThePresetWithoutTouchingTheRest() {
    let store = InMemoryStore()
    store.setBool(false, forKey: "toy.a.enabled")   // an existing user switched `a` off
    let mgr = ToyManager(store: store)
    mgr.register(SpyA.self) { SpyA() }; mgr.register(SpyB.self) { SpyB() }   // `b` is new
    mgr.bootstrap(firstRun: ToyPreset(name: "", enabledIDs: ["a", "b"]))
    #expect(!mgr.isEnabled(id: "a"))
    #expect(mgr.isEnabled(id: "b"))
    #expect(store.bools == ["toy.a.enabled": false, "toy.b.enabled": true])
}

@Test func essentialsPresetIsIdleToysPlusExtras() {
    let descriptors = [SpyA.descriptor, SpyB.descriptor, SpyAudio.descriptor]
    #expect(ToyPreset.essentials(descriptors).enabledIDs == ["a"])
    #expect(ToyPreset.essentials(descriptors, plus: ["b"]).enabledIDs == ["a", "b"])
    #expect(ToyPreset.empty.enabledIDs.isEmpty)
}

// MARK: Shutdown, observers, leaks

@MainActor @Test func shutdownTearsDownWithoutSavingOff() {
    let keys = FakeHotkeys()
    let store = InMemoryStore()
    let mgr = ToyManager(store: store, hotkeys: keys)
    let k = Factory { SpyKeys() }
    mgr.register(SpyKeys.self, make: k.make); mgr.register(SpyA.self) { SpyA() }
    mgr.bootstrap(firstRun: ToyPreset(name: "", enabledIDs: ["keys", "a"]))
    mgr.shutdown()
    #expect(mgr.liveToys.isEmpty)
    #expect(k.made[0].deactivations == 1)
    #expect(keys.bound.isEmpty)
    #expect(store.bools == ["toy.keys.enabled": true, "toy.a.enabled": true])   // back next launch
}

@MainActor @Test func observersHearEachSwitch() {
    let mgr = ToyManager(store: InMemoryStore(), scheduler: ManualScheduler())
    mgr.register(SpyA.self) { SpyA() }; mgr.bootstrap()
    var heard: [String] = []
    var handle: CancelHandle? = mgr.observe { heard.append($0) }
    mgr.setEnabled(true, id: "a"); mgr.setEnabled(false, id: "a")
    #expect(heard == ["a", "a"])
    handle?.cancel(); handle = nil
    mgr.setEnabled(true, id: "a")
    #expect(heard.count == 2)
}

/// SwiftUI redraws a view when a property it read changes; Settings reads `isEnabled(id:)`.
@MainActor @Test func observationSeesASwitch() {
    let mgr = ToyManager(store: InMemoryStore(), scheduler: ManualScheduler())
    mgr.register(SpyA.self) { SpyA() }; mgr.bootstrap()
    final class Count: @unchecked Sendable { var value = 0 }   // onChange is @Sendable
    let changed = Count()
    withObservationTracking { _ = mgr.isEnabled(id: "a") } onChange: { changed.value += 1 }
    mgr.setEnabled(true, id: "a")
    #expect(changed.value == 1)
    withObservationTracking { _ = mgr.toy(id: "a") } onChange: { changed.value += 1 }
    mgr.setEnabled(false, id: "a")
    #expect(changed.value == 2)
}

@MainActor @Test func leakCheckReportsAnInstanceStillHeldAfterTeardown() {
    let clock = ManualScheduler()
    let mgr = ToyManager(store: InMemoryStore(), scheduler: clock)
    var leaked: [String] = []
    mgr.onLeak = { leaked.append($0) }
    mgr.register(SpyA.self) { SpyA() }; mgr.register(SpyB.self) { SpyB() }
    mgr.bootstrap(firstRun: ToyPreset(name: "", enabledIDs: ["a", "b"]))
    let holdsB = mgr.toy(SpyB.self)   // something outside keeps `b` alive
    mgr.setEnabled(false, id: "a"); mgr.setEnabled(false, id: "b")
    clock.advance(by: ToyManager.leakCheckDelay - 0.1)
    #expect(leaked.isEmpty)           // teardown gets time to settle
    clock.advance(by: 0.2)
    #expect(leaked == ["b"])
    _ = holdsB
}
