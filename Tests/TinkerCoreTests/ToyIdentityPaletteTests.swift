import Testing
@testable import TinkerCore

// The identity tiles in Settings' sidebar: white glyphs must stay readable on every colour, and
// toys listed next to each other must not be told apart only by a shade.

private let sidebarIDs = ["general", "permissions"]
    + MenuPlacement.listOrder(
        ["always-on-top", "per-app-audio", "sound-devices", "eject-helper", "screen-tools", "auto-clicker",
         "touch-bar", "clean-mode", "keep-awake", "quick-actions", "window-layout", "clipboard-history",
         "dictation", "quit-guard", "bluetooth-sleep", "system-monitor", "agent-usage", "displays"]
            .map { ToyDescriptor.spy($0) }).map(\.id)

@Test func everySidebarRowHasItsOwnColourAndTheGlyphIsReadableOnIt() {
    #expect(sidebarIDs.count == 20)
    for id in sidebarIDs {
        let color = ToyIdentityPalette.byID[id]
        #expect(color != nil, "\(id) has no colour")
        if let color { #expect(ToyIdentityPalette.contrastWithWhite(color) >= 3, "\(id) is too light for a white glyph") }
    }
    #expect(Set(ToyIdentityPalette.byID.keys) == Set(sidebarIDs))
}

@Test func toysNextToEachOtherInTheSidebarAreClearlyDifferentColours() {
    for (above, below) in zip(sidebarIDs, sidebarIDs.dropFirst()) {
        let gap = ToyIdentityPalette.distance(ToyIdentityPalette.rgb(forToyID: above), ToyIdentityPalette.rgb(forToyID: below))
        #expect(gap >= 10, "\(above) and \(below) are \(gap) apart")
    }
}

@Test func noTwoToysShareAColourExceptTheTwoGreys() {
    let ids = Array(ToyIdentityPalette.byID.keys).sorted()
    for (index, first) in ids.enumerated() {
        for second in ids[(index + 1)...] where Set([first, second]) != Set(["general", "touch-bar"]) {
            let gap = ToyIdentityPalette.distance(ToyIdentityPalette.rgb(forToyID: first), ToyIdentityPalette.rgb(forToyID: second))
            #expect(gap >= 4.5, "\(first) and \(second) are \(gap) apart")
        }
    }
}

@Test func anUnlistedToyGetsTheNeutralGrey() {
    #expect(ToyIdentityPalette.rgb(forToyID: "no-such-toy") == ToyIdentityPalette.fallback)
    #expect(ToyIdentityPalette.contrastWithWhite(ToyIdentityPalette.fallback) >= 3)
}
