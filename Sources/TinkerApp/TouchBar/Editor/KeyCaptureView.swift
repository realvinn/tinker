import AppKit
import SwiftUI
import TouchBarCore

/// "Click, then press the keys you want" — replaces typing a raw macOS virtual keycode into a
/// number field. Wraps a tiny, invisible, focusable `NSView` that does the actual key capture
/// (SwiftUI has no first-responder `keyDown` hook of its own) behind a normal SwiftUI button, so
/// the visible chrome stays native SwiftUI while AppKit does the listening.
struct KeyCaptureField: View {
    @Binding var keyCode: UInt16
    @Binding var modifiers: [KeyModifier]

    @StateBox private var isListening = false
    @StateBox private var hasCaptured: Bool
    @StateBox private var focusToken = KeyCaptureFocusToken()

    init(keyCode: Binding<UInt16>, modifiers: Binding<[KeyModifier]>) {
        self._keyCode = keyCode
        self._modifiers = modifiers
        // (0, no modifiers) is the "never chosen anything" sentinel: a field freshly wired up
        // to a not-yet-configured action starts here. Anything else — including a value loaded
        // from an existing saved config — is treated as already captured, so opening the editor
        // on a real config shows the true combination immediately instead of lying "idle".
        // Trade-off: a deliberately-bound bare `A` key (keyCode 0, no modifiers) would also read
        // as idle; accepted, since that's a vanishingly unlikely Touch Bar binding.
        let looksUnset = keyCode.wrappedValue == 0 && modifiers.wrappedValue.isEmpty
        self._hasCaptured = StateBox(initialValue: !looksUnset)
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                focusToken.requestFocus()
            } label: {
                Text(label)
                    .frame(minWidth: 130)
            }
            .buttonStyle(.bordered)

            if hasCaptured && !isListening {
                Button("Clear") {
                    keyCode = 0
                    modifiers = []
                    hasCaptured = false
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            // The actual key-listener: zero visual footprint, driven entirely by focusToken and
            // the callbacks below.
            KeyCaptureCatcher(
                token: focusToken,
                onCapture: { code, mods in
                    keyCode = code
                    modifiers = mods
                    hasCaptured = true
                },
                onListeningChange: { listening in
                    isListening = listening
                }
            )
            .frame(width: 1, height: 1)
        }
    }

    private var label: String {
        if isListening { return "Listening…" }
        if hasCaptured { return KeyCombo.label(keyCode: keyCode, modifiers: modifiers) }
        return "Click, then press a key"
    }
}

/// Bridges the SwiftUI button tap to the AppKit responder chain: tapping the button needs to
/// make the hidden catcher view first responder so it starts receiving `keyDown`.
private final class KeyCaptureFocusToken {
    weak var view: NSView?

    func requestFocus() {
        guard let view else { return }
        view.window?.makeFirstResponder(view)
    }
}

/// `NSViewRepresentable` for the invisible key-listening view.
private struct KeyCaptureCatcher: NSViewRepresentable {
    let token: KeyCaptureFocusToken
    let onCapture: (UInt16, [KeyModifier]) -> Void
    let onListeningChange: (Bool) -> Void

    func makeNSView(context: Context) -> KeyCaptureNSView {
        let view = KeyCaptureNSView()
        view.onCapture = onCapture
        view.onListeningChange = onListeningChange
        token.view = view
        return view
    }

    func updateNSView(_ nsView: KeyCaptureNSView, context: Context) {
        nsView.onCapture = onCapture
        nsView.onListeningChange = onListeningChange
    }
}

/// A focusable, otherwise inert `NSView`: it draws nothing, it just accepts first responder and
/// turns `keyDown`/`flagsChanged` into callbacks.
private final class KeyCaptureNSView: NSView {
    var onCapture: ((UInt16, [KeyModifier]) -> Void)?
    var onListeningChange: ((Bool) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onListeningChange?(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onListeningChange?(false) }
        return resigned
    }

    override func keyDown(with event: NSEvent) {
        onCapture?(event.keyCode, KeyCombo.modifiers(from: event.modifierFlags))
        // One key finishes the capture — stop listening so the button shows the result rather
        // than waiting for a second key.
        window?.makeFirstResponder(nil)
    }

    override func flagsChanged(with event: NSEvent) {
        // A modifier held on its own (⌘ alone, etc.) never finalizes a capture by itself — only
        // an actual keyDown does, which is what lets a bare, unmodified key press still record.
        // Overridden (rather than left to the default responder-chain behaviour) purely to
        // swallow the event while listening.
    }
}

/// Formatting for a captured (keyCode, modifiers) pair: canonical storage order for the
/// modifiers array, the standard ⌃⌥⇧⌘ display order, and key names for the keys someone is
/// actually likely to bind.
private enum KeyCombo {
    /// `event.modifierFlags` → the app's `[KeyModifier]`, kept in `KeyModifier.allCases` order
    /// (command, shift, option, control) to match the canonical ordering `ModifierToggles`
    /// already uses elsewhere, so the resulting JSON doesn't churn.
    static func modifiers(from flags: NSEvent.ModifierFlags) -> [KeyModifier] {
        KeyModifier.allCases.filter { modifier in
            switch modifier {
            case .command: return flags.contains(.command)
            case .shift: return flags.contains(.shift)
            case .option: return flags.contains(.option)
            case .control: return flags.contains(.control)
            }
        }
    }

    static func label(keyCode: UInt16, modifiers: [KeyModifier]) -> String {
        glyphs(for: modifiers) + keyName(keyCode)
    }

    /// Display order is always ⌃⌥⇧⌘, independent of the modifiers array's storage order above.
    private static func glyphs(for modifiers: [KeyModifier]) -> String {
        var result = ""
        if modifiers.contains(.control) { result += "⌃" }
        if modifiers.contains(.option) { result += "⌥" }
        if modifiers.contains(.shift) { result += "⇧" }
        if modifiers.contains(.command) { result += "⌘" }
        return result
    }

    private static func keyName(_ keyCode: UInt16) -> String {
        namedKeys[keyCode] ?? "key \(keyCode)"
    }

    /// Friendly names for the keys explicitly called out as "common" (escape, tab, space,
    /// return, delete, arrows) plus the standard US-ANSI letter/digit row — well-known, fixed
    /// virtual keycodes — so an everyday shortcut like ⌘K doesn't show as a bare number. This is
    /// a usability nicety, not a full keymap: punctuation, function keys, numpad, and non-US
    /// layouts still fall back to `"key \(keyCode)"`, which is never empty.
    private static let namedKeys: [UInt16: String] = [
        53: "⎋", 48: "⇥", 49: "Space", 36: "↩", 51: "⌫",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 25: "9", 26: "7", 28: "8", 29: "0",
        31: "O", 32: "U", 34: "I", 35: "P", 37: "L", 38: "J", 40: "K", 45: "N", 46: "M",
    ]
}
