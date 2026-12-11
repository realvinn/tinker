import Foundation

/// Window Layout's saved choices, on disk (`WindowLayoutSettingsStore`) so they stay editable
/// while the toy is off and every press reads the latest.
public struct WindowLayoutSettings: Equatable, Sendable {
    /// Points between a window and the screen's edges, and between two tiles that meet: 0 to 16.
    public var gap: Int
    /// The margin "Almost maximise" leaves on every side, 0 to 100 points.
    public var almostMaximiseInset: Int
    /// Whether each layout is named in a brief HUD. Problems (full screen, no window, a window that
    /// will not move) are always shown.
    public var showsFeedback: Bool

    public static let defaultAlmostMaximiseInset = 24

    public init(gap: Int = 0, almostMaximiseInset: Int = WindowLayoutSettings.defaultAlmostMaximiseInset,
                showsFeedback: Bool = true) {
        self.gap = WindowGeometry.clampedGap(gap)
        self.almostMaximiseInset = min(max(almostMaximiseInset, 0), WindowGeometry.maxAlmostInset)
        self.showsFeedback = showsFeedback
    }
}

/// Persists `WindowLayoutSettings` through the `KeyValueStore` seam, under `window-layout.*`. A
/// missing value falls back to its default, an out-of-range one is clamped.
public final class WindowLayoutSettingsStore {
    private let store: KeyValueStore
    public init(store: KeyValueStore) { self.store = store }

    static let gapKey = "window-layout.gap"
    static let almostInsetKey = "window-layout.almostMaximiseInset"
    static let feedbackKey = "window-layout.showsFeedback"

    public func load() -> WindowLayoutSettings {
        let d = WindowLayoutSettings()
        return WindowLayoutSettings(
            gap: store.float(forKey: Self.gapKey).map(Self.whole) ?? d.gap,
            almostMaximiseInset: store.float(forKey: Self.almostInsetKey).map(Self.whole) ?? d.almostMaximiseInset,
            showsFeedback: store.bool(forKey: Self.feedbackKey) ?? d.showsFeedback)
    }

    public func save(_ settings: WindowLayoutSettings) {
        store.setFloat(Float(settings.gap), forKey: Self.gapKey)
        store.setFloat(Float(settings.almostMaximiseInset), forKey: Self.almostInsetKey)
        store.setBool(settings.showsFeedback, forKey: Self.feedbackKey)
    }

    private static func whole(_ value: Float) -> Int { value.isFinite ? Int(value.rounded()) : 0 }
}

/// The shortcuts "Use Recommended Shortcuts" binds: ⌃⌥ with arrows for the halves, U I J K for the
/// corners, D F G for the thirds, E T for the two-thirds, Return for maximise. ⌃⌥ never
/// collides with Tinker's own defaults (⌥⌘ letters, ⌃⌥⌘ for audio) nor with macOS's tiling keys,
/// which are fn-⌃ (the key code table has no fn, and nothing here uses it).
public enum WindowLayoutPreset {
    private static let ctrlOpt: KeyCombo.Modifiers = [.control, .option]
    private static let ctrlOptShift: KeyCombo.Modifiers = [.control, .option, .shift]

    /// Every action's recommended key, in the actions' own order. Key codes are Carbon's `kVK_*`.
    public static let bindings: [(action: WindowLayoutAction, key: KeyCombo)] = [
        (.leftHalf, KeyCombo(keyCode: 0x7B, modifiers: ctrlOpt)),
        (.rightHalf, KeyCombo(keyCode: 0x7C, modifiers: ctrlOpt)),
        (.topHalf, KeyCombo(keyCode: 0x7E, modifiers: ctrlOpt)),
        (.bottomHalf, KeyCombo(keyCode: 0x7D, modifiers: ctrlOpt)),
        (.topLeft, KeyCombo(keyCode: 0x20, modifiers: ctrlOpt)),       // U
        (.topRight, KeyCombo(keyCode: 0x22, modifiers: ctrlOpt)),      // I
        (.bottomLeft, KeyCombo(keyCode: 0x26, modifiers: ctrlOpt)),    // J
        (.bottomRight, KeyCombo(keyCode: 0x28, modifiers: ctrlOpt)),   // K
        (.leftThird, KeyCombo(keyCode: 0x02, modifiers: ctrlOpt)),     // D
        (.centreThird, KeyCombo(keyCode: 0x03, modifiers: ctrlOpt)),   // F
        (.rightThird, KeyCombo(keyCode: 0x05, modifiers: ctrlOpt)),    // G
        (.leftTwoThirds, KeyCombo(keyCode: 0x0E, modifiers: ctrlOpt)), // E
        (.rightTwoThirds, KeyCombo(keyCode: 0x11, modifiers: ctrlOpt)),// T
        (.maximise, KeyCombo(keyCode: 0x24, modifiers: ctrlOpt)),      // Return
        (.almostMaximise, KeyCombo(keyCode: 0x24, modifiers: ctrlOptShift)),
        (.centre, KeyCombo(keyCode: 0x08, modifiers: ctrlOpt)),        // C
        (.restore, KeyCombo(keyCode: 0x33, modifiers: ctrlOpt)),       // Delete
        (.nextDisplay, KeyCombo(keyCode: 0x7C, modifiers: ctrlOptShift)),
        (.previousDisplay, KeyCombo(keyCode: 0x7B, modifiers: ctrlOptShift)),
    ]

    public static func key(for action: WindowLayoutAction) -> KeyCombo? {
        bindings.first { $0.action == action }?.key
    }

    /// The same table as `ShortcutPreset` entries (a layout's shortcut id is its raw value), for
    /// Settings' "Use Recommended Shortcuts".
    public static var recommended: [ShortcutPreset.Entry] {
        bindings.map { ShortcutPreset.Entry(shortcutId: $0.action.rawValue, key: $0.key) }
    }
}
