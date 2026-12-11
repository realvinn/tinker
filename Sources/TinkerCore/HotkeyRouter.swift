import Foundation

/// Claims system-wide key bindings. The app backs it with Carbon `RegisterEventHotKey`; tests use
/// a fake. `ToyManager` claims a toy's shortcuts when the toy is enabled and releases them when it
/// is disabled, so a switched-off toy holds no key.
public protocol HotkeyRegistrar: AnyObject {
    /// Binds `key` system-wide; presses are reported under `globalId`, and the keystroke no
    /// longer reaches the focused app. Re-registering a `globalId` replaces its old binding.
    /// Returns false when the key can't be bound (e.g. another toy already bound it).
    @discardableResult
    func register(globalId: String, key: KeyCombo) -> Bool
    /// Releases the binding for `globalId`. Unknown ids are ignored.
    func unregister(globalId: String)
}

/// Maps a global shortcut identity (`"<toyId>/<shortcutId>"`) to a live toy and dispatches the
/// press. A disabled toy has no instance, so its presses go nowhere (and its keys are released).
public final class HotkeyRouter {
    /// Weak: the hotkey centre keeps the router, and the manager keeps the hotkey centre.
    private weak var manager: ToyManager?
    public init(manager: ToyManager) { self.manager = manager }

    public static func globalId(toyId: String, shortcutId: String) -> String { "\(toyId)/\(shortcutId)" }
    public func globalId(toyId: String, shortcutId: String) -> String {
        Self.globalId(toyId: toyId, shortcutId: shortcutId)
    }

    /// Splits at the first "/" (a shortcut id may contain more). Nil when either half is empty.
    public static func parse(_ globalId: String) -> (toyId: String, shortcutId: String)? {
        let parts = globalId.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return (String(parts[0]), String(parts[1]))
    }

    public func route(globalId: String) {
        guard let (toyId, shortcutId) = Self.parse(globalId),
              let toy = manager?.toy(id: toyId) else { return }
        toy.handleShortcut(id: shortcutId)
    }

    /// The key of `globalId` came back up. Only the toy that is on hears it.
    public func routeRelease(globalId: String) {
        guard let (toyId, shortcutId) = Self.parse(globalId),
              let toy = manager?.toy(id: toyId) else { return }
        toy.handleShortcutRelease(id: shortcutId)
    }
}
