import Foundation

/// What the Mac and its user are doing, as far as optional work cares. TinkerApp's
/// `PresenceMonitor` fills every field from a system notification. Only the start-up values and a
/// lock/console re-check on wake are read directly.
public struct Presence: Equatable {
    /// Displays asleep (`screensDidSleep`), including display sleep while the Mac stays awake.
    public var screensAsleep: Bool
    /// Between `willSleep` and `didWake`. Sleep follows `willSleep` quickly: stop work at once.
    public var systemSleeping: Bool
    /// This login session owns the console (false while fast user switching has someone else in).
    public var sessionActive: Bool
    /// The lock screen is up (`com.apple.screenIsLocked` / `…Unlocked`).
    public var screenLocked: Bool
    /// Low Power Mode is on.
    public var lowPowerMode: Bool
    public var thermalState: ProcessInfo.ThermalState
    /// The built-in display's lid is shut (clamshell mode with an external display, or just
    /// before lid sleep). The Touch Bar is dark then. Always false on Macs without a lid.
    public var lidClosed: Bool

    /// The defaults are an awake, unlocked Mac with the user at it.
    public init(screensAsleep: Bool = false, systemSleeping: Bool = false, sessionActive: Bool = true,
                screenLocked: Bool = false, lowPowerMode: Bool = false,
                thermalState: ProcessInfo.ThermalState = .nominal, lidClosed: Bool = false) {
        self.screensAsleep = screensAsleep
        self.systemSleeping = systemSleeping
        self.sessionActive = sessionActive
        self.screenLocked = screenLocked
        self.lowPowerMode = lowPowerMode
        self.thermalState = thermalState
        self.lidClosed = lidClosed
    }

    /// Someone could be looking at a screen: displays awake, Mac awake, our session on the
    /// console, not locked. Gate anything that only matters while the user can see it.
    public var userPresent: Bool { !screensAsleep && !systemSleeping && sessionActive && !screenLocked }

    /// `userPresent`, and the machine isn't asking to save power (Low Power Mode, thermal state
    /// serious or critical). Decorative work (visualizer, marquee, lyrics motion) runs only while
    /// this holds. Essential updates, like the clock digits, gate on `userPresent` alone.
    public var shouldDoVisualWork: Bool {
        userPresent && !lowPowerMode && thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
    }

    /// The Touch Bar could be seen: `userPresent` with the lid open. It says nothing about whether
    /// Tinker's bar is presented or minimized, which is the Touch Bar controller's business.
    public var touchBarVisible: Bool { userPresent && !lidClosed }
}
