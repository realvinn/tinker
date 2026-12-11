import Testing
@testable import TinkerCore

@Test func metadataEquatable() {
    let a = ToyMetadata(id: "x", name: "X", symbol: "pin", summary: "s")
    #expect(a == ToyMetadata(id: "x", name: "X", symbol: "pin", summary: "s"))
}

@Test func permissionCases() {
    #expect(Permission.allCases.count == 4)
    #expect(Permission.allCases.allSatisfy { !$0.title.isEmpty })
}

@Test func restCostLabels() {
    #expect(RestCost.allCases.map(\.label) == ["idle", "periodic", "audio"])
    #expect(RestCost.allCases.allSatisfy { !$0.explanation.isEmpty })
}

@Test func keyComboModifierSymbolsUseMenuOrder() {
    let all = KeyCombo(keyCode: 0x11, modifiers: [.command, .shift, .option, .control])
    #expect(all.modifierSymbols == "⌃⌥⇧⌘")
    #expect(KeyCombo(keyCode: 0x11, modifiers: [.option, .command]).modifierSymbols == "⌥⌘")
}

@Test func shortcutSpecDefaultsToUnbound() {
    #expect(ToyShortcutSpec(id: "t", title: "T").defaultKey == nil)
}

@Test func onlyPlainShortcutsCanBeRunByATap() {
    let key = KeyCombo(keyCode: 0x0C, modifiers: [.command])
    #expect(ToyShortcutSpec(id: "t", title: "T").isTappable)
    #expect(!ToyShortcutSpec(id: "h", title: "H", isHold: true).isTappable)
    #expect(!ToyShortcutSpec(id: "f", title: "F", defaultKey: key, isFixed: true).isTappable)
}

@Test func instanceFactsForwardToTheTypeDescriptor() {
    let keys = SpyKeys()
    #expect(keys.metadata == SpyKeys.descriptor.metadata)
    #expect(keys.shortcuts == SpyKeys.descriptor.shortcuts)
    #expect(keys.permissionRequirements.isEmpty)
}
