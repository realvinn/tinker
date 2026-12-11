import Foundation

/// The text-editing keys every Mac text field takes: ⌘Z ⇧⌘Z ⌘X ⌘C ⌘V ⌘A. AppKit's field editor
/// gets them from the Edit menu's key equivalents, not from the key press itself, so a text field
/// in a panel shown while Tinker is an accessory app (no main menu, see `MainMenu`) took none of
/// them. Such a panel maps the key here and sends the action to its field itself
/// (`EditKeyEquivalents` in the app layer).
///
/// Matched by character, as a menu's key equivalent is, not by key position: on a Dvorak layout
/// ⌘C is wherever that layout puts C.
public enum EditKeyCommand: Equatable, Sendable, CaseIterable {
    case undo, redo, cut, copy, paste, selectAll

    /// - Parameters:
    ///   - characters: what the key types with its modifiers (`NSEvent.characters`). With ⌘ held
    ///     the system reports the Latin letter even on a non-Latin layout, and the QWERTY one on
    ///     "Dvorak – QWERTY ⌘", so it is tried first.
    ///   - unmodified: `NSEvent.charactersIgnoringModifiers`, the fallback.
    /// Nil for any other key or modifier set: ⌥⌘V and ⌃⌘C are somebody else's shortcuts.
    public static func command(characters: String?, unmodified: String?,
                               modifiers: KeyCombo.Modifiers) -> EditKeyCommand? {
        guard modifiers == [.command] || modifiers == [.command, .shift] else { return nil }
        let shifted = modifiers.contains(.shift)
        for candidate in [characters, unmodified] {
            guard let key = candidate?.lowercased(), key.count == 1 else { continue }
            switch (key, shifted) {
            case ("z", false): return .undo
            case ("z", true): return .redo
            case ("x", false): return .cut
            case ("c", false): return .copy
            case ("v", false): return .paste
            case ("a", false): return .selectAll
            default: continue
            }
        }
        return nil
    }
}
