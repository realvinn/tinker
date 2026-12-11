import SwiftUI
import TinkerCore

/// System Monitor's Settings sections: what it reads and what that costs, and the menu-bar readout
/// (off by default) with its readings, style and refresh interval. The choices live on disk and
/// every edit is saved at once and handed to `onChange` (the live toy re-applies the readout), so
/// this is the same view whether the toy is on or off.
struct SystemMonitorSettingsView: View {
    let store: SystemMonitorSettingsStore
    let onChange: () -> Void
    @StateBox private var settings: SystemMonitorSettings

    init(store: SystemMonitorSettingsStore, onChange: @escaping () -> Void) {
        self.store = store
        self.onChange = onChange
        _settings = StateBox(initialValue: store.load())
    }

    /// The refresh choices. Two seconds is the floor: below it a reading costs more than it tells.
    private static let refreshChoices = [2, 3, 5, 10, 15, 30, 60]

    var body: some View {
        Section {
            Text("Shows what the Mac is doing: CPU load, memory and its pressure, temperatures, battery and power, network speed and free disk space. The Tinker panel shows a glance with small graphs; the Dashboard shows the full graphs; the full menu (right-click the Tinker icon) has the breakdowns and the busiest apps.")
                .foregroundStyle(.secondary)
        } header: {
            Text("What it shows")
        }

        Section {
            Toggle("Keep a short history for the graphs", isOn: Binding(get: { settings.keepsHistory },
                                                                       set: { settings.keepsHistory = $0; save() }))
        } header: {
            Text("Graphs")
        } footer: {
            if settings.keepsHistory {
                Text("Tinker reads CPU, memory and network every \(Self.seconds(SystemMonitorSettings.historySeconds)) while someone is at the Mac, so the graphs show the last few minutes as soon as they open. These three take well under a millisecond to read; temperature and disk are only read while something shows them.")
            } else {
                Text("Off: the graphs start when you open the panel or the Dashboard, and nothing is read in the background.")
            }
        }

        Section {
            Toggle("Show in the menu bar", isOn: Binding(get: { settings.showsInMenuBar },
                                                         set: { settings.showsInMenuBar = $0; save() }))
            if settings.showsInMenuBar {
                ForEach(SystemReading.allCases, id: \.self) { reading in
                    Toggle(isOn: Binding(get: { settings.menuBarReadings.contains(reading) },
                                         set: { setReading(reading, $0) })) {
                        Label(reading.title, systemImage: reading.symbol)
                    }
                    // The last one stays on: an empty readout would be a blank item.
                    .disabled(settings.menuBarReadings == [reading])
                }
                Picker("Style", selection: Binding(get: { settings.style }, set: { settings.style = $0; save() })) {
                    ForEach(ReadoutStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Refresh every", selection: Binding(get: { settings.refreshSeconds },
                                                           set: { settings.refreshSeconds = $0; save() })) {
                    ForEach(Self.choices(including: settings.refreshSeconds), id: \.self) { Text(Self.seconds($0)).tag($0) }
                }
            }
        } header: {
            Text("Menu-bar readout")
        } footer: {
            if settings.showsInMenuBar {
                Text("While the readout is on, Tinker wakes the Mac every \(Self.seconds(settings.refreshSeconds)) to read \(Self.listed(settings.orderedMenuBarReadings)). A longer interval costs less.")
            } else {
                Text("Off. Turned on, the readout wakes the Mac every few seconds while it is shown. The bars and numbers show the same readings as the menu.")
            }
        }

        Section {
            Text("The CPU's busiest apps are measured once, for about half a second, when you open the CPU submenu. They are not tracked in the background.")
                .foregroundStyle(.secondary)
            Text("Temperatures come from the chip's own sensors through a private interface. On a Mac where macOS does not offer them the temperature row is simply missing.")
                .foregroundStyle(.secondary)
            Text("There are no alerts or notifications, on purpose: watching for a threshold would mean sampling often all the time.")
                .foregroundStyle(.secondary)
        } header: {
            Text("Good to know")
        }
    }

    private func setReading(_ reading: SystemReading, _ on: Bool) {
        var readings = settings.menuBarReadings
        if on { readings.insert(reading) } else if readings.count > 1 { readings.remove(reading) }
        settings.menuBarReadings = readings
        save()
    }

    private func save() {
        store.save(settings)
        onChange()
    }

    /// The fixed choices plus whatever was saved, so a stored 7 s still has a row to show selected.
    private static func choices(including saved: Int) -> [Int] {
        refreshChoices.contains(saved) ? refreshChoices : (refreshChoices + [saved]).sorted()
    }

    private static func seconds(_ n: Int) -> String { n == 1 ? "1 second" : "\(n) seconds" }

    /// "CPU and memory", "CPU, memory and disk".
    private static func listed(_ readings: [SystemReading]) -> String {
        readings.map { $0.title == "CPU" ? "CPU" : $0.title.lowercased() }.formatted(.list(type: .and))
    }
}
