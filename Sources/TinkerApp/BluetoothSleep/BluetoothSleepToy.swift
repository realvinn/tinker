import AppKit
import IOKit
import os
import SwiftUI
import TinkerCore

private let log = Logger(subsystem: "dev.tinker.app", category: "bluetooth-sleep")

/// Bluetooth Sleep: Bluetooth goes off as the Mac goes to sleep and comes back at wake, so
/// headphones and speakers don't stay connected to a sleeping Mac (draining their batteries and
/// sometimes waking it), and only if Tinker was the one that switched it off. The decisions are
/// `BluetoothSleepController`'s (TinkerCore, tested with a fake switch); this is the wiring.
///
/// At rest it holds three `NSWorkspace` notification observers (will sleep, did wake, screens did
/// wake) and nothing else: no timer, no poll, no assertion. `RestCost.idle`. A delay before
/// switching off, when set, books one timer between "going to sleep" and the sleep itself.
///
/// Things the copy tells the user, because they cannot be fixed here:
/// - A Bluetooth keyboard or mouse can't wake the Mac while Bluetooth is off. The options (only on
///   battery, only with the lid closed) narrow when that matters; the trackpad, a built-in
///   keyboard or the power button still wake it.
/// - Per-App Audio's routes to a Bluetooth speaker pick the device up again when it reconnects, a
///   few seconds after wake; until then those apps play through the Mac's default output.
/// - Switching it off is a real change to the Bluetooth setting (it persists), which is why the
///   toy remembers it did and restores it at wake, at the next launch if Tinker quit in between,
///   and when the toy is switched off.
@MainActor
final class BluetoothSleepToy: NSObject, @preconcurrency Toy {
    nonisolated static let descriptor = ToyDescriptor(
        metadata: ToyMetadata(id: "bluetooth-sleep", name: "Bluetooth Sleep", symbol: "wave.3.right",
                              summary: "Switch Bluetooth off while the Mac sleeps and back on at wake."),
        restCost: .idle,
        optIn: true)
    var isEnabled = false

    private var controller: BluetoothSleepController?
    private var observers: [NSObjectProtocol] = []

    func activate() {
        let settings = BluetoothSleepSettingsStore(store: DefaultsStore())
        let controller = BluetoothSleepController(
            power: IOBluetoothPower.shared,
            memory: BluetoothSleepMemory(store: DefaultsStore()),
            scheduler: QueueScheduler(queue: .main),
            settings: { settings.load() },
            context: { BluetoothSleepContext(onBattery: PowerSourceSwitchWatcher.isOnBattery,
                                             lidClosed: Self.isLidClosed()) })
        controller.onAction = { NotificationCenter.default.post(name: Self.didAct, object: nil) }
        self.controller = controller

        let center = NSWorkspace.shared.notificationCenter
        observers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.controller?.willSleep() }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.controller?.didWake(displaysAwake: Self.displaysAwake()) }
            },
            center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.controller?.screensDidWake() }
            },
        ]
        // A crash or quit across a sleep left Bluetooth off: put it back now.
        controller.start()
        if !IOBluetoothPower.shared.isAvailable { log.error("no Bluetooth power switch on this Mac or macOS") }
    }

    func deactivate() {
        let center = NSWorkspace.shared.notificationCenter
        for observer in observers { center.removeObserver(observer) }
        observers = []
        controller?.stop()   // puts Bluetooth back if Tinker is the reason it is off
        controller = nil
    }

    func handleShortcut(id: String) {}

    /// Posted when the toy switched Bluetooth off or on, so an open Settings page shows the time.
    static let didAct = Notification.Name("dev.tinker.bluetoothSleep.didAct")

    // MARK: Reading the Mac

    /// The lid, from IOPMrootDomain's `AppleClamshellState`. A Mac with no lid has none and counts
    /// as open. A property read in the kernel's registry, a few microseconds.
    private static func isLidClosed() -> Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        let state = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)
        return (state?.takeRetainedValue() as? Bool) ?? false
    }

    /// False during a dark wake (the displays stay off). Reads whether the main display is asleep.
    private static func displaysAwake() -> Bool { CGDisplayIsAsleep(CGMainDisplayID()) == 0 }
}

// MARK: ToyStoredSettingsProviding

extension BluetoothSleepToy: ToyStoredSettingsProviding {
    /// Everything it keeps is in defaults, so the options stay editable while the toy is off.
    static func makeStoredSettingsView() -> AnyView { AnyView(BluetoothSleepSettingsView()) }
}
