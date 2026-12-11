import Foundation
import Testing
@testable import TinkerCore

// Bluetooth Sleep's policy against a fake switch: nothing here touches a real controller.

/// A Bluetooth controller that records what it was asked and answers reads from `state`, at once
/// or (with `holdReads`) only when the test says.
private final class FakePower: BluetoothPowerControlling {
    var state: BluetoothPowerState = .on
    var holdReads = false
    var setIgnored = false          // a switch that does not take, as when blued refuses
    private(set) var held: [(BluetoothPowerState) -> Void] = []
    private(set) var sets: [Bool] = []
    private(set) var waitedSets: [Bool] = []

    func readPower(_ completion: @escaping (BluetoothPowerState) -> Void) {
        if holdReads { held.append(completion) } else { completion(state) }
    }
    func setPower(on: Bool) {
        sets.append(on)
        if !setIgnored { state = on ? .on : .off }
    }
    func setPowerAndWait(on: Bool) {
        waitedSets.append(on)
        if !setIgnored { state = on ? .on : .off }
    }
    /// Answers every held read with what the state is now.
    func answerHeldReads() {
        let reads = held
        held = []
        for read in reads { read(state) }
    }
}

private struct Rig {
    let power = FakePower()
    let store = InMemoryStore()
    let scheduler = ManualScheduler()
    let memory: BluetoothSleepMemory
    let controller: BluetoothSleepController
    let box = SettingsBox()

    final class SettingsBox {
        var settings = BluetoothSleepSettings()
        var context = BluetoothSleepContext(onBattery: true, lidClosed: true)
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
    }

    init(_ state: BluetoothPowerState = .on, existingStore: InMemoryStore? = nil) {
        let store = existingStore ?? self.store
        memory = BluetoothSleepMemory(store: store)
        let power = self.power, box = self.box
        power.state = state
        controller = BluetoothSleepController(power: power, memory: memory, scheduler: scheduler,
                                              settings: { box.settings }, context: { box.context },
                                              now: { box.clock })
    }
}

// MARK: The plain cycle

@Test func switchesOffAtSleepAndBackOnAtWake() {
    let rig = Rig()
    rig.controller.willSleep()
    #expect(rig.power.sets == [false])
    #expect(rig.memory.heldOff)
    rig.controller.didWake(displaysAwake: true)
    #expect(rig.power.sets == [false, true])
    #expect(rig.power.state == .on)
    rig.scheduler.advance(by: BluetoothSleepController.verifyDelay)
    #expect(!rig.memory.heldOff)   // seen back on
}

@Test func bluetoothTheUserHadOffIsLeftOff() {
    let rig = Rig(.off)
    rig.controller.willSleep()
    #expect(rig.power.sets.isEmpty)
    #expect(!rig.memory.heldOff)
    rig.controller.didWake(displaysAwake: true)
    #expect(rig.power.sets.isEmpty)   // nothing of ours to undo
}

@Test func unavailableBluetoothMeansTheToyDoesNothing() {
    let rig = Rig(.unavailable)
    rig.controller.willSleep()
    rig.controller.didWake(displaysAwake: true)
    #expect(rig.power.sets.isEmpty)
    #expect(!rig.memory.heldOff)
}

@Test func theMarkerIsWrittenBeforeTheSwitchOff() {
    // A crash between the two must still restore: the marker may never lag the switch.
    final class Spy: BluetoothPowerControlling {
        let memory: BluetoothSleepMemory
        var markerWhenSwitched: Bool?
        init(_ memory: BluetoothSleepMemory) { self.memory = memory }
        func readPower(_ completion: @escaping (BluetoothPowerState) -> Void) { completion(.on) }
        func setPower(on: Bool) { markerWhenSwitched = memory.heldOff }
        func setPowerAndWait(on: Bool) {}
    }
    let memory = BluetoothSleepMemory(store: InMemoryStore())
    let spy = Spy(memory)
    let controller = BluetoothSleepController(power: spy, memory: memory, scheduler: ManualScheduler(),
                                              settings: { BluetoothSleepSettings() },
                                              context: { BluetoothSleepContext(onBattery: true, lidClosed: true) })
    controller.willSleep()
    #expect(spy.markerWhenSwitched == true)
}

// MARK: Repeated notifications and dark wakes

@Test func repeatedSleepNotificationsSwitchOnce() {
    let rig = Rig()
    rig.controller.willSleep()
    rig.controller.willSleep()
    rig.controller.willSleep()
    #expect(rig.power.sets == [false])
}

@Test func aDarkWakeDoesNotCycleBluetooth() {
    let rig = Rig()
    rig.controller.willSleep()                       // night: off
    for _ in 0..<3 {                                 // Power Nap stirs the Mac three times
        rig.controller.didWake(displaysAwake: false)
        rig.controller.willSleep()
    }
    #expect(rig.power.sets == [false])               // never switched on, never off again
    #expect(rig.memory.heldOff)
    rig.controller.didWake(displaysAwake: false)
    rig.controller.screensDidWake()                  // the user opens the lid
    #expect(rig.power.sets == [false, true])
}

@Test func aFullWakeAfterDarkWakesRestoresOnce() {
    let rig = Rig()
    rig.controller.willSleep()
    rig.controller.didWake(displaysAwake: false)
    rig.controller.screensDidWake()
    rig.controller.didWake(displaysAwake: true)      // both notifications can arrive
    #expect(rig.power.sets == [false, true])
}

@Test func aDarkWakeThatNeverReportedItsOwnWakeStillSleepsQuietly() {
    let rig = Rig()
    rig.controller.willSleep()
    rig.controller.willSleep()                       // the dark wake's sleep, no didWake in between
    rig.controller.screensDidWake()                  // then the real wake
    #expect(rig.power.sets == [false, true])
}

@Test func aWakeThenAnotherSleepSwitchesAgain() {
    let rig = Rig()
    rig.controller.willSleep()
    rig.controller.didWake(displaysAwake: true)
    rig.scheduler.advance(by: 5)
    rig.controller.willSleep()
    #expect(rig.power.sets == [false, true, false])
}

@Test func aSleepWhileTheMarkerStandsAndBluetoothIsBackOnSwitchesItOffAgain() {
    let rig = Rig()
    rig.controller.willSleep()
    rig.controller.didWake(displaysAwake: false)     // marker stands
    rig.power.state = .on                            // someone switched it on meanwhile
    rig.controller.willSleep()
    #expect(rig.power.sets == [false, false])
}

// MARK: Options

@Test func onlyOnBatteryLeavesBluetoothAloneOnTheAdapter() {
    let rig = Rig()
    rig.box.settings.onlyOnBattery = true
    rig.box.context.onBattery = false
    rig.controller.willSleep()
    #expect(rig.power.sets.isEmpty)
    #expect(!rig.memory.heldOff)
    rig.controller.didWake(displaysAwake: true)
    rig.box.context.onBattery = true
    rig.controller.willSleep()
    #expect(rig.power.sets == [false])
}

@Test func onlyWithTheLidClosedLeavesMenuSleepAlone() {
    let rig = Rig()
    rig.box.settings.onlyWithLidClosed = true
    rig.box.context.lidClosed = false
    rig.controller.willSleep()
    #expect(rig.power.sets.isEmpty)
    rig.controller.didWake(displaysAwake: true)
    rig.box.context.lidClosed = true
    rig.controller.willSleep()
    #expect(rig.power.sets == [false])
}

@Test func bothOptionsMustHold() {
    let rig = Rig()
    rig.box.settings = BluetoothSleepSettings(onlyOnBattery: true, onlyWithLidClosed: true)
    rig.box.context = BluetoothSleepContext(onBattery: true, lidClosed: false)
    rig.controller.willSleep()
    #expect(rig.power.sets.isEmpty)
}

@Test func theDelayWaitsThenSwitchesOff() {
    let rig = Rig()
    rig.box.settings.delaySeconds = 3
    rig.controller.willSleep()
    #expect(rig.power.sets.isEmpty)
    rig.scheduler.advance(by: 2.9)
    #expect(rig.power.sets.isEmpty)
    rig.scheduler.advance(by: 0.2)
    #expect(rig.power.sets == [false])
}

@Test func aWakeInsideTheDelayCancelsTheSwitchOff() {
    let rig = Rig()
    rig.box.settings.delaySeconds = 3
    rig.controller.willSleep()
    rig.scheduler.advance(by: 1)
    rig.controller.didWake(displaysAwake: true)      // a quick lid close and open
    rig.scheduler.advance(by: 10)
    #expect(rig.power.sets.isEmpty)
    #expect(!rig.memory.heldOff)
}

@Test func theDelayReadsTheStateWhenItEndsNotWhenSleepBegan() {
    let rig = Rig()
    rig.box.settings.delaySeconds = 3
    rig.controller.willSleep()
    rig.power.state = .off                           // the user switched it off in the meantime
    rig.scheduler.advance(by: 3)
    #expect(rig.power.sets.isEmpty)
    #expect(!rig.memory.heldOff)
}

@Test func settingsAreReadAtEachSleepSoAChangeApplies() {
    let rig = Rig()
    rig.box.settings.onlyOnBattery = true
    rig.box.context.onBattery = false
    rig.controller.willSleep()
    rig.controller.didWake(displaysAwake: true)
    rig.box.settings.onlyOnBattery = false
    rig.controller.willSleep()
    #expect(rig.power.sets == [false])
}

// MARK: Stale answers

@Test func aReadAnsweredAfterTheMacWokeIsDropped() {
    let rig = Rig()
    rig.power.holdReads = true
    rig.controller.willSleep()                       // read pending
    rig.controller.didWake(displaysAwake: true)      // the Mac woke before it answered
    rig.power.answerHeldReads()
    #expect(rig.power.sets.isEmpty)
    #expect(!rig.memory.heldOff)
}

@Test func aRestoreReadAnsweredAfterTheMacSleptAgainIsDropped() {
    let rig = Rig()
    rig.controller.willSleep()                       // off, marker set
    rig.power.holdReads = true
    rig.controller.didWake(displaysAwake: true)      // restore read pending
    rig.controller.willSleep()                       // asleep again before it answered
    rig.power.answerHeldReads()
    #expect(rig.power.sets == [false])               // no switch-on mid-sleep
}

// MARK: Only if Tinker switched it off

@Test func aWakeWithNoMarkerNeverSwitchesBluetoothOn() {
    let rig = Rig(.off)
    rig.controller.didWake(displaysAwake: true)
    rig.controller.screensDidWake()
    #expect(rig.power.sets.isEmpty)
}

@Test func aRelaunchAfterACrashAcrossASleepRestoresBluetooth() {
    let first = Rig()
    first.controller.willSleep()                     // Tinker switches it off, then crashes
    #expect(first.power.state == .off)
    let second = Rig(.off, existingStore: first.store)   // relaunch: same saved marker
    second.controller.start()
    #expect(second.power.sets == [true])
}

@Test func aMarkerWhoseBluetoothIsAlreadyOnIsJustCleared() {
    let store = InMemoryStore()
    BluetoothSleepMemory(store: store).heldOff = true
    let rig = Rig(.on, existingStore: store)
    rig.controller.start()
    #expect(rig.power.sets.isEmpty)
    #expect(!rig.memory.heldOff)
}

@Test func aRestoreThatDidNotTakeKeepsTheMarkerAndTriesAtTheNextWake() {
    let rig = Rig()
    rig.controller.willSleep()
    rig.power.setIgnored = true                      // blued refuses the switch-on
    rig.controller.didWake(displaysAwake: true)
    rig.scheduler.advance(by: 5)
    #expect(rig.memory.heldOff)
    rig.power.setIgnored = false
    rig.controller.screensDidWake()
    #expect(rig.power.state == .on)
}

@Test func aRestoreWithNoAnswerKeepsTheMarker() {
    let store = InMemoryStore()
    BluetoothSleepMemory(store: store).heldOff = true
    let rig = Rig(.unavailable, existingStore: store)
    rig.controller.start()
    #expect(rig.memory.heldOff)
    #expect(rig.power.sets.isEmpty)
}

// MARK: Stopping

@Test func switchingTheToyOffRestoresBluetoothThatTinkerHoldsOff() {
    let rig = Rig()
    rig.controller.willSleep()
    rig.controller.didWake(displaysAwake: false)     // awake, marker standing
    rig.controller.stop()
    #expect(rig.power.waitedSets == [true])
    #expect(!rig.memory.heldOff)
}

@Test func stoppingWithNothingHeldDoesNothing() {
    let rig = Rig()
    rig.controller.stop()
    #expect(rig.power.waitedSets.isEmpty)
    #expect(rig.power.sets.isEmpty)
}

@Test func stoppingCancelsAPendingSwitchOff() {
    let rig = Rig()
    rig.box.settings.delaySeconds = 5
    rig.controller.willSleep()
    rig.controller.stop()
    rig.scheduler.advance(by: 10)
    #expect(rig.power.sets.isEmpty)
    #expect(rig.scheduler.pendingCount == 0)
}

@Test func nothingStaysScheduledWhileIdle() {
    let rig = Rig()
    rig.controller.willSleep()
    rig.controller.didWake(displaysAwake: true)
    rig.scheduler.advance(by: 10)
    #expect(rig.scheduler.pendingCount == 0)
}

// MARK: Memory, settings and words

@Test func memoryRoundTripsDatesAndTheMarker() {
    let store = InMemoryStore()
    let memory = BluetoothSleepMemory(store: store)
    #expect(!memory.heldOff)
    #expect(memory.lastOff == nil && memory.lastOn == nil)
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    memory.recordOff(at: t); memory.recordOn(at: t.addingTimeInterval(3600)); memory.heldOff = true
    let again = BluetoothSleepMemory(store: store)
    #expect(again.heldOff)
    #expect(again.lastOff == t)
    #expect(again.lastOn == t.addingTimeInterval(3600))
}

@Test func actionsAreRecordedWithTheirTime() {
    let rig = Rig()
    rig.box.clock = Date(timeIntervalSince1970: 1_800_000_000)
    rig.controller.willSleep()
    rig.box.clock = Date(timeIntervalSince1970: 1_800_030_000)
    rig.controller.didWake(displaysAwake: true)
    #expect(rig.memory.lastOff == Date(timeIntervalSince1970: 1_800_000_000))
    #expect(rig.memory.lastOn == Date(timeIntervalSince1970: 1_800_030_000))
}

@Test func settingsDefaultToAlwaysAndRoundTrip() {
    let store = InMemoryStore()
    #expect(BluetoothSleepSettingsStore(store: store).load() == BluetoothSleepSettings())
    let chosen = BluetoothSleepSettings(onlyOnBattery: true, onlyWithLidClosed: true, delaySeconds: 4)
    BluetoothSleepSettingsStore(store: store).save(chosen)
    #expect(BluetoothSleepSettingsStore(store: store).load() == chosen)
}

@Test func theDelayStaysInRange() {
    #expect(BluetoothSleepSettings(delaySeconds: -3).delaySeconds == 0)
    #expect(BluetoothSleepSettings(delaySeconds: 600).delaySeconds == 10)
    #expect(BluetoothSleepSettings(delaySeconds: .nan).delaySeconds == 0)
}

@Test func lastActionTextSaysWhatHappenedAndWhatIsPending() {
    let off = Date(timeIntervalSince1970: 100), on = Date(timeIntervalSince1970: 200)
    func describe(_ d: Date) -> String { "t\(Int(d.timeIntervalSince1970))" }
    #expect(BluetoothSleepText.lastAction(off: nil, on: nil, describe: describe) == "Hasn't switched Bluetooth yet.")
    #expect(BluetoothSleepText.lastAction(off: off, on: nil, describe: describe) == "Switched off t100.")
    #expect(BluetoothSleepText.lastAction(off: nil, on: on, describe: describe) == "Switched back on t200.")
    #expect(BluetoothSleepText.lastAction(off: off, on: on, describe: describe) == "Switched off t100 and back on t200.")
    #expect(BluetoothSleepText.lastAction(off: on, on: off, describe: describe) == "Switched off t200, and not back on yet.")
}
