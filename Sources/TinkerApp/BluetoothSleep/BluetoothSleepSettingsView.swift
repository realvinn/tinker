import SwiftUI
import TinkerCore

/// Bluetooth Sleep's Settings sections: what it did last, and when it should act. Options are saved
/// at once and read again at every sleep, so there is nothing to tell a running toy. Sections only.
struct BluetoothSleepSettingsView: View {
    private let store = BluetoothSleepSettingsStore(store: DefaultsStore())
    @StateBox private var settings: BluetoothSleepSettings
    @StateBox private var lastAction: String
    @Environment(\.appearsActive) private var appearsActive

    init() {
        _settings = StateBox(initialValue: BluetoothSleepSettingsStore(store: DefaultsStore()).load())
        _lastAction = StateBox(initialValue: Self.describeLastAction())
    }

    var body: some View {
        Section {
            if !IOBluetoothPower.shared.isAvailable {
                WarningLabel("This version of macOS doesn't give Tinker a way to switch Bluetooth, so this toy can't do anything.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            LabeledContent("Last time") {
                Text(lastAction).multilineTextAlignment(.trailing)
            }
        } footer: {
            Text("Tinker only switches Bluetooth back on if it was the one that switched it off. If you turn Bluetooth off yourself, it stays off.")
        }
        // Back to the window (or an action while it was open): the time may have changed.
        .onChange(of: appearsActive) { _, active in if active { lastAction = Self.describeLastAction() } }
        .onReceive(NotificationCenter.default.publisher(for: BluetoothSleepToy.didAct)) { _ in
            lastAction = Self.describeLastAction()
        }

        Section {
            Toggle("Only when on battery", isOn: binding(\.onlyOnBattery))
            Toggle("Only when the lid is closed", isOn: binding(\.onlyWithLidClosed))
            Stepper(value: binding(\.delaySeconds), in: BluetoothSleepSettings.delayRange, step: 1) {
                Text(settings.delaySeconds == 0
                     ? "Switch off as the Mac goes to sleep"
                     : "Wait \(Int(settings.delaySeconds)) second\(settings.delaySeconds == 1 ? "" : "s") before switching off")
            }
        } header: {
            Text("When")
        } footer: {
            Text("Bluetooth goes off as the Mac starts to sleep and comes back when you wake it. A Mac that wakes briefly in the background (Power Nap, a network wake) leaves it off until you open it. macOS sleeps a few seconds after saying so, so a wait only helps for a quick close and reopen of the lid, and anything longer than that just leaves Bluetooth on.")
        }

        Section {
            Text("A Bluetooth keyboard or mouse can't wake the Mac while Bluetooth is off; use the trackpad, the built-in keyboard or the power button. On battery only, or with the lid closed only, limits when that can happen.")
            Text("Speakers and headphones take a few seconds to reconnect after wake. An app that Per-App Audio sends to one plays somewhere else until it is back, and goes back to it by itself.")
        } header: {
            Text("Good to know")
        }
    }

    private static func describeLastAction() -> String {
        let memory = BluetoothSleepMemory(store: DefaultsStore())
        return BluetoothSleepText.lastAction(off: memory.lastOff, on: memory.lastOn) {
            $0.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
        }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<BluetoothSleepSettings, T>) -> Binding<T> {
        Binding(get: { settings[keyPath: keyPath] }, set: { value in
            var fresh = store.load()
            fresh[keyPath: keyPath] = value
            store.save(fresh)
            settings = store.load()
        })
    }
}
