import Testing
@testable import TinkerCore

private func descriptor(_ id: String, _ name: String, _ permissions: [Permission]) -> ToyDescriptor {
    ToyDescriptor(metadata: ToyMetadata(id: id, name: name, symbol: "circle", summary: ""),
                  restCost: .idle, permissionRequirements: permissions)
}

private let descriptors = [
    descriptor("always-on-top", "Always On Top", [.accessibility, .screenRecording]),
    descriptor("per-app-audio", "Per-App Audio", [.audioCapture]),
    descriptor("eject-helper", "Eject Helper", []),
    descriptor("auto-clicker", "Auto Clicker", [.accessibility]),
    descriptor("touch-bar", "Touch Bar", [.accessibility]),
]

private let on: Set<String> = ["always-on-top", "per-app-audio", "touch-bar"]

@Test func usesListTheDeclaringToysInSidebarOrderWithTheirSwitch() {
    let accessibility = PermissionsOverview.uses(of: .accessibility, in: descriptors, isOn: on.contains)
    #expect(accessibility.map(\.name) == ["Always On Top", "Auto Clicker", "Touch Bar"])
    #expect(accessibility.map(\.isOn) == [true, false, true])
    #expect(PermissionsOverview.uses(of: .audioCapture, in: descriptors, isOn: on.contains)
        == [PermissionUse(toyID: "per-app-audio", name: "Per-App Audio", isOn: true)])
}

@Test func extraUsersJoinInSidebarOrderWithoutRepeats() {
    let audio = PermissionsOverview.uses(of: .audioCapture, also: ["touch-bar", "per-app-audio"],
                                         in: descriptors, isOn: on.contains)
    #expect(audio.map(\.name) == ["Per-App Audio", "Touch Bar"])
}

@Test func automationUsesComeFromToyIDsAndSkipUnknownOnes() {
    let uses = PermissionsOverview.uses(ofToys: ["touch-bar", "gone"], in: descriptors, isOn: on.contains)
    #expect(uses == [PermissionUse(toyID: "touch-bar", name: "Touch Bar", isOn: true)])
}

@Test func onlyARefusalBlocksToysThatAreOn() {
    let uses = PermissionsOverview.uses(of: .accessibility, in: descriptors, isOn: on.contains)
    #expect(PermissionsOverview.blocked(uses, status: .notAllowed).map(\.name) == ["Always On Top", "Touch Bar"])
    #expect(PermissionsOverview.blocked(uses, status: .notAsked).isEmpty)
    #expect(PermissionsOverview.blocked(uses, status: .allowed).isEmpty)
    #expect(PermissionsOverview.blocked(uses, status: .checking).isEmpty)
}

@Test func usedBySummaryMarksToysThatAreOff() {
    let uses = PermissionsOverview.uses(of: .accessibility, in: descriptors, isOn: on.contains)
    #expect(PermissionsOverview.usedBySummary(uses) == "Always On Top, Auto Clicker (off) and Touch Bar")
    #expect(PermissionsOverview.usedBySummary(Array(uses.prefix(2))) == "Always On Top and Auto Clicker (off)")
    #expect(PermissionsOverview.usedBySummary(Array(uses.prefix(1))) == "Always On Top")
    #expect(PermissionsOverview.usedBySummary([]) == "")
}

@Test func audioCaptureAccessMapsToAStatus() {
    #expect(PermissionStatus(AudioCaptureAccess.granted) == .allowed)
    #expect(PermissionStatus(AudioCaptureAccess.denied) == .notAllowed)
    #expect(PermissionStatus(AudioCaptureAccess.unknown) == .notAsked)
}

@Test func automationResultCodesMapToAStatus() {
    #expect(AutomationStatus(determineResult: 0) == .allowed)
    #expect(AutomationStatus(determineResult: -1743) == .denied)
    #expect(AutomationStatus(determineResult: -1744) == .notAsked)
    #expect(AutomationStatus(determineResult: -600) == .notRunning)
    #expect(AutomationStatus(determineResult: -50) == .unknown(-50))
}

// MARK: The HUD's wording for a missing permission

@Test func everyToySaysAMissingPermissionTheSameWay() {
    // Window Layout's and Quick Actions' notices are the same two lines but for the action.
    let windows = PermissionNotice.accessibilityNeeded(for: "arrange windows")
    #expect(windows == PermissionNotice(symbol: "accessibility", title: "Needs Accessibility",
                                        subtitle: "Allow Tinker to arrange windows"))
    #expect(windows.subtitle.count <= 40)   // one HUD line
    let quick = QuickActionsText.HUD.accessibilityNeeded(for: "arrange windows")
    #expect(quick == QuickActionsText.HUD(symbol: windows.symbol, title: windows.title, subtitle: windows.subtitle))
    let capture = PermissionNotice.screenRecordingNeeded(for: "read the screen")
    #expect(capture.title == "Needs Screen Recording")
    #expect(capture.subtitle == "Allow Tinker to read the screen")
    let automation = PermissionNotice.automationNeeded(for: "empty the Trash")
    #expect(QuickActionsText.HUD.automationNeeded(for: "empty the Trash").title == automation.title)
    #expect(automation.subtitle == "Allow Tinker to empty the Trash")
}

@Test func copiedInsteadOfPastedReadsTheSameFromClipboardHistoryAndDictation() {
    let notice = PermissionNotice.copiedInstead
    #expect(notice.title == "Copied" && notice.subtitle == "Press ⌘V to paste")
    #expect(ClipboardText.copiedNeedsPaste == ClipboardText.HUD(symbol: notice.symbol, title: notice.title,
                                                                 subtitle: notice.subtitle))
}
