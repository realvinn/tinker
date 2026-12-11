import AppKit
import Carbon.HIToolbox
import SwiftUI
import TinkerCore

/// The Always On Top toy: its shortcut (⌥⌘T unless rebound in Settings) pins a live floating
/// mirror of the focused window.
final class AlwaysOnTopToy: Toy, ToyMenuProviding, ToyViewProviding {
    static let descriptor = ToyDescriptor(
        metadata: ToyMetadata(id: "always-on-top", name: "Always On Top", symbol: "pin",
                              summary: "Pin a live floating copy of any window on top."),
        restCost: .idle,
        permissionRequirements: [.accessibility, .screenRecording],
        shortcuts: [ToyShortcutSpec(id: "toggle", title: "Pin/unpin focused window",
                                    defaultKey: KeyCombo(keyCode: UInt16(kVK_ANSI_T), modifiers: [.option, .command]))])
    var isEnabled = false

    private let engine: AlwaysOnTopEngine
    /// Set by the shell; blocks pinning until permissions are granted.
    var permissionGate: PermissionGate?

    init() {
        let controller = MirrorPinController()
        engine = AlwaysOnTopEngine(targeter: AXWindowTargeter(),
                                   controller: controller,
                                   registry: PinRegistry())
        // The mirror starts asynchronously, so a window that turns out not to be capturable
        // fails after the pin was recorded: drop it again, and beep as a failed pin always has.
        controller.onMirrorLost = { [weak self] windowID, loss in
            guard let self else { return }
            self.engine.unpin(windowID: windowID)
            if loss == .couldNotStart { NSSound.beep() }
        }
        // The mirror's own overlay close button: the same path as the Tinker menu's "Unpin …".
        controller.onUnpinRequested = { [weak self] windowID in self?.unpin(windowID: windowID) }
    }

    func activate() {}
    func deactivate() { engine.unpinAll() }

    func handleShortcut(id: String) {
        guard id == "toggle" else { return }
        toggleFocusedWindow()
    }

    /// The shortcut's action, and the menu's "Pin Front Window": the same path for both.
    private func toggleFocusedWindow() {
        // Only gate when creating a new pin; unpinning an existing float is always allowed.
        if let gate = permissionGate, !gate.ensure(permissionRequirements) {
            NSSound.beep()
            return
        }
        let result = engine.toggleFocused()
        if result == .noTarget || result == .failed { NSSound.beep() }
    }

    var activePins: [Pin] { engine.activePins }
    func unpin(windowID: UInt32) { engine.unpin(windowID: windowID) }

    // MARK: ToyMenuProviding

    var menuGroup: MenuGroup { .windows }

    /// "Pin Front Window" (which unpins it if it is already pinned, as the shortcut does), then one
    /// "Unpin" row per pinned window, so a pin whose window is hidden behind others can still be
    /// dropped. Read from the engine's pin list when the menu opens.
    func menuRows(_ context: ToyMenuContext) -> [NSMenuItem] {
        var rows = [context.item("Pin Front Window", shortcut: "toggle") { [weak self] in
            self?.toggleFocusedWindow()
        }]
        for pin in activePins {
            let windowID = pin.windowID
            let title = MenuPlan.windowTitle(appName: pin.appName, title: pin.title)
            rows.append(context.item("Unpin \(title)") { [weak self] in self?.unpin(windowID: windowID) })
        }
        return rows
    }

    func makeSettingsView() -> AnyView {
        // Sections only: the pane's header lists the permissions, and its Shortcuts section the key.
        AnyView(
            Section {
                Text("Focus a window and press the shortcut to pin a live copy of it on top. Press it again with that window focused to unpin, or use Pin Front Window and the Unpin rows in the Tinker menu, under Windows.")
                    .foregroundStyle(.secondary)
            } header: {
                Text("Pinning")
            }
        )
    }
}
