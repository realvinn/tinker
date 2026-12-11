import AppKit
import CPrivateTouchBar
import TouchBarCore

enum KeyPress {
    /// Posts a media/system key as if it came from real hardware, so macOS shows its HUD.
    /// Requires no permissions.
    ///
    /// Display brightness and keyboard backlight are special-cased: their aux-key paths are
    /// ignored on Apple Silicon (measured — volume moves, brightness and illumination do not),
    /// so both are routed to the private clients that do work, with our own Glass HUD standing in
    /// for the system bezel neither one raises. Config files keep using
    /// `{"type":"hidKey","key":"brightnessUp"}` / `"illuminationUp"`.
    @MainActor
    static func postHID(_ key: HIDKey) {
        switch key {
        case .brightnessUp:
            guard BrightnessControl.adjust(by: brightnessStep) else { break }
            return
        case .brightnessDown:
            guard BrightnessControl.adjust(by: -brightnessStep) else { break }
            return
        case .illuminationUp:
            guard KeyboardBrightnessControl.adjust(by: brightnessStep) else { break }
            return
        case .illuminationDown:
            guard KeyboardBrightnessControl.adjust(by: -brightnessStep) else { break }
            return
        default:
            break
        }
        MediaKeyPoster.postAuxKey(key.code)
    }

    /// Posts a regular virtual keycode. Silently does nothing unless the app has been
    /// granted Accessibility (System Settings -> Privacy & Security -> Accessibility).
    static func postKeyCode(_ keyCode: UInt16, modifiers: [KeyModifier] = []) {
        let source = CGEventSource(stateID: .hidSystemState)
        let flags = cgFlags(for: modifiers)

        guard
            let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: true),
            let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(keyCode), keyDown: false)
        else { return }

        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    /// Types a literal string into the frontmost app by posting Unicode key events, optionally
    /// followed by Return (to run a typed command). Like postKeyCode, this needs Accessibility
    /// permission and silently no-ops without it. Each character is sent as its own down/up pair
    /// with the Unicode payload set on a null virtual key — the portable way to inject text that
    /// isn't tied to a physical US-keyboard layout.
    static func type(_ text: String, pressEnter: Bool) {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return }

        for character in text {
            let utf16 = Array(String(character).utf16)
            for keyDown in [true, false] {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: keyDown) else { continue }
                event.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
                event.post(tap: .cghidEventTap)
            }
        }

        if pressEnter {
            let returnKey: CGKeyCode = 36
            CGEvent(keyboardEventSource: source, virtualKey: returnKey, keyDown: true)?.post(tap: .cghidEventTap)
            CGEvent(keyboardEventSource: source, virtualKey: returnKey, keyDown: false)?.post(tap: .cghidEventTap)
        }
    }

    private static func cgFlags(for modifiers: [KeyModifier]) -> CGEventFlags {
        var flags: CGEventFlags = []
        for modifier in modifiers {
            switch modifier {
            case .command: flags.insert(.maskCommand)
            case .shift: flags.insert(.maskShift)
            case .option: flags.insert(.maskAlternate)
            case .control: flags.insert(.maskControl)
            }
        }
        return flags
    }
}

/// The Escape virtual keycode.
let escapeKeyCode: UInt16 = 53
