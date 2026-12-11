import AppKit
import CoreGraphics
import os
import TinkerCore

private let log = Logger(subsystem: "dev.tinker.app", category: "dictation")

/// Puts the finished text where the cursor is: typed as synthetic Unicode key events, or pasted
/// through the clipboard when the setting says so (`TransientPaste`: the clipboard is put back,
/// and the borrowed text is marked so clipboard histories leave it out). Both post events to the
/// frontmost app, so both need Accessibility, asked for here at the moment of first use; without
/// it the text goes on the clipboard to stay, as a copy the person can paste, and the HUD says so.
@MainActor
enum DictationInserter {
    enum Outcome: Equatable {
        case typed
        case pasted
        /// No Accessibility: the text is on the clipboard.
        case copied
    }

    /// Inserts `text`. Typing posts to a utility queue, a few events at a time with a short gap, so a
    /// long dictation neither blocks the main thread nor floods the app.
    static func insert(_ text: String, paste: Bool, permissionGate: PermissionGate?) async -> Outcome {
        guard let gate = permissionGate, gate.ensure([.accessibility]) else {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            // Left on the clipboard to stay: the continuation's leading space would only be in the way.
            pasteboard.setString(DictationText.forPasting(text).trimmingCharacters(in: .whitespaces), forType: .string)
            return .copied
        }
        await modifiersReleased()
        if paste {
            TransientPaste.paste(DictationText.forPasting(text))
            return .pasted
        }
        let chunks = DictationText.chunks(of: DictationText.forTyping(text))
        await Task.detached(priority: .userInitiated) { type(chunks) }.value
        return .typed
    }

    /// The shortcut that ended the dictation may still be down. Synthetic events can pick up the
    /// physical modifier state, which would turn typing into shortcuts, so wait (up to a second) for
    /// ⌘ ⌥ ⌃ ⇧ to be let go. Held longer, the events carry no flags of their own anyway.
    private static func modifiersReleased() async {
        let held: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        for _ in 0..<33 {
            if NSEvent.modifierFlags.intersection(held).isEmpty { return }
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    /// One keyDown/keyUp pair per chunk, each carrying the chunk as its Unicode string.
    nonisolated private static func type(_ chunks: [String]) {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return }
        for chunk in chunks {
            let units = Array(chunk.utf16)
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else { continue }
            for event in [down, up] {
                event.flags = []
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            }
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            usleep(3_000)
        }
        log.debug("typed \(chunks.count, privacy: .public) chunks")
    }
}
