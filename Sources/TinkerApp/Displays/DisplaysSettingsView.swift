import SwiftUI
import TinkerCore

/// Displays' Settings sections: the detected displays and what each supports (only while the toy is
/// on; it is what it found), the shortcut step, and which display the Touch Bar's brightness
/// gestures drive. The step and the Touch Bar choice live on disk and every edit is saved at once,
/// so they stay editable while the toy is off; a live toy is told (`DisplayManager.apply`).
/// Sections only; the pane's header and its Shortcuts section show the rest.
struct DisplaysSettingsView: View {
    let store: DisplaysSettingsStore
    /// Nil while the toy is off.
    let manager: DisplayManager?
    @StateBox private var settings: DisplaysSettings

    init(store: DisplaysSettingsStore, manager: DisplayManager?) {
        self.store = store
        self.manager = manager
        _settings = StateBox(initialValue: store.load())
    }

    var body: some View {
        if let manager {
            detected(manager)
        }

        Section {
            Stepper(value: Binding(get: { settings.stepPercent },
                                   set: { settings.stepPercent = $0; save() }),
                    in: DisplaysSettings.stepRange) {
                LabeledContent("Each press moves") {
                    Text("\(settings.stepPercent)%").monospacedDigit()
                }
            }
        } header: {
            Text("Step size")
        } footer: {
            Text("How far one press of the brightness shortcuts moves, as a share of the monitor's own scale. A monitor with a coarse scale still moves at least one notch. The shortcuts act on the display under the pointer; on the built-in display they move it as the brightness keys do.")
        }

        Section {
            Picker("Brightness gestures control", selection: Binding(get: { settings.touchBarTarget },
                                                                    set: { settings.touchBarTarget = $0; save() })) {
                ForEach(TouchBarBrightnessTarget.allCases, id: \.self) { target in
                    Text(target.title).tag(target)
                }
            }
        } header: {
            Text("Touch Bar")
        } footer: {
            Text("The Touch Bar's one-finger pan and its brightness buttons. With \"Display under the pointer\", they move the monitor the pointer is on when it takes DDC commands, and the HUD names it; anywhere else they move the built-in display, as they do now.")
        }

        Section {
            Text("Monitors are asked what they support when they are connected and after the Mac wakes, and again with Read Displays Again. They are not polled, so a level changed with the monitor's own buttons shows here after the next read.")
                .foregroundStyle(.secondary)
            Text("DDC/CI must be switched on in the monitor's own menu, and the connection has to carry it. A monitor that shows \"No DDC over this connection\" above didn't answer: check that setting first, then press Read Displays Again.")
                .foregroundStyle(.secondary)
            Text("Some monitors blink or flicker for a moment when they are asked what they support, which is why Displays stays off until you switch it on. Software dimming, extra brightness and input switching are left out on purpose.")
                .foregroundStyle(.secondary)
        } header: {
            Text("Good to know")
        }
    }

    @ViewBuilder
    private func detected(_ manager: DisplayManager) -> some View {
        Section {
            if manager.entries.isEmpty {
                Text("Looking for displays…").foregroundStyle(.secondary)
            }
            ForEach(manager.entries) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name)
                    Text(entry.state.status.text)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .padding(.vertical, 2)
            }
            HStack {
                Spacer()
                Button("Read Displays Again") { manager.refresh() }
            }
        } header: {
            Text("Detected displays")
        } footer: {
            Text("What each monitor answered when it was last read.")
        }
    }

    private func save() {
        store.save(settings)
        manager?.apply(settings)
    }
}
