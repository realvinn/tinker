import AppKit
import TinkerCore

/// Clean Link on Clipboard: reads the pasteboard's text, strips tracking parameters and unwraps a
/// Google redirect (`LinkCleaner`, pure and tested), and writes the result back if anything
/// changed. An empty clipboard, non-URL text and an already-clean URL all read the same HUD, since
/// none of them change anything.
@MainActor
enum QuickActionsCleanLink {
    static func run() {
        let pasteboard = NSPasteboard.general
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else {
            QuickActionsHUDPresenter.show(.linkCleaned(removedCount: 0))
            return
        }
        let result = LinkCleaner.clean(text)
        if result.removedCount > 0 {
            pasteboard.clearContents()
            pasteboard.setString(result.text, forType: .string)
        }
        QuickActionsHUDPresenter.show(.linkCleaned(removedCount: result.removedCount))
    }
}
