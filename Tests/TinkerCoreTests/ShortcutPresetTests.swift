import Observation
import Testing
@testable import TinkerCore

// "Use Recommended Shortcuts": one implementation for every toy's Settings page.

/// Three shortcuts with no default key, as a new toy declares them.
private final class SpyTiles: SpyToy {
    override class var descriptor: ToyDescriptor {
        .spy("tiles", shortcuts: [ToyShortcutSpec(id: "left", title: "Left half"),
                                  ToyShortcutSpec(id: "right", title: "Right half"),
                                  ToyShortcutSpec(id: "max", title: "Maximise")])
    }
}

/// Another toy, whose shortcut gets in the way.
private final class SpyOther: SpyToy {
    override class var descriptor: ToyDescriptor {
        ToyDescriptor(metadata: ToyMetadata(id: "other", name: "Other Toy", symbol: "gear", summary: ""),
                      restCost: .idle, shortcuts: [ToyShortcutSpec(id: "go", title: "Go")])
    }
}

private let ctrlOpt: KeyCombo.Modifiers = [.control, .option]
private let leftKey = KeyCombo(keyCode: 0x7B, modifiers: ctrlOpt)
private let rightKey = KeyCombo(keyCode: 0x7C, modifiers: ctrlOpt)
private let maxKey = KeyCombo(keyCode: 0x24, modifiers: ctrlOpt)
private let preset = ShortcutPreset(toyId: "tiles", entries: [
    ShortcutPreset.Entry(shortcutId: "left", key: leftKey),
    ShortcutPreset.Entry(shortcutId: "right", key: rightKey),
    ShortcutPreset.Entry(shortcutId: "max", key: maxKey),
])

private func ref(_ id: String, toy: String = "tiles") -> ShortcutRef { ShortcutRef(toyId: toy, shortcutId: id) }

@MainActor private func makeManager(hotkeys: FakeHotkeys? = nil) -> ToyManager {
    let manager = ToyManager(store: InMemoryStore(), hotkeys: hotkeys)
    manager.register(SpyTiles.self) { SpyTiles() }
    manager.register(SpyOther.self) { SpyOther() }
    return manager
}

@MainActor @Test func aPresetBindsEveryShortcutAndThenHasNothingLeftToDo() {
    let manager = makeManager()
    #expect(!preset.isApplied(in: manager))
    let outcome = preset.apply(to: manager)
    #expect(outcome == ShortcutPreset.Outcome(bound: 3, refused: []))
    #expect(!outcome.hasConflicts)
    #expect(manager.binding(for: ref("left")) == leftKey)
    #expect(manager.binding(for: ref("right")) == rightKey)
    #expect(manager.binding(for: ref("max")) == maxKey)
    #expect(preset.isApplied(in: manager))
    #expect(preset.report(outcome, in: manager) == "Set 3 shortcuts.")
    // Again: nothing changes, and it still counts every shortcut as set.
    #expect(preset.apply(to: manager) == outcome)
}

@MainActor @Test func aPresetWorksWhileTheToyIsOffAndClaimsItsKeysWhileItIsOn() {
    // Off: the choices are saved, nothing is claimed.
    let offKeys = FakeHotkeys()
    let off = makeManager(hotkeys: offKeys)
    off.bootstrap()
    preset.apply(to: off)
    #expect(offKeys.bound.isEmpty)
    #expect(preset.isApplied(in: off))
    // On: each key is claimed at once.
    let onKeys = FakeHotkeys()
    let on = makeManager(hotkeys: onKeys)
    on.bootstrap(firstRun: ToyPreset(name: "", enabledIDs: ["tiles"]))
    preset.apply(to: on)
    #expect(onKeys.bound == ["tiles/left": leftKey, "tiles/right": rightKey, "tiles/max": maxKey])
}

@MainActor @Test func aKeyAnotherToyHasIsLeftAloneAndNamed() {
    let manager = makeManager()
    #expect(manager.setBinding(rightKey, for: ref("go", toy: "other")) == nil)
    let outcome = preset.apply(to: manager)
    #expect(outcome.bound == 2)
    #expect(outcome.refused == [ShortcutPreset.Refused(entry: preset.entries[1],
                                                       refusal: .taken(rightKey, by: ref("go", toy: "other")))])
    #expect(outcome.hasConflicts)
    // The other toy keeps its key; the rest of the preset is set.
    #expect(manager.binding(for: ref("go", toy: "other")) == rightKey)
    #expect(manager.binding(for: ref("right")) == nil)
    #expect(manager.binding(for: ref("left")) == leftKey)
    #expect(manager.binding(for: ref("max")) == maxKey)
    #expect(!preset.isApplied(in: manager))
    #expect(preset.report(outcome, in: manager)
            == "Set 2 shortcuts. Left alone: Right half (⌃⌥→ is the shortcut for Other Toy › Go). Clear the key there, or record your own below.")
    // The app prints keys with the keyboard layout's own labels.
    #expect(preset.report(outcome, in: manager, label: { _ in "KEY" }).contains("(KEY is the shortcut for Other Toy › Go)"))
}

@MainActor @Test func keysTheToysOwnShortcutsHoldAreShuffledNotRefused() {
    // Someone bound Maximise to the key the preset wants for Left half, and Left half to the
    // one it wants for Right half: applied in order, each would refuse the next.
    let manager = makeManager()
    #expect(manager.setBinding(leftKey, for: ref("max")) == nil)
    #expect(manager.setBinding(rightKey, for: ref("left")) == nil)
    let outcome = preset.apply(to: manager)
    #expect(outcome == ShortcutPreset.Outcome(bound: 3, refused: []))
    #expect(preset.isApplied(in: manager))
}

@MainActor @Test func aKeyOfTheToysOwnThatThePresetDoesNotWantIsKept() {
    // Maximise is not in this preset: a preset for part of a toy leaves the rest of its keys.
    let partial = ShortcutPreset(toyId: "tiles", entries: [ShortcutPreset.Entry(shortcutId: "left", key: leftKey)])
    let manager = makeManager()
    let own = KeyCombo(keyCode: 0x08, modifiers: ctrlOpt)
    #expect(manager.setBinding(own, for: ref("max")) == nil)
    #expect(partial.apply(to: manager).bound == 1)
    #expect(manager.binding(for: ref("max")) == own)
    // And one the preset wants, held by a shortcut of this toy outside the preset, is named
    // without the toy's name in front.
    #expect(manager.setBinding(nil, for: ref("left")) == nil)
    #expect(manager.setBinding(leftKey, for: ref("max")) == nil)
    let outcome = partial.apply(to: manager)
    #expect(outcome.bound == 0)
    #expect(partial.report(outcome, in: manager)
            == "Set no shortcuts. Left alone: Left half (⌃⌥← is the shortcut for Maximise). Clear the key there, or record your own below.")
}

@MainActor @Test func aKeyThatCannotBeAHotkeyOrAnUnknownShortcutIsReported() {
    let manager = makeManager()
    let bare = KeyCombo(keyCode: 0x00, modifiers: [])
    let odd = ShortcutPreset(toyId: "tiles", entries: [
        ShortcutPreset.Entry(shortcutId: "left", key: bare),
        ShortcutPreset.Entry(shortcutId: "gone", key: maxKey),
        ShortcutPreset.Entry(shortcutId: "max", key: maxKey),
    ])
    let outcome = odd.apply(to: manager)
    #expect(outcome.bound == 1)
    #expect(outcome.refused.map(\.refusal) == [.needsModifier(bare), .unknownShortcut(ref("gone"))])
    let report = odd.report(outcome, in: manager)
    #expect(report.hasPrefix("Set 1 shortcut. Left alone: Left half (A needs ⌘, ⌥ or ⌃); gone (not a shortcut of this toy)."))
}

/// Settings disables the button while the preset is already applied, from a read made in a
/// SwiftUI body. That only follows later rebinds if the read is observable.
@MainActor @Test func whetherAPresetIsAppliedIsObservable() {
    final class Flag: @unchecked Sendable { var fired = false }
    let manager = makeManager()

    let onApply = Flag()
    withObservationTracking { _ = preset.isApplied(in: manager) } onChange: { onApply.fired = true }
    preset.apply(to: manager)
    #expect(onApply.fired, "applying the preset redraws the button")

    // A key cleared in the Shortcuts section, outside the button's own code.
    let onClear = Flag()
    withObservationTracking { _ = preset.isApplied(in: manager) } onChange: { onClear.fired = true }
    #expect(manager.setBinding(nil, for: ref("max")) == nil)
    #expect(onClear.fired, "clearing one of its keys elsewhere enables the button again")
    #expect(!preset.isApplied(in: manager))

    // Only bindings: a view that reads which toys are on is not redrawn by a rebind.
    let unrelated = Flag()
    withObservationTracking { _ = manager.isEnabled(id: "tiles") } onChange: { unrelated.fired = true }
    #expect(manager.setBinding(maxKey, for: ref("max")) == nil)
    #expect(!unrelated.fired, "a rebind does not redraw views that only read which toys are on")
}

@Test func theShippedPresetsNameShortcutsTheirToysDeclare() {
    // Dictation and Clipboard History's ids are constants shared with their descriptors; Window
    // Layout's are the layouts' raw values. A preset entry for an undeclared id would be refused.
    #expect(DictationShortcuts.recommended.map(\.shortcutId) == [DictationShortcuts.toggle, DictationShortcuts.hold])
    #expect(ClipboardShortcuts.recommended.map(\.shortcutId) == [ClipboardShortcuts.showID])
    #expect(WindowLayoutPreset.recommended.count == WindowLayoutAction.allCases.count)
    // No two presets want the same key: applying all three leaves nothing refused.
    let all = DictationShortcuts.recommended + ClipboardShortcuts.recommended + WindowLayoutPreset.recommended
    #expect(Set(all.map(\.key)).count == all.count)
    #expect(all.allSatisfy { $0.key.isUsableAsGlobalHotkey })
}
