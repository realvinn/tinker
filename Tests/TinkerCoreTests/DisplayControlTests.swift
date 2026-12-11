import CoreGraphics
import Foundation
import Testing
@testable import TinkerCore

// MARK: Levels

@Test func levelFractionIsRawOverTheMonitorsOwnMaximum() {
    #expect(DDCLevel(raw: 50, maximum: 100).fraction == 0.5)
    #expect(DDCLevel(raw: 128, maximum: 255).fraction == 128.0 / 255)
    #expect(DDCLevel(raw: 0, maximum: 100).fraction == 0)
}

@Test func levelClampsRawToTheMaximumAndSurvivesAZeroMaximum() {
    #expect(DDCLevel(raw: 300, maximum: 100).raw == 100)
    let zero = DDCLevel(raw: 5, maximum: 0)
    #expect(zero.maximum == 1)
    #expect(zero.fraction.isFinite)
}

@Test func settingAFractionScalesToTheMaximumAndRounds() {
    let on255 = DDCLevel(raw: 0, maximum: 255)
    #expect(on255.setting(fraction: 0.5).raw == 128)   // 127.5 rounds to 128
    #expect(on255.setting(fraction: 1).raw == 255)
    #expect(on255.setting(fraction: 0).raw == 0)
    #expect(DDCLevel(raw: 0, maximum: 100).setting(fraction: 0.333).raw == 33)
}

@Test func settingAFractionClampsAndTreatsNaNAsZero() {
    let level = DDCLevel(raw: 40, maximum: 100)
    #expect(level.setting(fraction: 1.7).raw == 100)
    #expect(level.setting(fraction: -3).raw == 0)
    #expect(level.setting(fraction: .nan).raw == 0)
    #expect(level.setting(fraction: .infinity).raw == 100)
}

@Test func steppingMovesByAPercentOfTheScale() {
    let level = DDCLevel(raw: 50, maximum: 100)
    #expect(level.stepped(direction: 1, percent: 5).raw == 55)
    #expect(level.stepped(direction: -1, percent: 5).raw == 45)
    #expect(DDCLevel(raw: 100, maximum: 255).stepped(direction: 1, percent: 10).raw == 126)   // 25.5 rounds to 26
}

@Test func steppingAlwaysMovesAtLeastOneUnitOnACoarseScale() {
    let coarse = DDCLevel(raw: 3, maximum: 10)
    #expect(coarse.stepped(direction: 1, percent: 1).raw == 4)
    #expect(coarse.stepped(direction: -1, percent: 1).raw == 2)
}

@Test func steppingClampsAtBothEnds() {
    #expect(DDCLevel(raw: 98, maximum: 100).stepped(direction: 1, percent: 5).raw == 100)
    #expect(DDCLevel(raw: 2, maximum: 100).stepped(direction: -1, percent: 5).raw == 0)
    #expect(DDCLevel(raw: 100, maximum: 100).stepped(direction: 1, percent: 5).raw == 100)
}

@Test func steppingByNothingChangesNothing() {
    let level = DDCLevel(raw: 50, maximum: 100)
    #expect(level.stepped(direction: 0, percent: 5) == level)
}

@Test func movingByAFractionOfTheScaleScalesToTheMaximum() {
    // The Touch Bar steps in sixteenths.
    #expect(DDCLevel(raw: 50, maximum: 100).moved(by: 1.0 / 16).raw == 56)   // 6.25 rounds to 6
    #expect(DDCLevel(raw: 50, maximum: 100).moved(by: -1.0 / 16).raw == 44)
    #expect(DDCLevel(raw: 100, maximum: 255).moved(by: 1.0 / 16).raw == 116)   // 15.9 rounds to 16
}

@Test func movingByATinyFractionStillMovesOneUnit() {
    #expect(DDCLevel(raw: 5, maximum: 10).moved(by: 0.01).raw == 6)
    #expect(DDCLevel(raw: 5, maximum: 10).moved(by: -0.01).raw == 4)
}

@Test func movingIgnoresNothingNaNAndClampsAtTheEnds() {
    let level = DDCLevel(raw: 50, maximum: 100)
    #expect(level.moved(by: 0) == level)
    #expect(level.moved(by: .nan) == level)
    #expect(DDCLevel(raw: 97, maximum: 100).moved(by: 0.5).raw == 100)
    #expect(DDCLevel(raw: 3, maximum: 100).moved(by: -0.5).raw == 0)
}

@Test func movingByAnEnormousDeltaPinsAnEndInsteadOfTrapping() {
    let level = DDCLevel(raw: 50, maximum: 100)
    #expect(level.moved(by: 1e300).raw == 100)
    #expect(level.moved(by: -1e300).raw == 0)
    #expect(level.moved(by: .infinity) == level)
    #expect(DDCLevel(raw: 40, maximum: .max).moved(by: 1e300).raw == .max)
}

@Test func theGuessIsHalfwayAndMarkedAsAGuess() {
    #expect(DDCLevel.guess.fraction == 0.5)
    #expect(DDCLevel.guess.isEstimate)
    #expect(!DDCLevel(VCPValue(code: 0x10, current: 50, maximum: 100)).isEstimate)
    #expect(!DDCLevel.guess.moved(by: 0.1).isEstimate)   // the first change replaces the guess
}

// MARK: What a probe found

private func ok(_ code: VCPCode, _ current: UInt16, _ maximum: UInt16 = 100) -> Result<VCPValue, DDCError> {
    .success(VCPValue(code: code.rawValue, current: current, maximum: maximum))
}

@Test func aLiveMonitorWithBrightnessAndVolumeIsReadyForBoth() {
    let state = DisplayControlState.from(brightness: ok(.brightness, 70), volume: ok(.volume, 20), mute: ok(.mute, 2, 2))
    #expect(state.status == .ready(brightness: true, volume: true))
    #expect(state.brightness == DDCLevel(raw: 70, maximum: 100))
    #expect(state.volume == DDCLevel(raw: 20, maximum: 100))
    #expect(state.muted == false)
    #expect(state.status.isControllable)
}

@Test func muteValueOneMeansMuted() {
    let state = DisplayControlState.from(brightness: ok(.brightness, 70), volume: ok(.volume, 20), mute: ok(.mute, 1, 2))
    #expect(state.muted == true)
}

@Test func aMonitorWithoutVolumeIsBrightnessOnlyAndNeverMuted() {
    let state = DisplayControlState.from(brightness: ok(.brightness, 70), volume: .failure(.reply(.unsupported)),
                                         mute: ok(.mute, 1, 2))
    #expect(state.status == .ready(brightness: true, volume: false))
    #expect(state.volume == nil)
    #expect(state.muted == nil)
}

@Test func aLiveMonitorWithoutBrightnessButWithVolumeIsVolumeOnly() {
    let state = DisplayControlState.from(brightness: .failure(.reply(.unsupported)), volume: ok(.volume, 20))
    #expect(state.status == .ready(brightness: false, volume: true))
    #expect(state.brightness == nil)
}

@Test func aLiveMonitorWithNeitherHasNothingToControl() {
    let state = DisplayControlState.from(brightness: .failure(.reply(.unsupported)), volume: .failure(.reply(.unsupported)))
    #expect(state.status == .nothingToControl)
    #expect(!state.status.isControllable)
}

@Test func aMonitorThatRejectsWritesIsNotAnswering() {
    let state = DisplayControlState.from(brightness: .failure(.writeRejected))
    #expect(state.status == .notAnswering)
    #expect(state.brightness == nil)
    #expect(!state.status.isControllable)
}

@Test func aMonitorThatNeverRepliesStartsFromAGuess() {
    let state = DisplayControlState.from(brightness: .failure(.readFailed))
    #expect(state.status == .writeOnly)
    #expect(state.brightness == .guess)
    #expect(state.status.isControllable)
}

@Test func matchOutcomesBecomeStatesExceptForAService() {
    #expect(DisplayControlState.from(match: .service(0)) == nil)
    #expect(DisplayControlState.from(match: .builtIn)?.status == .builtIn)
    #expect(DisplayControlState.from(match: .noService)?.status == .noService)
    #expect(DisplayControlState.from(match: .ambiguous)?.status == .ambiguous)
}

@Test func statusTextSaysWhyPlainly() {
    #expect(DisplayStatus.noService.text.hasPrefix("No DDC over this connection"))
    // A monitor that never answers is told apart from a connection with no DDC service, but says
    // the same thing first and then the one thing the user can check.
    #expect(DisplayStatus.notAnswering.text.hasPrefix("No DDC over this connection"))
    #expect(DisplayStatus.notAnswering.text.contains("Check that DDC/CI is switched on in the monitor's own menu"))
    #expect(DisplayStatus.notAnswering.text != DisplayStatus.noService.text)
    #expect(DisplayStatus.ready(brightness: true, volume: true).text == "Brightness and volume over DDC.")
    #expect(DisplayStatus.ready(brightness: true, volume: false).text == "Brightness over DDC.")
    #expect(DisplayStatus.ready(brightness: false, volume: true).text == "Volume over DDC.")
    for status in [DisplayStatus.checking, .builtIn, .noService, .ambiguous, .notAnswering, .writeOnly, .nothingToControl] {
        #expect(!status.text.isEmpty)
    }
}

@Test func theMenuNotesOnlyMonitorsItCannotDrive() {
    #expect(DisplayStatus.noService.menuNote == "No DDC")
    #expect(DisplayStatus.notAnswering.menuNote == "No DDC: check DDC/CI on the monitor")
    #expect(DisplayStatus.notAnswering.brightnessRefusal == DisplayStatus.notAnswering.menuNote)
    #expect(DisplayStatus.ambiguous.menuNote != nil)
    #expect(DisplayStatus.nothingToControl.menuNote != nil)
    for status in [DisplayStatus.checking, .builtIn, .writeOnly, .ready(brightness: true, volume: false)] {
        #expect(status.menuNote == nil)
    }
}

@Test func everyStatusHasAReasonForARefusedBrightnessShortcut() {
    let all: [DisplayStatus] = [.checking, .builtIn, .noService, .ambiguous, .notAnswering, .writeOnly,
                                .nothingToControl, .ready(brightness: false, volume: true)]
    for status in all { #expect(!status.brightnessRefusal.isEmpty) }
    #expect(DisplayStatus.ready(brightness: false, volume: true).brightnessRefusal == "No brightness control over DDC")
}

// MARK: Coalescing

/// Runs queued work only when told, like a serial queue that is busy with something else.
private final class HeldQueue {
    var work: [() -> Void] = []
    func enqueue(_ block: @escaping () -> Void) { work.append(block) }
    func runAll() {
        while !work.isEmpty { work.removeFirst()() }
    }
}

@Test func aBurstOfValuesWritesOnlyTheNewest() {
    let queue = HeldQueue()
    var written: [Int] = []
    let writer = CoalescedWriter<Int>(enqueue: queue.enqueue) { written.append($0) }
    for value in 1...50 { writer.submit(value) }
    #expect(queue.work.count == 1)   // one drain queued, however many values arrived
    queue.runAll()
    #expect(written == [50])
}

@Test func aValueSubmittedWhileWritingIsWrittenNextAndNothingElse() {
    let queue = HeldQueue()
    var written: [Int] = []
    var writer: CoalescedWriter<Int>!
    writer = CoalescedWriter<Int>(enqueue: queue.enqueue) { value in
        written.append(value)
        if value == 1 { for v in 2...9 { writer.submit(v) } }   // the slider moves during the first write
    }
    writer.submit(1)
    queue.runAll()
    #expect(written == [1, 9])
}

@Test func theWriterIsReusableAfterItDrains() {
    let queue = HeldQueue()
    var written: [Int] = []
    let writer = CoalescedWriter<Int>(enqueue: queue.enqueue) { written.append($0) }
    writer.submit(1); queue.runAll()
    writer.submit(2); writer.submit(3); queue.runAll()
    #expect(written == [1, 3])
}

@Test func cancellingDropsAValueNotYetWritten() {
    let queue = HeldQueue()
    var written: [Int] = []
    let writer = CoalescedWriter<Int>(enqueue: queue.enqueue) { written.append($0) }
    writer.submit(7)
    writer.cancel()
    queue.runAll()
    #expect(written.isEmpty)
    writer.submit(8); queue.runAll()   // and a later value still goes
    #expect(written == [8])
}

@Test func coalescingHoldsUpOnRealThreads() async {
    let queue = DispatchQueue(label: "test.ddc")
    let lock = NSLock()
    var written: [Int] = []
    let writer = CoalescedWriter<Int>(enqueue: { queue.async(execute: $0) }) { value in
        lock.lock(); written.append(value); lock.unlock()
        Thread.sleep(forTimeInterval: 0.002)
    }
    await withTaskGroup(of: Void.self) { group in
        for t in 0..<4 { group.addTask { for i in 0..<100 { writer.submit(t * 1000 + i) } } }
    }
    queue.sync {}
    lock.lock(); defer { lock.unlock() }
    #expect(written.count >= 1)
    #expect(written.count < 400)   // overtaken values were dropped
    #expect(Set(written).count == written.count)
}

// MARK: Which display

private let frames = [
    DisplayFrame(id: 1, frame: CGRect(x: 0, y: 0, width: 1600, height: 1000)),
    DisplayFrame(id: 2, frame: CGRect(x: 1600, y: 0, width: 1920, height: 1080)),
]

@Test func theDisplayUnderThePointerHoldsItsPoint() {
    #expect(DisplayTargeting.display(under: CGPoint(x: 100, y: 100), in: frames) == 1)
    #expect(DisplayTargeting.display(under: CGPoint(x: 2000, y: 500), in: frames) == 2)
}

@Test func aPointerInTheGapGoesToTheNearestDisplay() {
    #expect(DisplayTargeting.display(under: CGPoint(x: 1700, y: 1050), in: frames) == 2)
    #expect(DisplayTargeting.display(under: CGPoint(x: 1500, y: 1050), in: frames) == 1)
}

@Test func noDisplaysMeansNoTarget() {
    #expect(DisplayTargeting.display(under: .zero, in: []) == nil)
    #expect(DisplayTargeting.controllable(under: .zero, in: [], controllable: [2]) == nil)
}

@Test func aCommandForThePointerDrivesOnlyAControllableDisplay() {
    #expect(DisplayTargeting.controllable(under: CGPoint(x: 2000, y: 500), in: frames, controllable: [2]) == 2)
    #expect(DisplayTargeting.controllable(under: CGPoint(x: 100, y: 100), in: frames, controllable: [2]) == nil)   // the built-in panel
    #expect(DisplayTargeting.controllable(under: CGPoint(x: 2000, y: 500), in: frames, controllable: []) == nil)   // no DDC there
}

@Test func theTouchBarTargetDefaultsToTheBuiltInPanelAndStaysThereWhateverTheKeyboardIsOver() {
    #expect(TouchBarBrightnessTarget.builtIn.externalDisplay(controllableUnderPointer: 2) == nil)
    #expect(TouchBarBrightnessTarget.builtIn.externalDisplay(controllableUnderPointer: nil) == nil)
}

@Test func theTouchBarFollowsThePointerOntoAControllableExternalDisplayOnly() {
    #expect(TouchBarBrightnessTarget.underPointer.externalDisplay(controllableUnderPointer: 2) == 2)
    #expect(TouchBarBrightnessTarget.underPointer.externalDisplay(controllableUnderPointer: nil) == nil)
}

// MARK: Settings

@Test func settingsDefaultToFivePercentAndTheBuiltInPanel() {
    let settings = DisplaysSettingsStore(store: InMemoryStore()).load()
    #expect(settings == DisplaysSettings(stepPercent: 5, touchBarTarget: .builtIn))
}

@Test func settingsRoundTripAndLiveUnderDisplaysKeys() {
    let memory = InMemoryStore()
    let store = DisplaysSettingsStore(store: memory)
    store.save(DisplaysSettings(stepPercent: 10, touchBarTarget: .underPointer))
    #expect(store.load() == DisplaysSettings(stepPercent: 10, touchBarTarget: .underPointer))
    #expect(memory.float(forKey: "displays.stepPercent") == 10)
    #expect(memory.string(forKey: "displays.touchBarTarget") == "underPointer")
}

@Test func settingsClampTheStepAndIgnoreAnUnknownTarget() {
    let memory = InMemoryStore()
    memory.setFloat(500, forKey: "displays.stepPercent")
    memory.setString("somewhere", forKey: "displays.touchBarTarget")
    let loaded = DisplaysSettingsStore(store: memory).load()
    #expect(loaded.stepPercent == DisplaysSettings.stepRange.upperBound)
    #expect(loaded.touchBarTarget == .builtIn)
    memory.setFloat(-4, forKey: "displays.stepPercent")
    #expect(DisplaysSettingsStore(store: memory).load().stepPercent == DisplaysSettings.stepRange.lowerBound)
    memory.setFloat(.nan, forKey: "displays.stepPercent")
    #expect(DisplaysSettingsStore(store: memory).load().stepPercent == DisplaysSettings.defaultStep)
    // Out of Int's range: clamped, not a crash.
    memory.setFloat(3e38, forKey: "displays.stepPercent")
    #expect(DisplaysSettingsStore(store: memory).load().stepPercent == DisplaysSettings.stepRange.upperBound)
    memory.setFloat(-3e38, forKey: "displays.stepPercent")
    #expect(DisplaysSettingsStore(store: memory).load().stepPercent == DisplaysSettings.stepRange.lowerBound)
}

// MARK: HUD

@Test func brightnessHUDNamesTheMonitor() {
    let hud = DisplayHUD.brightness(level: 0.4, displayName: "Desk monitor")
    #expect(hud.title == "Brightness")
    #expect(hud.subtitle == "Desk monitor")
    #expect(hud.level == 0.4)
    #expect(hud.symbol == "sun.max.fill")
    #expect(DisplayHUD.brightness(level: 0, displayName: "x").symbol == "sun.min.fill")
    #expect(DisplayHUD.brightness(level: 9, displayName: "x").level == 1)
}

@Test func volumeHUDShowsMuteAndSpeakerWavesByThirds() {
    #expect(DisplayHUD.volume(level: 0.5, muted: true, displayName: "M").subtitle == "M · Muted")
    #expect(DisplayHUD.volume(level: 0.5, muted: true, displayName: "M").level == 0)
    #expect(DisplayHUD.volume(level: 0.2, muted: false, displayName: "M").symbol == "speaker.wave.1.fill")
    #expect(DisplayHUD.volume(level: 0.5, muted: false, displayName: "M").symbol == "speaker.wave.2.fill")
    #expect(DisplayHUD.volume(level: 0.9, muted: false, displayName: "M").symbol == "speaker.wave.3.fill")
    #expect(DisplayHUD.volume(level: 0, muted: false, displayName: "M").symbol == "speaker.fill")
}

@Test func unreachableAndNotControllableHUDsSayWhyWithoutABar() {
    let down = DisplayHUD.unreachable(displayName: "Desk monitor")
    #expect(down.title == "Can't Reach Desk monitor")
    #expect(down.level == nil)
    let refused = DisplayHUD.notControllable(displayName: "Dock", reason: DisplayStatus.noService.brightnessRefusal)
    #expect(refused.title == "Dock")
    #expect(refused.subtitle == "No DDC over this connection")
    #expect(refused.level == nil)
}
