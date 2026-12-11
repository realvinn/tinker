import Foundation
import TinkerCore

/// Dark Mode's toggle: flips System Events' appearance preference through `ScriptRunner`, off the
/// main thread. The first use prompts for Automation (System Events); a denial fails the script
/// silently, so a HUD explains where to allow it. A success shows nothing — the menu's checkmark
/// and the appearance change are feedback enough.
enum QuickActionsDarkMode {
    private static let toggleScript =
        "tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode"

    static func toggle() {
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = ScriptRunner.runAppleScript(toggleScript, label: "quick-actions dark mode") != nil
            guard !ok else { return }
            Task { @MainActor in QuickActionsHUDPresenter.show(.automationNeeded(for: "switch appearance")) }
        }
    }
}
