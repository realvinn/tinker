import Foundation

/// Dictation's saved choices. Insertion happens once, when the dictation ends (not word by word
/// as you speak): the recogniser keeps revising its latest words, and a key event typed into
/// another app can't be taken back, so typing live would leave the revisions as stray text. The
/// live words are in the pill instead.
public struct DictationSettings: Equatable, Sendable {
    /// Paste through the clipboard (restoring it afterwards) instead of typing key by key. Faster
    /// for long text, and the way into the few apps that ignore typed Unicode.
    public var pasteInstead: Bool
    /// The speech server's WebSocket address (`wss://host/stream`). Empty until the person sets one.
    public var serverAddress: String

    public init(pasteInstead: Bool = false, serverAddress: String = "") {
        self.pasteInstead = pasteInstead
        self.serverAddress = serverAddress
    }
}

/// Persists `DictationSettings` through the `KeyValueStore` seam, under `dictation.*`. Earlier
/// versions also saved a language (`dictation.language`) and an engine choice (`dictation.engine`)
/// for the recognition that ran on this Mac; nothing reads those keys now, and nothing removes them.
public final class DictationSettingsStore {
    private let store: KeyValueStore
    public init(store: KeyValueStore) { self.store = store }

    static let pasteKey = "dictation.pasteInstead"
    static let serverKey = "dictation.serverAddress"

    public func load() -> DictationSettings {
        let defaults = DictationSettings()
        return DictationSettings(pasteInstead: store.bool(forKey: Self.pasteKey) ?? defaults.pasteInstead,
                                 serverAddress: store.string(forKey: Self.serverKey) ?? defaults.serverAddress)
    }

    public func save(_ settings: DictationSettings) {
        store.setBool(settings.pasteInstead, forKey: Self.pasteKey)
        let address = settings.serverAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        store.setString(address.isEmpty ? nil : address, forKey: Self.serverKey)
    }
}

/// The shortcut ids Dictation declares and the keys "Use Recommended Shortcuts" binds. They follow
/// Tinker's ⌃⌥⌘ habit (Sound Devices, Per-App Audio) and avoid every system shortcut that uses ⌃⌥⌘.
public enum DictationShortcuts {
    public static let toggle = "toggle"
    public static let hold = "hold"
    /// Registered only while a dictation runs, never as a user binding.
    public static let cancel = "cancel"

    /// kVK_ANSI_D and kVK_Space.
    public static let recommended: [ShortcutPreset.Entry] = [
        ShortcutPreset.Entry(shortcutId: toggle, key: KeyCombo(keyCode: 0x02, modifiers: [.control, .option, .command])),
        ShortcutPreset.Entry(shortcutId: hold, key: KeyCombo(keyCode: 0x31, modifiers: [.control, .option, .command])),
    ]
}
