import Foundation

// Rebindable toy shortcuts: how a key is named and saved, what a saved choice resolves to, and
// which keys Tinker refuses. `ToyManager` owns the live bindings (resolve, claim, conflicts); this
// file is the pure part it builds on.

// MARK: Key names

extension KeyCombo {
    /// The key's printed name on a US (ANSI) keyboard, as macOS menus show it: "K", "F5", "←",
    /// "Space". Layout-independent keys (arrows, F-keys, Return) have the same name everywhere; for
    /// a character key the app layer prefers the current layout's character, since the key code
    /// names a position, and falls back to this. Unknown codes read "Key 105".
    public var keyName: String { Self.name(forKeyCode: keyCode) }

    /// Modifiers then key, the way a menu prints a shortcut: "⌥⌘K".
    public var displayString: String { modifierSymbols + keyName }

    /// `name(forKeyCode:)`, split so the app can put a layout's character in between: the name of a
    /// key that means the same on every layout (F-keys, arrows, Return, Space, keypad operators),
    /// or nil for a character key.
    public static func layoutIndependentName(forKeyCode keyCode: UInt16) -> String? {
        if let n = functionKeyNumber[keyCode] { return "F\(n)" }
        return specialKeyNames[keyCode]
    }

    /// The US-ANSI (or ISO/JIS extra) character printed on a character key, or nil.
    public static func ansiCharacter(forKeyCode keyCode: UInt16) -> String? { ansiCharacters[keyCode] }

    /// The key's name: layout-independent name, else its ANSI character, else "Key <code>".
    public static func name(forKeyCode keyCode: UInt16) -> String {
        layoutIndependentName(forKeyCode: keyCode) ?? ansiCharacter(forKeyCode: keyCode) ?? "Key \(keyCode)"
    }

    /// F1–F20. They are the only keys Tinker binds without ⌘, ⌥ or ⌃: nothing types with them.
    public var isFunctionKey: Bool { Self.functionKeyNumber[keyCode] != nil }

    /// True for ⇧, ⌃, ⌥, ⌘, Fn and Caps Lock themselves: never a shortcut's key.
    public var isModifierKey: Bool { (0x36...0x3F).contains(keyCode) }

    /// Whether Tinker may claim this system-wide. A global hotkey swallows its keystroke in every
    /// app, so it needs ⌘, ⌥ or ⌃ (⇧ alone would eat capital letters); a function key may go bare.
    public var isUsableAsGlobalHotkey: Bool {
        guard !isModifierKey else { return false }
        return isFunctionKey || !modifiers.isDisjoint(with: [.command, .option, .control])
    }

    // kVK_* values from Carbon's Events.h (TinkerCore doesn't import Carbon).
    private static let functionKeyNumber: [UInt16: Int] = [
        0x7A: 1, 0x78: 2, 0x63: 3, 0x76: 4, 0x60: 5, 0x61: 6, 0x62: 7, 0x64: 8, 0x65: 9, 0x6D: 10,
        0x67: 11, 0x6F: 12, 0x69: 13, 0x6B: 14, 0x71: 15, 0x6A: 16, 0x40: 17, 0x4F: 18, 0x50: 19,
        0x5A: 20,
    ]

    private static let specialKeyNames: [UInt16: String] = [
        0x24: "↩", 0x30: "⇥", 0x31: "Space", 0x33: "⌫", 0x35: "⎋", 0x75: "⌦",
        0x73: "↖", 0x77: "↘", 0x74: "⇞", 0x79: "⇟", 0x72: "Help",
        0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑",
        0x4C: "⌤", 0x47: "⌧",
        0x48: "Volume Up", 0x49: "Volume Down", 0x4A: "Mute",
        // Keypad keys print like their main-row twins, so name them apart.
        0x41: "Keypad .", 0x43: "Keypad *", 0x45: "Keypad +", 0x4B: "Keypad /", 0x4E: "Keypad -",
        0x51: "Keypad =", 0x52: "Keypad 0", 0x53: "Keypad 1", 0x54: "Keypad 2", 0x55: "Keypad 3",
        0x56: "Keypad 4", 0x57: "Keypad 5", 0x58: "Keypad 6", 0x59: "Keypad 7", 0x5B: "Keypad 8",
        0x5C: "Keypad 9",
    ]

    private static let ansiCharacters: [UInt16: String] = [
        0x00: "A", 0x01: "S", 0x02: "D", 0x03: "F", 0x04: "H", 0x05: "G", 0x06: "Z", 0x07: "X",
        0x08: "C", 0x09: "V", 0x0B: "B", 0x0C: "Q", 0x0D: "W", 0x0E: "E", 0x0F: "R", 0x10: "Y",
        0x11: "T", 0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4", 0x16: "6", 0x17: "5", 0x18: "=",
        0x19: "9", 0x1A: "7", 0x1B: "-", 0x1C: "8", 0x1D: "0", 0x1E: "]", 0x1F: "O", 0x20: "U",
        0x21: "[", 0x22: "I", 0x23: "P", 0x25: "L", 0x26: "J", 0x27: "'", 0x28: "K", 0x29: ";",
        0x2A: "\\", 0x2B: ",", 0x2C: "/", 0x2D: "N", 0x2E: "M", 0x2F: ".", 0x32: "`",
        0x0A: "§", 0x5D: "¥", 0x5E: "_", 0x5F: "Keypad ,",
    ]
}

// MARK: Storage

extension KeyCombo {
    /// How a combo is saved in defaults: modifier names in ⌃⌥⇧⌘ order, then the decimal key code,
    /// joined by "+". ⌥⌘K is "option+command+40". Readable in `defaults read`, and a key code (not a
    /// character), so it names the same physical key on every layout.
    public var storageString: String {
        var parts: [String] = []
        for (flag, name) in Self.modifierNames where modifiers.contains(flag) { parts.append(name) }
        parts.append(String(keyCode))
        return parts.joined(separator: "+")
    }

    /// Parses `storageString`. Nil for anything else: an unknown or repeated modifier, a missing
    /// or non-decimal key code, or modifiers out of order.
    public init?(storageString: String) {
        let parts = storageString.split(separator: "+", omittingEmptySubsequences: false)
        guard let last = parts.last, !last.isEmpty, last.allSatisfy(\.isASCII),
              last.allSatisfy(\.isNumber), let code = UInt16(last) else { return nil }
        var modifiers: Modifiers = []
        var next = Self.modifierNames.startIndex
        for part in parts.dropLast() {
            guard let found = Self.modifierNames[next...].firstIndex(where: { $0.name == part }) else { return nil }
            modifiers.insert(Self.modifierNames[found].flag)
            next = found + 1
        }
        self.init(keyCode: code, modifiers: modifiers)
    }

    private static let modifierNames: [(flag: Modifiers, name: String)] = [
        (.control, "control"), (.option, "option"), (.shift, "shift"), (.command, "command"),
    ]
}

/// Identifies one declared toy shortcut.
public struct ShortcutRef: Hashable, Sendable, CustomStringConvertible {
    public let toyId: String
    public let shortcutId: String

    public init(toyId: String, shortcutId: String) {
        self.toyId = toyId; self.shortcutId = shortcutId
    }

    /// The id presses are reported under: "<toyId>/<shortcutId>".
    public var globalId: String { HotkeyRouter.globalId(toyId: toyId, shortcutId: shortcutId) }

    /// Where the user's choice is saved: "toy.<toyId>.shortcut.<shortcutId>". Absent means the
    /// declared default.
    public var storageKey: String { "toy.\(toyId).shortcut.\(shortcutId)" }

    public var description: String { globalId }
}

/// A user's choice for one shortcut, saved at `ShortcutRef.storageKey`. No saved value means
/// "the toy's default", so a toy that changes its default moves everyone who never chose.
public enum ShortcutOverride: Equatable, Sendable {
    /// Bound to this key instead of the default.
    case key(KeyCombo)
    /// Deliberately unbound, even though the toy declares a default.
    case unbound

    /// The saved spelling of `.unbound`.
    public static let unboundStorageString = "none"

    public init?(storageString: String) {
        if storageString == Self.unboundStorageString { self = .unbound; return }
        guard let key = KeyCombo(storageString: storageString) else { return nil }
        self = .key(key)
    }

    public var storageString: String {
        switch self {
        case .key(let key): return key.storageString
        case .unbound: return Self.unboundStorageString
        }
    }

    /// The key a shortcut is bound to: the override's, else the default. Nil means unbound.
    public static func resolve(_ override: ShortcutOverride?, default defaultKey: KeyCombo?) -> KeyCombo? {
        switch override {
        case .key(let key): return key
        case .unbound: return nil
        case nil: return defaultKey
        }
    }

    /// What to save so that a shortcut resolves to `key`: nil (save nothing) when that is the
    /// default, so the saved choice never pins a value the toy would give anyway.
    public static func storing(_ key: KeyCombo?, default defaultKey: KeyCombo?) -> ShortcutOverride? {
        if key == defaultKey { return nil }
        return key.map(ShortcutOverride.key) ?? .unbound
    }
}

/// Why `ToyManager.setBinding` or `resetBinding` refused a key. Nothing changes on a refusal.
public enum ShortcutRefusal: Equatable, Sendable {
    /// Another Tinker shortcut already has this key, whether or not its toy is on (switching it on
    /// would otherwise fail to claim the key).
    case taken(KeyCombo, by: ShortcutRef)
    /// No ⌘, ⌥ or ⌃, and not a function key: see `KeyCombo.isUsableAsGlobalHotkey`.
    case needsModifier(KeyCombo)
    /// No registered toy declares this shortcut.
    case unknownShortcut(ShortcutRef)
    /// The shortcut is a fixed key (`ToyShortcutSpec.isFixed`): it can't be changed or cleared.
    case fixed(ShortcutRef)
}
