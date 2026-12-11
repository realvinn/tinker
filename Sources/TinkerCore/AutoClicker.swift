import Foundation

/// Which mouse button the auto-clicker synthesizes.
public enum ClickButton: String, CaseIterable, Equatable {
    case left, right
}

/// Auto-clicker configuration: the tick interval (always stored clamped to a safe range)
/// and which mouse button to click.
public struct AutoClickerSettings: Equatable {
    public static let minIntervalMs = 10
    public static let maxIntervalMs = 60_000
    public static let defaultIntervalMs = 1000

    public var intervalMs: Int
    public var button: ClickButton

    public init(intervalMs: Int = AutoClickerSettings.defaultIntervalMs, button: ClickButton = .left) {
        self.intervalMs = AutoClickerSettings.clamp(intervalMs)
        self.button = button
    }

    public static func clamp(_ ms: Int) -> Int {
        min(max(ms, minIntervalMs), maxIntervalMs)
    }

    public var interval: TimeInterval { Double(intervalMs) / 1000 }
}

/// Persists `AutoClickerSettings` through the `KeyValueStore` seam (same pattern as `AudioMixerModel`).
/// Missing values fall back to defaults; the returned settings are clamped by the initializer.
public final class AutoClickerSettingsStore {
    private let store: KeyValueStore
    public init(store: KeyValueStore) { self.store = store }

    private let intervalKey = "auto-clicker.intervalMs"
    private let buttonKey = "auto-clicker.button"

    public func load() -> AutoClickerSettings {
        let ms = store.float(forKey: intervalKey).map { Int($0) } ?? AutoClickerSettings.defaultIntervalMs
        let button = store.string(forKey: buttonKey).flatMap(ClickButton.init) ?? .left
        return AutoClickerSettings(intervalMs: ms, button: button)
    }

    public func save(_ settings: AutoClickerSettings) {
        store.setFloat(Float(settings.intervalMs), forKey: intervalKey)
        store.setString(settings.button.rawValue, forKey: buttonKey)
    }
}
