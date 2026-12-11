import AppKit
import TinkerCore
import TouchBarCore

enum ActionDispatcher {
    /// Set once at launch (`AppDelegate`), so a "Tinker shortcut" button can reach the toy it
    /// names — and the editor's picker can list every toy's shortcuts. Weak: nothing here should
    /// keep the manager alive past the app's own life.
    static weak var toyManager: ToyManager?

    /// Maps a decoded config action onto the work it performs. Always returns a closure,
    /// so callers never have to reason about nil.
    static func closure(for action: Action) -> () -> Void {
        switch action {
        case .hidKey(let key):
            // Touch Bar actions fire on the main thread.
            return { MainActor.assumeIsolated { KeyPress.postHID(key) } }

        case .keyPress(let keyCode, let modifiers):
            return { KeyPress.postKeyCode(keyCode, modifiers: modifiers) }

        case .shellScript(let source):
            return { ScriptRunner.runShellDetached(source) }

        case .appleScript(let source):
            return { ScriptRunner.runAppleScriptDetached(source) }

        case .openUrl(let string):
            return {
                guard let url = URL(string: string) else {
                    FileHandle.standardError.write(Data("Invalid url: \(string)\n".utf8))
                    return
                }
                NSWorkspace.shared.open(url)
            }

        case .openApp(let target):
            return {
                switch target {
                case .bundleId(let bundleId):
                    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else {
                        FileHandle.standardError.write(Data("No app for bundle id: \(bundleId)\n".utf8))
                        return
                    }
                    NSWorkspace.shared.openApplication(at: url, configuration: .init())
                case .path(let path):
                    NSWorkspace.shared.openApplication(
                        at: URL(fileURLWithPath: path),
                        configuration: .init()
                    )
                }
            }

        case .toggleApp(let target):
            return { AppToggle.toggle(target) }

        case .browserMedia(let command, let browser):
            return { BrowserMedia.perform(command, browser: browser) }

        case .typeText(let text, let pressEnter):
            return { KeyPress.type(text, pressEnter: pressEnter) }

        case .killPort(let port, let confirm, let force):
            // Touch Bar actions fire on the main thread.
            return { MainActor.assumeIsolated { KillPort.run(port: port, confirm: confirm, force: force) } }

        case .toyShortcut(let toyId, let shortcutId):
            return { MainActor.assumeIsolated { dispatchToyShortcut(toyId: toyId, shortcutId: shortcutId) } }

        case .unknown(let name):
            return {
                FileHandle.standardError.write(Data("Ignoring unknown action: \(name)\n".utf8))
            }
        }
    }

    /// Convenience for optional actions (an item may have no `tap`).
    static func closure(for action: Action?) -> (() -> Void)? {
        action.map { closure(for: $0) }
    }

    /// Runs a `.toyShortcut` action: forwards to the named toy while it's on, or shows a HUD saying
    /// why nothing happened instead of failing silently — an unregistered toy id (a hand-edited
    /// config, or one from a Tinker version that dropped it) and a switched-off one look the same
    /// to whoever tapped the button.
    @MainActor
    private static func dispatchToyShortcut(toyId: String, shortcutId: String) {
        guard let manager = toyManager else { return }
        let descriptor = manager.descriptor(id: toyId)
        if descriptor != nil, let toy = manager.toy(id: toyId) {
            toy.handleShortcut(id: shortcutId)
            return
        }
        GlassHUD.shared.show(
            symbol: descriptor?.metadata.symbol ?? "questionmark.circle",
            title: "\(descriptor?.metadata.name ?? toyId) Is Off",
            subtitle: "Switch it on in the Tinker menu, under Toys")
    }

    /// The first registered shortcut, in registration order — a valid, non-blank starting value
    /// for a fresh "Tinker shortcut" action, so its picker never opens on an empty selection when
    /// at least one toy declares a shortcut.
    static func firstToyShortcutAction() -> Action? {
        guard let descriptor = toyManager?.descriptors.first(where: { !$0.shortcuts.isEmpty }),
              let shortcut = descriptor.shortcuts.first
        else { return nil }
        return .toyShortcut(toyId: descriptor.id, shortcutId: shortcut.id)
    }
}
