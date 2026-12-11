import AppKit
import Carbon.HIToolbox
import TinkerCore

extension KeyCombo.Modifiers {
    /// The ⌘ ⌥ ⌃ ⇧ held in an AppKit event. Caps lock, fn and the numeric-pad flag are not part
    /// of a shortcut and are dropped.
    init(_ flags: NSEvent.ModifierFlags) {
        self = []
        if flags.contains(.command) { insert(.command) }
        if flags.contains(.option) { insert(.option) }
        if flags.contains(.control) { insert(.control) }
        if flags.contains(.shift) { insert(.shift) }
    }
}

extension KeyCombo {
    /// How Settings and the menu print a shortcut: modifiers, then the key as the current keyboard
    /// layout labels it. A `KeyCombo` stores a key position, so on AZERTY the ANSI "Q" key reads
    /// "A". Layout-independent keys (F-keys, arrows, Return) use TinkerCore's names, and so does
    /// everything when the layout can't be read (or off the main thread, where Text Input Sources
    /// must not be asked).
    var label: String {
        let key = Self.layoutIndependentName(forKeyCode: keyCode)
            ?? Self.layoutCharacter(forKeyCode: keyCode)
            ?? Self.name(forKeyCode: keyCode)
        return modifierSymbols + key
    }

    /// The character the current ASCII-capable layout types on this key with no modifiers,
    /// uppercased. Text Input Sources are main-thread only.
    static func layoutCharacter(forKeyCode keyCode: UInt16) -> String? {
        guard Thread.isMainThread,
              let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var deadKeyState: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = data.withUnsafeBytes { bytes -> OSStatus in
            guard let layout = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
            return UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeyState,
                                  chars.count, &length, &chars)
        }
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: chars, count: length)
        // Control characters and blanks (a layout that maps the key to nothing printable) fall
        // back to the ANSI name.
        guard text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
              !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return text.uppercased()
    }
}
