import AppKit
import os
import SwiftUI
import TinkerCore
import TouchBarCore

/// Touch Bar toy: renders a customizable DFR touch bar from the user's config,
/// watches the config for edits, and exposes the visual editor. Absorbed from the
/// standalone MyTouchBar app; the shell owns the menu bar, so this toy has no status
/// item of its own — enabling it shows the bar, disabling it returns the system bar.
@MainActor
final class TouchBarToy: NSObject, @preconcurrency Toy, @preconcurrency ToyMenuCommand,
                      @preconcurrency ToyViewProviding {
    nonisolated static let descriptor = ToyDescriptor(
        metadata: ToyMetadata(id: "touch-bar", name: "Touch Bar", symbol: "keyboard",
                              summary: "Replace the Touch Bar with your own widgets."),
        restCost: .periodic,   // clock, battery, now-playing and visualizer timers, the watchdog
        permissionRequirements: [.accessibility])
    var isEnabled = false

    /// Set by the shell (for parity with other toys; the accessibility prompt below is
    /// action-driven, matching MyTouchBar's behaviour).
    var permissionGate: PermissionGate?

    private let loader = ConfigLoader()
    private var watcher: ConfigWatcher?
    /// Per process, not per instance: the manager builds a fresh toy on every switch-on, and an
    /// off/on cycle must not bring the prompt back.
    private static var didPromptForAccessibility = false
    private static let log = Logger(subsystem: "dev.tinker.app", category: "touch-bar")
    /// The bar was taken over: false when this macOS lacks the private Touch Bar calls.
    private var isRunning = false

    func activate() {
        // A macOS without the private calls would throw on the first unrecognised selector:
        // stay off (the switch stays on, so a later macOS that has them brings the bar back).
        guard SystemModal.isAvailable else {
            Self.log.error("this macOS lacks the private Touch Bar calls Tinker uses (run --selfcheck): the Touch Bar stays the system's")
            return
        }
        isRunning = true
        Self.seedDefaultConfig(loader)
        // Config first: handed over while the toy is still off, it is only kept, so enabling
        // builds the bar once (from this config, not the one kept from the last session).
        loadAndApplyConfig()
        TouchBarController.shared.setEnabled(true)
        startWatchingConfig()
    }

    /// Off means off: every widget is torn down (timers, audio listeners, the now-playing
    /// subscription that drives its scripts, the visualizer), the watchdog stops and the system
    /// bar comes back. The controller keeps the last config for the next `activate()`.
    func deactivate() {
        watcher?.stop()
        watcher = nil
        guard isRunning else { return }
        isRunning = false
        TouchBarController.shared.setEnabled(false)
    }

    func handleShortcut(id: String) {}

    // MARK: ToyMenuCommand
    var menuCommandTitle: String { "Edit Touch Bar…" }
    func runMenuCommand() { EditorWindowController.shared.show() }

    // MARK: ToyViewProviding
    func makeSettingsView() -> AnyView {
        AnyView(TouchBarSettingsView(
            onEdit: { EditorWindowController.shared.show() },
            onOpenConfig: { [weak self] in self?.openConfigFile() },
            onReload: { [weak self] in self?.reloadConfig() }
        ))
    }

    /// Reveal the raw config JSON (restores the standalone app's "Open Config…").
    private func openConfigFile() { NSWorkspace.shared.open(loader.fileURL) }

    /// Force a config re-read (restores the standalone app's "Reload Config"; the watcher covers
    /// most cases, this is the manual escape hatch).
    private func reloadConfig() { loadAndApplyConfig() }

    // MARK: Config lifecycle (moved verbatim from MyTouchBar AppDelegate)
    /// Static so Settings can seed the file for the editor while the toy is off.
    private static func seedDefaultConfig(_ loader: ConfigLoader) {
        let contents = bundledDefaultConfig() ?? Data(builtInDefaultConfig.utf8)
        do { try loader.seedIfMissing(contents) }
        catch { FileHandle.standardError.write(Data("Could not seed default config: \(error)\n".utf8)) }
    }

    private static func bundledDefaultConfig() -> Data? {
        guard let url = Bundle.main.url(forResource: "default-items", withExtension: "json") else { return nil }
        return try? Data(contentsOf: url)
    }

    private static let builtInDefaultConfig = """
    {
      "items": [
        { "type": "mediaControls", "align": "center" },
        { "type": "clock", "format": "HH:mm", "align": "right" },
        { "type": "battery", "align": "right" }
      ]
    }
    """

    private func loadAndApplyConfig() {
        switch loader.loadBarConfig() {
        case .success(let config):
            TouchBarController.shared.reload(config)
            promptForAccessibilityIfNeeded(config.items)
        case .failure(let error):
            FileHandle.standardError.write(Data("Config error: \(error)\n".utf8))
            TouchBarController.shared.reload(items: fallbackItems(configPath: loader.fileURL.path))
        }
    }

    private func startWatchingConfig() {
        let watcher = ConfigWatcher(url: loader.fileURL) { [weak self] in
            DispatchQueue.main.async {
                self?.loadAndApplyConfig()
                EditorWindowController.shared.currentModel?.noteDiskChanged()
            }
        }
        watcher.start()
        self.watcher = watcher
    }

    /// Prompt for Accessibility at most once per launch, and only when the loaded config actually
    /// contains an action that needs it — routed through the shared `permissionGate` for parity
    /// with the other toys (its `ensure` no-ops when already granted).
    private func promptForAccessibilityIfNeeded(_ items: [Item]) {
        guard !Self.didPromptForAccessibility, requiresAccessibility(items) else { return }
        Self.didPromptForAccessibility = true
        _ = permissionGate?.ensure(permissionRequirements)
    }
}

// MARK: ToyStoredSettingsProviding

extension TouchBarToy: ToyStoredSettingsProviding {
    /// While the toy is off: the editor and the config file work on disk alone (seeded first, as
    /// `activate()` would), and edits apply when it is switched on. No bar is up, so no Reload.
    static func makeStoredSettingsView() -> AnyView {
        AnyView(TouchBarSettingsView(
            onEdit: {
                seedDefaultConfig(ConfigLoader())
                EditorWindowController.shared.show()
            },
            onOpenConfig: {
                let loader = ConfigLoader()
                seedDefaultConfig(loader)
                NSWorkspace.shared.open(loader.fileURL)
            },
            onReload: nil
        ))
    }
}

/// Settings sections for the Touch Bar toy: quick actions and why some actions need Accessibility,
/// as grouped rows like the system's own settings panes. The pane's header shows the rest.
private struct TouchBarSettingsView: View {
    let onEdit: () -> Void
    let onOpenConfig: () -> Void
    /// Nil while the toy is off: there is no bar to reload.
    let onReload: (() -> Void)?

    var body: some View {
        Section {
            LabeledContent("Layout") {
                Button("Edit Touch Bar…", action: onEdit)
            }
            LabeledContent("Config file") {
                HStack(spacing: 8) {
                    Button("Open", action: onOpenConfig)
                    if let onReload { Button("Reload", action: onReload) }
                }
            }
        } footer: {
            Text("Design the bar's widgets in the editor. Actions that send keystrokes need "
                 + "Accessibility permission, and the bar pauses when nobody can see it — screen "
                 + "asleep, locked, or the lid closed.")
        }
    }
}
