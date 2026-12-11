import Foundation
import Testing
@testable import TinkerCore

@Test func presenceDefaultsAreAUserAtAnAwakeMac() {
    let p = Presence()
    #expect(p.userPresent && p.shouldDoVisualWork && p.touchBarVisible)
}

@Test func presenceUserIsAwayForEachAbsenceSignal() {
    let away = [
        Presence(screensAsleep: true),
        Presence(systemSleeping: true),
        Presence(sessionActive: false),                    // fast user switching
        Presence(screenLocked: true),
    ]
    for p in away {
        #expect(!p.userPresent && !p.shouldDoVisualWork && !p.touchBarVisible)
    }
}

@Test func presenceVisualWorkStopsAtSeriousThermalState() {
    #expect(Presence(thermalState: .nominal).shouldDoVisualWork)
    #expect(Presence(thermalState: .fair).shouldDoVisualWork)
    #expect(!Presence(thermalState: .serious).shouldDoVisualWork)
    #expect(!Presence(thermalState: .critical).shouldDoVisualWork)
    #expect(Presence(thermalState: .critical).userPresent)  // essential updates keep running
}

@Test func presenceVisualWorkStopsInLowPowerMode() {
    let p = Presence(lowPowerMode: true)
    #expect(!p.shouldDoVisualWork)
    #expect(p.userPresent)
}

@Test func presenceLidClosedHidesOnlyTheTouchBar() {
    let p = Presence(lidClosed: true)                      // clamshell with an external display
    #expect(!p.touchBarVisible)
    #expect(p.userPresent && p.shouldDoVisualWork)
}
