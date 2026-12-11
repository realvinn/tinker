import Testing
@testable import TinkerCore

// Rebindable shortcuts: key names, the saved form, resolution, and the manager's re-claiming and
// conflict rules. `SpyKeys` (Fakes.swift) declares keys/toggle = ⌥⌘T and keys/unbound = none.

private let optCmdK = KeyCombo(keyCode: 0x28, modifiers: [.option, .command])
private let ctrlOptG = KeyCombo(keyCode: 0x05, modifiers: [.control, .option])

/// A second toy with a default key, for conflicts across toys.
private final class SpyMore: SpyToy {
    override class var descriptor: ToyDescriptor {
        .spy("more", shortcuts: [ToyShortcutSpec(id: "go", title: "Go", defaultKey: ctrlOptG)])
    }
}

private let toggle = ShortcutRef(toyId: "keys", shortcutId: "toggle")
private let unbound = ShortcutRef(toyId: "keys", shortcutId: "unbound")
private let go = ShortcutRef(toyId: "more", shortcutId: "go")

@MainActor private func manager(_ store: InMemoryStore = InMemoryStore(), keys: FakeHotkeys = FakeHotkeys(),
                                on: Set<String> = []) -> ToyManager {
    let mgr = ToyManager(store: store, hotkeys: keys, scheduler: ManualScheduler())
    mgr.register(SpyKeys.self) { SpyKeys() }
    mgr.register(SpyMore.self) { SpyMore() }
    mgr.bootstrap(firstRun: ToyPreset(name: "", enabledIDs: on))
    return mgr
}

// MARK: Names and storage

@Test func keyNamesFollowMenus() {
    #expect(optCmdK.displayString == "⌥⌘K")
    #expect(KeyCombo(keyCode: 0x60, modifiers: []).displayString == "F5")
    #expect(KeyCombo(keyCode: 0x7B, modifiers: [.control]).displayString == "⌃←")
    #expect(KeyCombo(keyCode: 0x31, modifiers: [.option]).keyName == "Space")
    #expect(KeyCombo(keyCode: 0x53, modifiers: []).keyName == "Keypad 1")
    #expect(KeyCombo(keyCode: 0x6E, modifiers: []).keyName == "Key 110")   // contextual-menu key
    #expect(KeyCombo.layoutIndependentName(forKeyCode: 0x28) == nil)       // K depends on the layout
    #expect(KeyCombo.ansiCharacter(forKeyCode: 0x28) == "K")
}

@Test func onlyModifiedKeysOrFunctionKeysAreUsable() {
    #expect(optCmdK.isUsableAsGlobalHotkey)
    #expect(KeyCombo(keyCode: 0x28, modifiers: [.control]).isUsableAsGlobalHotkey)
    #expect(!KeyCombo(keyCode: 0x28, modifiers: []).isUsableAsGlobalHotkey)          // bare K
    #expect(!KeyCombo(keyCode: 0x28, modifiers: [.shift]).isUsableAsGlobalHotkey)    // ⇧K is typing
    #expect(KeyCombo(keyCode: 0x60, modifiers: []).isUsableAsGlobalHotkey)           // F5
    #expect(KeyCombo(keyCode: 0x5A, modifiers: [.shift]).isUsableAsGlobalHotkey)     // ⇧F20
    #expect(!KeyCombo(keyCode: 0x37, modifiers: [.command]).isUsableAsGlobalHotkey)  // ⌘ itself
}

@Test func storageStringRoundTripsEveryModifierSet() {
    #expect(optCmdK.storageString == "option+command+40")
    #expect(KeyCombo(keyCode: 0x60, modifiers: []).storageString == "96")
    for raw in UInt8(0)..<16 {
        let combo = KeyCombo(keyCode: 0x11, modifiers: KeyCombo.Modifiers(rawValue: raw))
        #expect(KeyCombo(storageString: combo.storageString) == combo)
    }
    #expect(KeyCombo(storageString: "control+option+shift+command+126")
            == KeyCombo(keyCode: 126, modifiers: [.control, .option, .shift, .command]))
}

@Test func storageStringRejectsAnythingElse() {
    for bad in ["", "none", "option", "option+", "+40", "command+option+40", "option+option+40",
                "hyper+40", "option+K", "option+65536", "option+-1", "option+٤٠", " option+40"] {
        #expect(KeyCombo(storageString: bad) == nil, "\(bad)")
    }
}

@Test func overrideStorageAndResolution() {
    #expect(ShortcutOverride(storageString: "none") == .unbound)
    #expect(ShortcutOverride(storageString: "option+command+40") == .key(optCmdK))
    #expect(ShortcutOverride(storageString: "garbage") == nil)
    #expect(ShortcutOverride.unbound.storageString == "none")
    #expect(ShortcutOverride.key(optCmdK).storageString == "option+command+40")

    #expect(ShortcutOverride.resolve(nil, default: ctrlOptG) == ctrlOptG)
    #expect(ShortcutOverride.resolve(.unbound, default: ctrlOptG) == nil)
    #expect(ShortcutOverride.resolve(.key(optCmdK), default: ctrlOptG) == optCmdK)
    #expect(ShortcutOverride.resolve(nil, default: nil) == nil)

    // Choosing what the toy would give anyway saves nothing.
    #expect(ShortcutOverride.storing(ctrlOptG, default: ctrlOptG) == nil)
    #expect(ShortcutOverride.storing(nil, default: nil) == nil)
    #expect(ShortcutOverride.storing(nil, default: ctrlOptG) == .unbound)
    #expect(ShortcutOverride.storing(optCmdK, default: ctrlOptG) == .key(optCmdK))
}

@Test func refIdsAndKeys() {
    #expect(toggle.globalId == "keys/toggle")
    #expect(toggle.storageKey == "toy.keys.shortcut.toggle")
}

// MARK: Resolution in the manager

@MainActor @Test func savedChoicesResolveOverDefaults() {
    let store = InMemoryStore()
    store.strings = ["toy.keys.shortcut.toggle": "option+command+40", "toy.more.shortcut.go": "none"]
    let mgr = manager(store)
    #expect(mgr.binding(for: toggle) == optCmdK)
    #expect(mgr.binding(for: go) == nil)
    #expect(mgr.binding(for: unbound) == nil)
    #expect(mgr.isCustomized(toggle)); #expect(mgr.isCustomized(go)); #expect(!mgr.isCustomized(unbound))
    #expect(mgr.binding(for: ShortcutRef(toyId: "keys", shortcutId: "nope")) == nil)
}

@MainActor @Test func anUnreadableSavedValueFallsBackToTheDefault() {
    let store = InMemoryStore()
    store.strings = ["toy.keys.shortcut.toggle": "⌥⌘K"]
    let mgr = manager(store)
    #expect(mgr.binding(for: toggle) == SpyKeys.toggleKey)
    #expect(!mgr.isCustomized(toggle))
}

@MainActor @Test func enablingClaimsTheSavedChoice() {
    let store = InMemoryStore()
    store.strings = ["toy.keys.shortcut.toggle": "option+command+40", "toy.more.shortcut.go": "none"]
    let keys = FakeHotkeys()
    _ = manager(store, keys: keys, on: ["keys", "more"])
    #expect(keys.bound == ["keys/toggle": optCmdK])   // more/go is saved as unbound
}

// MARK: Changes while on

@MainActor @Test func aNewBindingReRegistersWhileOn() {
    let keys = FakeHotkeys()
    let store = InMemoryStore()
    let mgr = manager(store, keys: keys, on: ["keys"])
    #expect(mgr.setBinding(optCmdK, for: toggle) == nil)
    #expect(keys.bound == ["keys/toggle": optCmdK])
    #expect(keys.log == ["+keys/toggle", "+keys/toggle"])   // register replaces the old binding
    #expect(store.strings["toy.keys.shortcut.toggle"] == "option+command+40")
}

@MainActor @Test func clearingUnregistersAndSavesNone() {
    let keys = FakeHotkeys()
    let store = InMemoryStore()
    let mgr = manager(store, keys: keys, on: ["keys"])
    #expect(mgr.setBinding(nil, for: toggle) == nil)
    #expect(keys.bound.isEmpty)
    #expect(store.strings["toy.keys.shortcut.toggle"] == "none")
    #expect(mgr.binding(for: toggle) == nil)
    mgr.setEnabled(false, id: "keys")
    #expect(keys.log == ["+keys/toggle", "-keys/toggle"])   // nothing left to release
}

@MainActor @Test func resetTakesTheDefaultAgainAndForgetsTheChoice() {
    let keys = FakeHotkeys()
    let store = InMemoryStore()
    let mgr = manager(store, keys: keys, on: ["keys"])
    mgr.setBinding(optCmdK, for: toggle)
    #expect(mgr.resetBinding(for: toggle) == nil)
    #expect(keys.bound == ["keys/toggle": SpyKeys.toggleKey])
    #expect(store.strings["toy.keys.shortcut.toggle"] == nil)
    #expect(!mgr.isCustomized(toggle))
}

@MainActor @Test func choosingTheDefaultSavesNothing() {
    let store = InMemoryStore()
    let mgr = manager(store)
    mgr.setBinding(optCmdK, for: toggle)
    mgr.setBinding(SpyKeys.toggleKey, for: toggle)
    #expect(store.strings["toy.keys.shortcut.toggle"] == nil)
    #expect(!mgr.isCustomized(toggle))
}

@MainActor @Test func aChangeWhileOffIsClaimedOnEnable() {
    let keys = FakeHotkeys()
    let mgr = manager(keys: keys)
    mgr.setBinding(optCmdK, for: toggle)
    #expect(keys.log.isEmpty)                       // off: nothing claimed
    mgr.setEnabled(true, id: "keys")
    #expect(keys.bound == ["keys/toggle": optCmdK])
}

@MainActor @Test func bindingADeclaredButKeylessShortcutClaimsIt() {
    let keys = FakeHotkeys()
    let mgr = manager(keys: keys, on: ["keys"])
    #expect(mgr.setBinding(optCmdK, for: unbound) == nil)
    #expect(keys.bound == ["keys/toggle": SpyKeys.toggleKey, "keys/unbound": optCmdK])
    mgr.setEnabled(false, id: "keys")
    #expect(keys.bound.isEmpty)
}

@MainActor @Test func aRefusedReRegisterLeavesNothingBound() {
    let keys = FakeHotkeys()
    let mgr = manager(keys: keys, on: ["keys"])
    keys.refused = ["keys/toggle"]
    mgr.setBinding(optCmdK, for: toggle)
    #expect(keys.bound.isEmpty)
    #expect(keys.log == ["+keys/toggle", "+keys/toggle", "-keys/toggle"])
}

@MainActor @Test func observersHearBindingChanges() {
    let mgr = manager()
    var heard: [ShortcutRef] = []
    let handle = mgr.observeShortcuts { heard.append($0) }
    mgr.setBinding(optCmdK, for: toggle)
    mgr.resetBinding(for: toggle)
    mgr.setBinding(KeyCombo(keyCode: 0x28, modifiers: []), for: toggle)   // refused: no call
    #expect(heard == [toggle, toggle])
    handle.cancel()
    mgr.setBinding(nil, for: toggle)
    #expect(heard.count == 2)
}

// MARK: Refusals

@MainActor @Test func aKeyAnotherShortcutHasIsRefusedEvenWhileThatToyIsOff() {
    let keys = FakeHotkeys()
    let store = InMemoryStore()
    let mgr = manager(store, keys: keys, on: ["keys"])        // `more` is off
    #expect(mgr.setBinding(ctrlOptG, for: toggle) == .taken(ctrlOptG, by: go))
    #expect(mgr.binding(for: toggle) == SpyKeys.toggleKey)   // unchanged
    #expect(store.strings.isEmpty)
    #expect(keys.log == ["+keys/toggle"])
    // Its own current key is not a conflict.
    #expect(mgr.setBinding(SpyKeys.toggleKey, for: toggle) == nil)
    #expect(mgr.owner(of: ctrlOptG) == go)
    #expect(mgr.owner(of: ctrlOptG, excluding: go) == nil)
}

@MainActor @Test func aKeyWithoutCommandOptionOrControlIsRefused() {
    let mgr = manager()
    let shiftK = KeyCombo(keyCode: 0x28, modifiers: [.shift])
    #expect(mgr.setBinding(shiftK, for: toggle) == .needsModifier(shiftK))
    #expect(mgr.setBinding(KeyCombo(keyCode: 0x60, modifiers: []), for: toggle) == nil)   // F5 is fine
}

@MainActor @Test func unknownShortcutsAreRefused() {
    let mgr = manager()
    let nope = ShortcutRef(toyId: "keys", shortcutId: "nope")
    #expect(mgr.setBinding(optCmdK, for: nope) == .unknownShortcut(nope))
    #expect(mgr.resetBinding(for: nope) == .unknownShortcut(nope))
}

@MainActor @Test func resetIsRefusedWhenTheDefaultWasTaken() {
    let mgr = manager()
    mgr.setBinding(optCmdK, for: toggle)            // keys/toggle leaves ⌥⌘T …
    mgr.setBinding(SpyKeys.toggleKey, for: go)      // … and more/go takes it
    #expect(mgr.resetBinding(for: toggle) == .taken(SpyKeys.toggleKey, by: go))
    #expect(mgr.binding(for: toggle) == optCmdK)
}

@MainActor @Test func duplicateSavedValuesAreReportedAsConflicts() {
    let store = InMemoryStore()
    store.strings = ["toy.more.shortcut.go": SpyKeys.toggleKey.storageString]
    let keys = FakeHotkeys()
    let mgr = manager(store, keys: keys)
    #expect(mgr.conflict(for: toggle) == go)
    #expect(mgr.conflict(for: go) == toggle)
    #expect(mgr.conflict(for: unbound) == nil)
    mgr.resetBinding(for: go)
    #expect(mgr.conflict(for: toggle) == nil)
}

// MARK: Suspension (the recorder)

@MainActor @Test func suspendingReleasesEveryKeyUntilResumed() {
    let keys = FakeHotkeys()
    let mgr = manager(keys: keys, on: ["keys", "more"])
    #expect(keys.bound.count == 2)
    let outer = mgr.suspendHotkeys()
    let inner = mgr.suspendHotkeys()
    #expect(mgr.areHotkeysSuspended)
    #expect(keys.bound.isEmpty)
    mgr.setBinding(optCmdK, for: toggle)       // saved, not claimed yet
    #expect(keys.bound.isEmpty)
    inner.cancel()
    #expect(keys.bound.isEmpty)                // still one open handle
    outer.cancel()
    #expect(!mgr.areHotkeysSuspended)
    #expect(keys.bound == ["keys/toggle": optCmdK, "more/go": ctrlOptG])
    outer.cancel()                             // idempotent: no double resume
    #expect(!mgr.areHotkeysSuspended)
}

@MainActor @Test func toysSwitchedWhileSuspendedSettleOnResume() {
    let keys = FakeHotkeys()
    let mgr = manager(keys: keys, on: ["keys"])
    var handle: CancelHandle? = mgr.suspendHotkeys()
    mgr.setEnabled(true, id: "more")           // on, but its key waits
    mgr.setEnabled(false, id: "keys")          // off: nothing was claimed to release
    #expect(keys.bound.isEmpty)
    handle = nil                               // dropping the handle resumes too
    #expect(handle == nil)
    #expect(keys.bound == ["more/go": ctrlOptG])
}
