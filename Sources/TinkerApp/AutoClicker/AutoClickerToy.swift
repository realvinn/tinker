import AppKit
import Carbon.HIToolbox
import SwiftUI
import TinkerCore

/// Auto Clicker toy: its shortcut (⌥⌘K unless rebound in Settings) toggles auto-clicking at the
/// live cursor position.
final class AutoClickerToy: Toy, ToyMenuProviding {
    static let descriptor = ToyDescriptor(
        metadata: ToyMetadata(id: "auto-clicker", name: "Auto Clicker", symbol: "cursorarrow.click",
                              summary: "Auto-click at the cursor. A shortcut starts and stops it."),
        restCost: .idle,
        permissionRequirements: [.accessibility],
        shortcuts: [ToyShortcutSpec(id: "toggle", title: "Start/stop auto-clicking",
                                    defaultKey: KeyCombo(keyCode: UInt16(kVK_ANSI_K), modifiers: [.option, .command]))])
    var isEnabled = false

    private let engine = ClickEngine()
    private let settingsStore = AutoClickerSettingsStore(store: DefaultsStore())
    private let indicator = ClickIndicatorController()

    /// Set by the shell; blocks starting until Accessibility is granted.
    var permissionGate: PermissionGate?

    func activate() {}
    func deactivate() { engine.stop(); indicator.hide() }

    func handleShortcut(id: String) {
        guard id == "toggle" else { return }
        toggle()
    }

    /// True while the engine is clicking.
    var isRunning: Bool { engine.isRunning }

    /// Flip clicking on/off. Starting gates on Accessibility (beep + no-op if missing);
    /// either way beeps, and tells the menu bar so its wrench shows or drops the active dot.
    private func toggle() {
        if engine.isRunning {
            engine.stop()
            indicator.hide()
            NSSound.beep()
        } else {
            if let gate = permissionGate, !gate.ensure(permissionRequirements) {
                NSSound.beep()
                return
            }
            let s = settingsStore.load()
            engine.start(interval: s.interval, button: s.button)
            indicator.show()
            NSSound.beep()
        }
        MainActor.assumeIsolated { ToyMenuState.changed() }
    }

    // MARK: ToyMenuProviding

    var menuGroup: MenuGroup { .actions }

    /// "Start Auto Clicker" while idle. While it runs the start row steps aside: the status area
    /// at the top of the menu carries the one-click stop (and the key), so there is one row for it.
    func menuRows(_ context: ToyMenuContext) -> [NSMenuItem] {
        guard !engine.isRunning else { return [] }
        return [context.item("Start Auto Clicker", shortcut: "toggle") { [weak self] in self?.toggle() }]
    }

    func menuStatuses(_ context: ToyMenuContext) -> [ToyMenuStatus] {
        guard engine.isRunning else { return [] }
        return [context.status("Auto Clicker running — click to stop", shortcut: "toggle", rank: 1) { [weak self] in
            guard let self, self.engine.isRunning else { return }
            self.toggle()
        }]
    }
}

// MARK: ToyStoredSettingsProviding

extension AutoClickerToy: ToyStoredSettingsProviding {
    /// Interval and button live in defaults and apply on the next start, so they need no instance
    /// and stay editable while the toy is off.
    static func makeStoredSettingsView() -> AnyView {
        AnyView(AutoClickerSettingsView(store: AutoClickerSettingsStore(store: DefaultsStore())))
    }
}

/// Settings sections: interval (ms) + click button, persisted on change. Applies on next start.
/// Sections only: the pane's header shows the name, summary and permission.
private struct AutoClickerSettingsView: View {
    let store: AutoClickerSettingsStore

    @StateBox private var intervalMs: Int
    @StateBox private var button: ClickButton

    init(store: AutoClickerSettingsStore) {
        self.store = store
        let loaded = store.load()
        _intervalMs = StateBox(initialValue: loaded.intervalMs)
        _button = StateBox(initialValue: loaded.button)
    }

    var body: some View {
        Section {
            // Each control saves its own value: a modifier on this body would land on both
            // sections and save twice.
            TextField("Interval (ms)", value: $intervalMs, format: .number)
                .multilineTextAlignment(.trailing)
                .onChange(of: intervalMs) { save() }
            Picker("Button", selection: $button) {
                Text("Left").tag(ClickButton.left)
                Text("Right").tag(ClickButton.right)
            }
            .pickerStyle(.segmented)
            .onChange(of: button) { save() }
        } header: {
            Text("Clicking")
        } footer: {
            Text("\(AutoClickerSettings.minIntervalMs)–\(AutoClickerSettings.maxIntervalMs) ms between clicks. Changes apply the next time clicking starts.")
        }
    }

    /// Clamp via the core initializer and persist, showing the clamped value if it differed.
    /// Settings take effect on the next start.
    private func save() {
        let settings = AutoClickerSettings(intervalMs: intervalMs, button: button)
        store.save(settings)
        if settings.intervalMs != intervalMs { intervalMs = settings.intervalMs }
    }
}
