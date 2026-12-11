import Testing
@testable import TinkerCore

// The status menu's plan: group order, the id-to-group bridge table, which sections and status
// rows appear, and how a shortcut becomes a native key equivalent.

@Test func menuGroupsRunDailyThingsFirstAndTinkerLast() {
    #expect(MenuGroup.allCases == [.sound, .screen, .windows, .text, .power, .system, .actions, .tinker])
    #expect(MenuGroup.sound.order < MenuGroup.actions.order)
    #expect(MenuGroup.allCases.compactMap(\.title) ==
            ["Sound", "Screen", "Windows", "Text", "Power", "System", "Actions"])
    #expect(MenuGroup.tinker.title == nil)
}

/// The ids `AppDelegate.registerToys` registers, in its order: all eighteen toys.
private let registeredToyIDs = [
    "always-on-top", "per-app-audio", "sound-devices", "eject-helper", "screen-tools",
    "auto-clicker", "touch-bar", "clean-mode", "keep-awake", "quick-actions",
    "window-layout", "clipboard-history", "dictation", "quit-guard", "bluetooth-sleep",
    "system-monitor", "agent-usage", "displays",
]

@Test func menuPlacementListsEveryRegisteredToyInItsGroup() {
    let expected: [String: MenuGroup] = [
        "sound-devices": .sound, "per-app-audio": .sound,
        "screen-tools": .screen, "displays": .screen,
        "always-on-top": .windows, "window-layout": .windows, "quit-guard": .windows,
        "clipboard-history": .text, "dictation": .text,
        "keep-awake": .power, "clean-mode": .power, "bluetooth-sleep": .power,
        "system-monitor": .system, "agent-usage": .system,
        "eject-helper": .actions, "auto-clicker": .actions, "quick-actions": .actions,
        "touch-bar": .tinker,
    ]
    // Every registered toy has a row here, so a toy added without a group (which would silently
    // land in Actions) fails this list rather than going unnoticed.
    #expect(Set(expected.keys) == Set(registeredToyIDs))
    for (id, group) in expected { #expect(MenuPlacement.group(forToyID: id) == group, "\(id)") }
}

/// Every toy list (Settings' sidebar, General, the menu's Toys switches) shows the registered
/// toys grouped as the menu groups them, in registration order within a group.
@Test func toyListsFollowTheMenusGroupsAndKeepRegistrationOrderWithinOne() {
    let listed = MenuPlacement.listOrder(registeredToyIDs.map { ToyDescriptor.spy($0) }).map(\.id)
    #expect(listed == ["per-app-audio", "sound-devices",                        // Sound
                       "screen-tools", "displays",                              // Screen
                       "always-on-top", "window-layout", "quit-guard",          // Windows
                       "clipboard-history", "dictation",                        // Text
                       "clean-mode", "keep-awake", "bluetooth-sleep",           // Power
                       "system-monitor", "agent-usage",                         // System
                       "eject-helper", "auto-clicker", "quick-actions",         // Actions
                       "touch-bar"])                                            // Tinker's own
    #expect(Set(listed) == Set(registeredToyIDs))
    // A toy nobody listed sits with the one-off commands, before Tinker's own tools.
    let withStranger = MenuPlacement.listOrder(["touch-bar", "no-such-toy", "sound-devices"].map { ToyDescriptor.spy($0) })
    #expect(withStranger.map(\.id) == ["sound-devices", "no-such-toy", "touch-bar"])
    #expect(MenuPlacement.listOrder([]).isEmpty)
}

@Test func menuPlacementFallsBackToActions() {
    #expect(MenuPlacement.group(forToyID: "no-such-toy") == .actions)
}

@Test func menuSectionsAppearOnlyWithRowsAndInGroupOrder() {
    let sections = MenuPlan.sections([
        MenuContribution(toyID: "q", group: .actions, rows: ["quick"]),
        MenuContribution(toyID: "k", group: .power, rows: ["awake"]),
        MenuContribution(toyID: "empty", group: .screen, rows: []),
        MenuContribution(toyID: "s", group: .sound, rows: ["out", "in"]),
    ])
    #expect(sections.map(\.group) == [.sound, .power, .actions])
    #expect(sections[0].rows == ["out", "in"])
    #expect(MenuPlan.sections([MenuContribution<String>]()).isEmpty)
}

@Test func menuRowsInAGroupFollowRankThenRegistrationOrder() {
    let sections = MenuPlan.sections([
        MenuContribution(toyID: "mixer", group: .sound, rank: 1, rows: ["Open Mixer"]),
        MenuContribution(toyID: "devices", group: .sound, rank: 0, rows: ["Output", "Input"]),
        MenuContribution(toyID: "third", group: .sound, rank: 1, rows: ["Third"]),
    ])
    #expect(sections.count == 1)
    #expect(sections[0].rows == ["Output", "Input", "Open Mixer", "Third"])
}

@Test func menuTinkerGroupSortsAfterEverything() {
    let sections = MenuPlan.sections([
        MenuContribution(toyID: "tb", group: .tinker, rows: ["Edit Touch Bar…"]),
        MenuContribution(toyID: "a", group: .actions, rows: ["x"]),
    ])
    #expect(sections.map(\.group) == [.actions, .tinker])
}

@Test func menuStatusRowsOrderByRankThenRegistration() {
    let rows = MenuPlan.statusOrder([
        MenuStatusContribution(toyID: "clicker", rank: 2, status: "clicking"),
        MenuStatusContribution(toyID: "awake", rank: 0, status: "awake"),
        MenuStatusContribution(toyID: "mics", rank: 0, status: "muted"),
    ])
    #expect(rows == ["awake", "muted", "clicking"])
    #expect(MenuPlan.statusOrder([MenuStatusContribution<String>]()).isEmpty)
}

@Test func menuWindowTitlesAreCutInTheMiddle() {
    #expect(MenuPlan.windowTitle(appName: "Safari", title: "Inbox") == "Safari — Inbox")
    #expect(MenuPlan.windowTitle(appName: "", title: "Inbox") == "Inbox")
    #expect(MenuPlan.windowTitle(appName: "Safari", title: "") == "Safari")
    let long = MenuPlan.windowTitle(appName: "Safari", title: String(repeating: "x", count: 200))
    #expect(long.count == 48)
    #expect(long.hasPrefix("Safari — ") && long.contains("…"))
    #expect(MenuPlan.truncated("short", limit: 48) == "short")
    #expect(MenuPlan.truncated("abcdefghij", limit: 5) == "ab…ij")
}

@Test func menuKeyEquivalentUsesTheLayoutCharacterLowercased() {
    let combo = KeyCombo(keyCode: 0x06, modifiers: [.option, .command])   // Z on ANSI
    let key = MenuKeyEquivalent.make(for: combo, layoutCharacter: "Z")
    #expect(key == MenuKeyEquivalent(key: "z", modifiers: [.option, .command]))
    // A layout that moves the letter: the character follows the layout, not the key position.
    #expect(MenuKeyEquivalent.make(for: combo, layoutCharacter: "Y")?.key == "y")
    // Layout unknown: the ANSI name.
    #expect(MenuKeyEquivalent.make(for: combo, layoutCharacter: nil)?.key == "z")
}

@Test func menuKeyEquivalentKeepsShiftOutOfTheCharacter() {
    let combo = KeyCombo(keyCode: 0x28, modifiers: [.shift, .command])
    let key = MenuKeyEquivalent.make(for: combo, layoutCharacter: "K")
    #expect(key?.key == "k")
    #expect(key?.modifiers == [.shift, .command])
}

@Test func menuKeyEquivalentMapsArrowsFunctionKeysAndWhitespace() {
    func key(_ code: UInt16, _ mods: KeyCombo.Modifiers = [.command]) -> String? {
        MenuKeyEquivalent.make(for: KeyCombo(keyCode: code, modifiers: mods), layoutCharacter: nil)?.key
    }
    #expect(key(0x7E) == "\u{F700}")   // up
    #expect(key(0x7D) == "\u{F701}")
    #expect(key(0x7B) == "\u{F702}")
    #expect(key(0x7C) == "\u{F703}")
    #expect(key(0x7A, []) == "\u{F704}")   // F1
    #expect(key(0x6F, []) == "\u{F70F}")   // F12
    #expect(key(0x5A, []) == "\u{F717}")   // F20
    #expect(key(0x24) == "\r")
    #expect(key(0x31) == " ")
    #expect(key(0x35) == "\u{1B}")
    #expect(key(0x75) == "\u{F728}")
}

@Test func menuKeyEquivalentSkipsKeysAMenuCannotShow() {
    // Volume Up (media) and the keypad plus have no character a menu could print.
    #expect(MenuKeyEquivalent.make(for: KeyCombo(keyCode: 0x48, modifiers: [.command]), layoutCharacter: nil) == nil)
    #expect(MenuKeyEquivalent.make(for: KeyCombo(keyCode: 0x45, modifiers: [.command]), layoutCharacter: nil) == nil)
}
