import AppKit
import TinkerCore

/// Empty Trash…: ask Finder how many items are in the Trash, confirm, then empty it. Both Finder
/// calls go through `ScriptRunner` off the main thread; the confirmation is scheduled through the
/// run loop rather than straight from a `DispatchQueue.main.async` callback, so its modal loop
/// doesn't stop other main-queue work (notifications, the HUD) from running while it's up — the
/// same fix `KillPort.decide` uses for its own confirmation.
@MainActor
enum QuickActionsTrash {
    nonisolated private static let countScript = "tell application \"Finder\" to count items of trash"
    nonisolated private static let emptyScript = "tell application \"Finder\" to empty trash"

    /// True from the moment a press starts counting the Trash until the confirm/empty sequence
    /// ends (cancelled, already empty, or emptied); a second press meanwhile is a no-op instead of
    /// stacking a second modal confirmation — the same guard `KillPort.busy` gives a port mid-press.
    private static var busy = false

    nonisolated static func run() {
        guard MainActor.assumeIsolated({ !busy }) else { return }
        MainActor.assumeIsolated { busy = true }
        DispatchQueue.global(qos: .userInitiated).async {
            guard let raw = ScriptRunner.runAppleScript(countScript, label: "quick-actions trash count"),
                  let count = Int(raw) else {
                Task { @MainActor in
                    busy = false
                    QuickActionsHUDPresenter.show(.automationNeeded(for: "check the Trash"))
                }
                return
            }
            DispatchQueue.main.async {
                RunLoop.main.perform(inModes: [.common]) {
                    MainActor.assumeIsolated { proceed(itemCount: count) }
                }
            }
        }
    }

    private static func proceed(itemCount: Int) {
        guard itemCount > 0 else {
            busy = false
            QuickActionsHUDPresenter.show(.trashAlreadyEmpty())
            return
        }
        let prompt = QuickActionsText.emptyTrashPrompt(itemCount: itemCount)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = prompt.title
        alert.informativeText = prompt.message
        let emptyButton = alert.addButton(withTitle: "Empty Trash")
        // Marked destructive so Return can't fire it (checked on 27), the way KillPort.ask marks
        // "Force Quit" — a stray Return here would erase the Trash for good.
        emptyButton.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else {
            busy = false
            return
        }
        empty(itemCount: itemCount)
    }

    nonisolated private static func empty(itemCount: Int) {
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = ScriptRunner.runAppleScript(emptyScript, label: "quick-actions empty trash") != nil
            Task { @MainActor in
                busy = false
                QuickActionsHUDPresenter.show(
                    ok ? .trashEmptied(itemCount: itemCount) : .automationNeeded(for: "empty the Trash"))
            }
        }
    }
}
