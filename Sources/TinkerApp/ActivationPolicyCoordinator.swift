import AppKit
import TinkerCore

/// Single owner of `NSApp`'s activation policy. Every window that needs the app to be `.regular`
/// (Dock icon + real focus) — the Touch Bar editor, Settings, Eject Helper — acquires here on show
/// and releases on close, so the app is `.regular` while ANY of them is open and returns to
/// `.accessory` only when the last one closes. Anything that brings Tinker forward (re-showing a
/// window, running an alert) goes through `activate()`. The main menu (`MainMenu`) is installed
/// exactly while Tinker is `.regular`.
@MainActor
final class ActivationPolicyCoordinator {
    static let shared = ActivationPolicyCoordinator()
    private var refCount = ActivationRefCount()
    /// Set once at launch; shown while `.regular`.
    var mainMenu: NSMenu?
    private init() {}

    /// A regular window appeared: become `.regular` on the first one, and always bring the app
    /// forward so the new window can take focus from an `.accessory` state.
    func acquireRegular() {
        if refCount.acquire() {
            NSApp.setActivationPolicy(.regular)
            if let mainMenu {
                NSApp.mainMenu = mainMenu
                NSApp.windowsMenu = MainMenu.windowsMenu(of: mainMenu)
            }
        }
        activate()
    }

    /// Bring Tinker forward so its window takes focus. Use this, not `NSApp.activate()`: that is
    /// only a request under cooperative activation, and the system may refuse it (measured on 27:
    /// an accessory app turning regular from a timer stayed behind Finder, 3 runs of 3), leaving
    /// the window behind the frontmost app without focus. `activate(ignoringOtherApps: true)`
    /// still forces activation, and it is only "to be deprecated", so it builds without a warning.
    /// The flag that became a no-op in macOS 14 is `NSRunningApplication`'s
    /// `.activateIgnoringOtherApps` option, not this one.
    func activate() {
        NSApp.activate(ignoringOtherApps: true)
    }

    /// A regular window closed: return to `.accessory` only when it was the last one.
    func releaseRegular() {
        if refCount.release() {
            NSApp.setActivationPolicy(.accessory)
            NSApp.mainMenu = nil
        }
    }
}
