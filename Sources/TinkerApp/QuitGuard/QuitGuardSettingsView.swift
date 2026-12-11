import SwiftUI
import TinkerCore

/// Quit Guard's Settings sections: how long ⌘Q is held, and the apps whose ⌘Q is left alone. Both
/// are saved at once and stay editable while the toy is off; a running toy is told through the
/// manager (this view never holds it). Sections only: the pane adds the header and the shortcut
/// line.
struct QuitGuardSettingsView: View {
    private let store = QuitGuardSettingsStore(store: DefaultsStore())
    @StateBox private var settings: QuitGuardSettings
    @StateBox private var keyTypesQ = QuitGuardToy.keyTypesQ()
    @Environment(\.appearsActive) private var appearsActive

    init() {
        _settings = StateBox(initialValue: QuitGuardSettingsStore(store: DefaultsStore()).load())
    }

    var body: some View {
        holdSection
        neverGuardSection
    }

    // MARK: Hold time

    private var holdSection: some View {
        Section {
            if !keyTypesQ {
                WarningLabel("This keyboard layout puts a different letter where ⌘Q's key is, so Quit Guard leaves ⌘Q alone rather than hold a different shortcut. It guards again once a layout with Q there is selected.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            LabeledContent("Hold ⌘Q for") {
                HStack(spacing: 10) {
                    Slider(value: binding(\.holdSeconds), in: QuitGuardSettings.holdRange, step: 0.1) {
                        Text("Hold time")
                    }
                    .frame(width: 180)
                    Text(QuitGuardText.seconds(settings.holdSeconds))
                        .monospacedDigit()
                        .frame(width: 80, alignment: .trailing)
                }
            }
        } header: {
            Text("Hold to quit")
        } footer: {
            Text("A quick press of ⌘Q shows “Hold ⌘Q to quit” with the app's name, and does nothing. Hold it for this long and the app in front is asked to quit, the same request as Quit in the Dock's menu, so it can still ask about unsaved work. While Quit Guard is on, ⌘Q is taken before any app sees it, which is how it stops a stray press; it needs no permission, and nothing runs until you press ⌘Q.")
        }
        .onChange(of: appearsActive) { _, active in if active { keyTypesQ = QuitGuardToy.keyTypesQ() } }
    }

    // MARK: Never guard

    private var neverGuardSection: some View {
        Section {
            ForEach(settings.neverGuard, id: \.self) { id in
                AppListRow(bundleID: id, removeHelp: "Guard again") { commit { $0.neverGuard.removeAll { $0 == id } } }
            }
            HStack {
                Button("Add App…") { addApp() }
                Spacer()
                Button("Reset to Defaults") { commit { $0.neverGuard = QuitGuardSettings.defaultNeverGuard } }
                    .disabled(settings.neverGuard == QuitGuardSettings.defaultNeverGuard)
            }
        } header: {
            Text("Never guard")
        } footer: {
            Text("While one of these is in front, ⌘Q goes to it as usual: it quits at once, or does whatever the app does with the key (a remote desktop or virtual machine sends it to the other computer). The list starts with remote-desktop and virtual-machine apps. Add any game or full-screen app that needs ⌘Q itself, and any app with its own hold-to-quit, such as a browser that warns before quitting. Finder, the Dock and Tinker are never guarded. The Tinker menu also has a row for the app in front.")
        }
    }

    private func addApp() {
        AppChooser.chooseApps(prompt: "Never Guard", message: "⌘Q will quit these apps at once, as it does without Quit Guard.") { ids in
            commit { settings in
                // The list is kept lower case (`QuitGuardSettings`).
                for id in ids.map({ $0.lowercased() }) where !settings.neverGuard.contains(id) {
                    settings.neverGuard.append(id)
                }
            }
        }
    }

    // MARK: Saving

    private func binding<T>(_ keyPath: WritableKeyPath<QuitGuardSettings, T>) -> Binding<T> {
        Binding(get: { settings[keyPath: keyPath] }, set: { value in commit { $0[keyPath: keyPath] = value } })
    }

    /// Applies one edit to the saved settings (read fresh, so a change the menu made isn't
    /// overwritten by a stale copy here), saves, and tells a running toy.
    private func commit(_ edit: (inout QuitGuardSettings) -> Void) {
        var fresh = store.load()
        edit(&fresh)
        store.save(fresh)
        settings = store.load()
        // Looked up on use: a view holding the toy would keep it alive after it is switched off.
        ActionDispatcher.toyManager?.toy(QuitGuardToy.self)?.settingsChanged()
    }
}
