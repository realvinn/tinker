import AppKit
import CPrivateTouchBar
import TinkerCore
import TouchBarCore

/// Keyboard backlight, via the private CoreBrightness client (the aux key is ignored on
/// Apple Silicon, like display brightness). Verified live: get 0.635 → set 0.435 → restored.
///
/// Main-thread only: every caller (the bar's three-finger pan, the illuminationUp/Down button,
/// `--diagnose`) already runs there, and `set(_:)` shows the Glass HUD, which is main-actor only.
@MainActor
enum KeyboardBrightnessControl {
    static var isAvailable: Bool { MyKeyboardBrightness.isAvailable() }

    static func current() -> Float? {
        let level = MyKeyboardBrightness.level()
        return level >= 0 ? level : nil
    }

    /// Sets the level with no HUD, for a hold-and-slide that shows its own.
    @discardableResult
    static func setQuietly(_ value: Float) -> Bool {
        MyKeyboardBrightness.setLevel(min(1, max(0, value)))
    }

    @discardableResult
    static func set(_ value: Float) -> Bool {
        let clamped = min(1, max(0, value))
        let ok = MyKeyboardBrightness.setLevel(clamped)
        // Show the on-screen feedback so the change is visible without looking at the keys — the
        // private CoreBrightness client raises none itself, exactly like display brightness.
        if ok {
            let hud = TouchBarHUD.keyboardBrightness(level: clamped)
            GlassHUD.shared.show(symbol: hud.symbol, title: hud.title, subtitle: hud.subtitle, level: hud.level)
        }
        return ok
    }

    /// Moves the backlight by one 1/16 step. Returns false if unavailable.
    @discardableResult
    static func adjust(by delta: Float) -> Bool {
        guard let value = current() else { return false }
        return set(steppedBrightness(from: value, delta: delta))
    }
}
