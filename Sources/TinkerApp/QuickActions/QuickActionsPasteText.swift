import AppKit
import TinkerCore

/// Paste as Plain Text: pastes the clipboard's plain text into whatever app is in front, then
/// puts the clipboard back as it was, formatting and all (`TransientPaste`, which also keeps the
/// half-second swap out of clipboard histories). Posting a synthetic ⌘V needs Accessibility,
/// requested (not just checked) before touching the pasteboard at all, the way AutoClicker and
/// Always on Top gate on `ensure` at the point of use.
@MainActor
enum QuickActionsPasteText {
    static func run(permissionGate: PermissionGate?) {
        guard let gate = permissionGate, gate.ensure([.accessibility]) else {
            QuickActionsHUDPresenter.show(.accessibilityNeeded(for: "paste as plain text"))
            return
        }
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        TransientPaste.paste(text)
    }
}
