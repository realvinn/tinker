import Foundation

// Bluetooth Sleep's policy: when to switch Bluetooth off as the Mac goes to sleep and back on at
// wake, and the memory that makes "only if Tinker switched it off" survive a crash or relaunch.
// The one thing that touches Bluetooth, the power switch itself, is behind a protocol, so all of
// this is tested with a fake and the app layer's real switch stays a few obvious lines.

public enum BluetoothPowerState: Equatable, Sendable {
    case on, off
    /// No controller, no answer, or the private symbols are missing: the toy does nothing.
    case unavailable
}

/// The Bluetooth controller's power switch. The app backs it with IOBluetooth's preference
/// functions on a background queue; tests use a fake.
public protocol BluetoothPowerControlling: AnyObject {
    /// Reads the power state. `completion` runs on the caller's thread (the main thread), later
    /// than this call when the read happens elsewhere.
    func readPower(_ completion: @escaping (BluetoothPowerState) -> Void)
    /// Asks for the power to be on or off, without waiting. Reads and sets run in the order asked.
    func setPower(on: Bool)
    /// The same, but returns when it has been asked: for the one place the process may be about
    /// to exit (switching the toy off, quitting).
    func setPowerAndWait(on: Bool)
}

/// What Bluetooth Sleep may be told to do differently.
public struct BluetoothSleepSettings: Equatable, Sendable {
    /// Leave Bluetooth alone while the Mac is on the power adapter.
    public var onlyOnBattery: Bool
    /// Leave Bluetooth alone unless the lid is closed (a Mac with no lid never switches it off).
    public var onlyWithLidClosed: Bool
    /// Seconds to wait after the sleep notification before switching off. macOS sleeps within a
    /// few seconds of it, so a long wait only means Bluetooth stays on: the setting is capped.
    public var delaySeconds: Double

    public static let delayRange: ClosedRange<Double> = 0...10

    public init(onlyOnBattery: Bool = false, onlyWithLidClosed: Bool = false, delaySeconds: Double = 0) {
        self.onlyOnBattery = onlyOnBattery
        self.onlyWithLidClosed = onlyWithLidClosed
        self.delaySeconds = delaySeconds.isNaN ? 0 : Swift.min(Swift.max(delaySeconds, Self.delayRange.lowerBound),
                                                              Self.delayRange.upperBound)
    }
}

/// Persists `BluetoothSleepSettings` under `bluetooth-sleep.*`.
public final class BluetoothSleepSettingsStore {
    private let store: KeyValueStore
    public init(store: KeyValueStore) { self.store = store }

    static let batteryKey = "bluetooth-sleep.onlyOnBattery"
    static let lidKey = "bluetooth-sleep.onlyWithLidClosed"
    static let delayKey = "bluetooth-sleep.delaySeconds"

    public func load() -> BluetoothSleepSettings {
        BluetoothSleepSettings(onlyOnBattery: store.bool(forKey: Self.batteryKey) ?? false,
                               onlyWithLidClosed: store.bool(forKey: Self.lidKey) ?? false,
                               delaySeconds: store.float(forKey: Self.delayKey).map(Double.init) ?? 0)
    }

    public func save(_ settings: BluetoothSleepSettings) {
        store.setBool(settings.onlyOnBattery, forKey: Self.batteryKey)
        store.setBool(settings.onlyWithLidClosed, forKey: Self.lidKey)
        store.setFloat(Float(settings.delaySeconds), forKey: Self.delayKey)
    }
}

/// What Bluetooth Sleep remembers between runs: whether Tinker is the reason Bluetooth is off,
/// and when it last switched it off and on. The marker is written before the switch-off, so a
/// crash (or a quit during sleep's wind-down) never leaves Bluetooth off with nobody to blame.
public final class BluetoothSleepMemory {
    private let store: KeyValueStore
    public init(store: KeyValueStore) { self.store = store }

    static let heldKey = "bluetooth-sleep.heldOff"
    static let lastOffKey = "bluetooth-sleep.lastOff"
    static let lastOnKey = "bluetooth-sleep.lastOn"

    /// True from just before Tinker switches Bluetooth off until it has seen it back on.
    public var heldOff: Bool {
        get { store.bool(forKey: Self.heldKey) ?? false }
        set { store.setBool(newValue, forKey: Self.heldKey) }
    }

    public var lastOff: Date? { date(Self.lastOffKey) }
    public var lastOn: Date? { date(Self.lastOnKey) }

    public func recordOff(at date: Date) { store.setString(Self.format(date), forKey: Self.lastOffKey) }
    public func recordOn(at date: Date) { store.setString(Self.format(date), forKey: Self.lastOnKey) }

    private func date(_ key: String) -> Date? { store.string(forKey: key).flatMap(Self.parse) }

    private static func format(_ date: Date) -> String { date.formatted(Self.style) }
    private static func parse(_ text: String) -> Date? { try? Date(text, strategy: Self.style) }
    private static let style = Date.ISO8601FormatStyle()
}

/// How the Mac is powered and closed at the moment it starts to sleep.
public struct BluetoothSleepContext: Equatable, Sendable {
    public var onBattery: Bool
    public var lidClosed: Bool
    public init(onBattery: Bool, lidClosed: Bool) { self.onBattery = onBattery; self.lidClosed = lidClosed }
}

/// Switches Bluetooth off as the Mac sleeps and back on as it wakes, and only ever undoes its own
/// switch-off. Main-thread only, like the toy that drives it.
///
/// - Sleep: unless a setting says to leave it, and unless it is already off (the user's own
///   choice: not ours to undo), mark that Tinker is holding it off, then switch it off.
/// - Wake: if Tinker is holding it off, switch it on. A dark wake (Power Nap, a network wake:
///   `didWake` with the displays still asleep) restores nothing, so the Mac does not cycle
///   Bluetooth every time it stirs; the next time the displays come on does it.
/// - Notifications repeat (several sleeps per dark wake): a sleep while already holding Bluetooth
///   off, or while asleep, does nothing; and a read that comes back after the Mac has moved on to
///   the next phase is dropped.
/// - A relaunch or crash across a sleep: `start` restores at once if the marker is set.
/// - Switching the toy off (`stop`) restores too: a toy that is off holds nothing.
public final class BluetoothSleepController {
    private let power: BluetoothPowerControlling
    private let memory: BluetoothSleepMemory
    private let scheduler: DelayScheduler
    private let settings: () -> BluetoothSleepSettings
    private let context: () -> BluetoothSleepContext
    private let now: () -> Date

    /// Called after Tinker switched Bluetooth off or on, for a Settings page showing the time.
    public var onAction: (() -> Void)?

    /// How long after switching on to check that it took, in seconds.
    public static let verifyDelay: TimeInterval = 2

    private var asleep = false
    /// Moves on at every sleep and wake: an answer for an older phase is ignored.
    private var phase = 0
    private var pending: ScheduledWork?
    private var verifying: ScheduledWork?

    public init(power: BluetoothPowerControlling, memory: BluetoothSleepMemory, scheduler: DelayScheduler,
                settings: @escaping () -> BluetoothSleepSettings,
                context: @escaping () -> BluetoothSleepContext,
                now: @escaping () -> Date = Date.init) {
        self.power = power; self.memory = memory; self.scheduler = scheduler
        self.settings = settings; self.context = context; self.now = now
    }

    // MARK: Events

    /// The toy came on (or Tinker launched): if an earlier run left Bluetooth off, put it back.
    public func start() {
        asleep = false
        restoreIfHolding()
    }

    /// The Mac is going to sleep.
    public func willSleep() {
        guard !asleep else { return }   // a repeat, or a dark wake's own sleep
        asleep = true
        phase += 1
        let mine = phase
        let settings = settings()
        let context = context()
        if settings.onlyOnBattery && !context.onBattery { return }
        if settings.onlyWithLidClosed && !context.lidClosed { return }
        if memory.heldOff {
            // Still holding from an earlier sleep (a dark wake in between, or a restore that has
            // not been seen to work). Off still means ours; on means someone switched it back on,
            // and then it is ours to switch off again.
            power.readPower { [weak self] state in
                guard let self, self.isCurrent(mine), state == .on else { return }
                self.switchOff(phase: mine, after: settings.delaySeconds)
            }
        } else {
            switchOff(phase: mine, after: settings.delaySeconds)
        }
    }

    /// The Mac woke. `displaysAwake` tells a full wake from a dark one.
    public func didWake(displaysAwake: Bool) {
        asleep = false
        phase += 1
        pending?.cancel(); pending = nil
        if displaysAwake { restoreIfHolding() }
    }

    /// The displays came on: a full wake, after a dark one.
    public func screensDidWake() {
        asleep = false
        phase += 1
        pending?.cancel(); pending = nil
        restoreIfHolding()
    }

    /// The toy is going off (or Tinker is quitting): cancel what is waiting, and put Bluetooth
    /// back if Tinker is the reason it is off. Waits for the switch so quitting cannot drop it.
    public func stop() {
        pending?.cancel(); pending = nil
        verifying?.cancel(); verifying = nil
        phase += 1
        guard memory.heldOff, !asleep else { return }
        power.setPowerAndWait(on: true)
        memory.heldOff = false
        memory.recordOn(at: now())
        onAction?()
    }

    // MARK: Steps

    private func isCurrent(_ mine: Int) -> Bool { phase == mine && asleep }

    private func switchOff(phase mine: Int, after delay: TimeInterval) {
        guard delay > 0 else { readAndSwitchOff(phase: mine); return }
        pending = scheduler.schedule(after: delay) { [weak self] in
            self?.pending = nil
            self?.readAndSwitchOff(phase: mine)
        }
    }

    private func readAndSwitchOff(phase mine: Int) {
        guard isCurrent(mine) else { return }
        power.readPower { [weak self] state in
            guard let self, self.isCurrent(mine), state == .on else { return }   // off already: the user's choice
            self.memory.heldOff = true   // before the switch: a crash from here on still restores
            self.power.setPower(on: false)
            self.memory.recordOff(at: self.now())
            self.onAction?()
        }
    }

    private func restoreIfHolding() {
        guard memory.heldOff else { return }
        let mine = phase
        power.readPower { [weak self] state in
            guard let self, self.phase == mine, !self.asleep else { return }
            switch state {
            case .on:
                self.memory.heldOff = false   // someone else switched it back on
            case .off:
                self.power.setPower(on: true)
                self.memory.recordOn(at: self.now())
                self.onAction?()
                self.verifyBack(phase: mine)
            case .unavailable:
                break   // keep the marker: the next wake or launch tries again
            }
        }
    }

    /// The marker is cleared only once a read shows Bluetooth on, so a switch that did not take is
    /// tried again at the next wake instead of being forgotten.
    private func verifyBack(phase mine: Int) {
        verifying?.cancel()
        verifying = scheduler.schedule(after: Self.verifyDelay) { [weak self] in
            guard let self else { return }
            self.verifying = nil
            self.power.readPower { [weak self] state in
                guard let self, self.phase == mine, !self.asleep else { return }
                if state == .on { self.memory.heldOff = false }
            }
        }
    }
}

/// The words Bluetooth Sleep's Settings page uses for what it did last.
public enum BluetoothSleepText {
    /// "Last switched off Tue 23:10 · back on Wed 07:02", or what is known of it. `describe` turns
    /// a date into text (the app passes a relative formatter).
    public static func lastAction(off: Date?, on: Date?, describe: (Date) -> String) -> String {
        switch (off, on) {
        case (nil, nil): return "Hasn't switched Bluetooth yet."
        case (let off?, nil): return "Switched off \(describe(off))."
        case (nil, let on?): return "Switched back on \(describe(on))."
        case (let off?, let on?):
            // Whichever is later is the one in progress: off after on means Bluetooth is still off.
            return off > on
                ? "Switched off \(describe(off)), and not back on yet."
                : "Switched off \(describe(off)) and back on \(describe(on))."
        }
    }
}
