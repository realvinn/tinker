import Testing
@testable import TinkerCore

// MARK: QuickActionsAction

@Test func exactlyTheThreeTogglesReportIsToggle() {
    let toggles = QuickActionsAction.allCases.filter(\.isToggle)
    #expect(Set(toggles) == [.darkMode, .hideDesktopIcons, .showHiddenFiles])
}

@Test func everyActionHasNonEmptyMenuShortcutAndSettingsText() {
    for action in QuickActionsAction.allCases {
        #expect(!action.menuTitle.isEmpty, "\(action)")
        #expect(!action.shortcutTitle.isEmpty, "\(action)")
        #expect(!action.settingsDescription.isEmpty, "\(action)")
        #expect(!action.symbol.isEmpty, "\(action)")
    }
}

@Test func onlyEmptyTrashMenuTitleCarriesAnEllipsis() {
    let withEllipsis = QuickActionsAction.allCases.filter { $0.menuTitle.hasSuffix("…") }
    #expect(withEllipsis == [.emptyTrash])
}

@Test func shortcutTitlesNeverPrintAKey() {
    // A toy's own text must never show the binding itself (that's Settings' and the menu's job):
    // no shortcut title should look like a key combo.
    for action in QuickActionsAction.allCases {
        #expect(!action.shortcutTitle.contains("⌘"), "\(action)")
        #expect(!action.shortcutTitle.contains("⌥"), "\(action)")
    }
}

// MARK: QuickActionsToggleState

@Test func toggleStateReflectsEachFieldForItsOwnAction() {
    let state = QuickActionsToggleState(isDarkMode: true, hidesDesktopIcons: false, showsHiddenFiles: true)
    #expect(state.isOn(.darkMode))
    #expect(!state.isOn(.hideDesktopIcons))
    #expect(state.isOn(.showHiddenFiles))
}

@Test func toggleStateIsAlwaysOffForOneShotActions() {
    let state = QuickActionsToggleState(isDarkMode: true, hidesDesktopIcons: true, showsHiddenFiles: true)
    for action in QuickActionsAction.allCases where !action.isToggle {
        #expect(!state.isOn(action), "\(action)")
    }
}

// MARK: QuickActionsText — Clean Link on Clipboard

@Test func linkCleanedHUDSaysAlreadyCleanAtZero() {
    let hud = QuickActionsText.HUD.linkCleaned(removedCount: 0)
    #expect(hud.title == "Link Already Clean")
    #expect(hud.subtitle == nil)
}

@Test func linkCleanedHUDPluralisesTheCount() {
    #expect(QuickActionsText.HUD.linkCleaned(removedCount: 1).subtitle == "Removed 1 tracker")
    #expect(QuickActionsText.HUD.linkCleaned(removedCount: 3).subtitle == "Removed 3 trackers")
}

// MARK: QuickActionsText — Empty Trash

@Test func emptyTrashPromptPluralisesTheCount() {
    #expect(QuickActionsText.emptyTrashPrompt(itemCount: 1).title == "Permanently erase 1 item?")
    #expect(QuickActionsText.emptyTrashPrompt(itemCount: 5).title == "Permanently erase 5 items?")
}

@Test func trashEmptiedHUDPluralisesTheCount() {
    #expect(QuickActionsText.HUD.trashEmptied(itemCount: 1).subtitle == "1 item removed")
    #expect(QuickActionsText.HUD.trashEmptied(itemCount: 5).subtitle == "5 items removed")
}

@Test func trashAlreadyEmptyHUDHasNoSubtitle() {
    #expect(QuickActionsText.HUD.trashAlreadyEmpty().title == "Nothing to Empty")
    #expect(QuickActionsText.HUD.trashAlreadyEmpty().subtitle == nil)
}

// MARK: QuickActionsText — missing permissions

@Test func automationNeededNamesTheActionInASubtitleShortEnoughForOneHUDLine() {
    let hud = QuickActionsText.HUD.automationNeeded(for: "switch appearance")
    #expect(hud.title == "Needs Automation")
    #expect(hud.subtitle == "Allow Tinker to switch appearance")
    #expect(hud.subtitle!.count <= 40)
}

@Test func accessibilityNeededNamesTheActionInASubtitleShortEnoughForOneHUDLine() {
    let hud = QuickActionsText.HUD.accessibilityNeeded(for: "paste as plain text")
    #expect(hud.title == "Needs Accessibility")
    #expect(hud.subtitle == "Allow Tinker to paste as plain text")
    #expect(hud.subtitle!.count <= 40)
}
