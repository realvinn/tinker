import AppKit
import TinkerCore

/// ⌘Z ⇧⌘Z ⌘X ⌘C ⌘V ⌘A for a text field in a panel that is up while Tinker has no main menu.
///
/// A text field never sees those keys as typing: AppKit offers a ⌘ key press to the key window
/// as a key equivalent, then to the main menu, where the Edit menu's items send `copy:`, `paste:`
/// and the rest to the first responder. Tinker has a main menu only while it is a regular app
/// (`MainMenu`, installed by `ActivationPolicyCoordinator` for Settings, the editor and the other
/// real windows). A panel that takes the keyboard while Tinker stays an accessory app, as
/// Clipboard History's picker does so that the app you were in stays in front, has no Edit menu
/// behind it, and its search field could not be pasted into, copied from, selected or undone.
///
/// Such a panel calls `perform(_:in:)` from its `performKeyEquivalent(with:)`. It acts only when
/// the first responder is a text view (a field's editor); everything else is left to the caller.
/// With a main menu present this still runs first and does what the menu item would have.
@MainActor
enum EditKeyEquivalents {
    /// True when `event` was one of the editing keys and the focused text took it.
    static func perform(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard event.type == .keyDown, let text = window.firstResponder as? NSText,
              let command = EditKeyCommand.command(characters: event.characters,
                                                   unmodified: event.charactersIgnoringModifiers,
                                                   modifiers: KeyCombo.Modifiers(event.modifierFlags)) else { return false }
        switch command {
        case .cut: text.cut(nil)
        case .copy: text.copy(nil)
        case .paste: text.paste(nil)
        case .selectAll: text.selectAll(nil)
        // The undo manager the field editor registers its typing with. Nothing to undo is still
        // "handled": the key must not fall through and beep.
        case .undo: if let undo = text.undoManager, undo.canUndo { undo.undo() }
        case .redo: if let undo = text.undoManager, undo.canRedo { undo.redo() }
        }
        return true
    }
}
