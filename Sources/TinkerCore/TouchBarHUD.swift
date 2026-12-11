import Foundation

// The Touch Bar's own on-screen feedback for brightness, keyboard backlight and volume changes:
// what GlassHUD shows when a pan or button moves one of these and macOS raises no HUD of its own
// (see Sources/TinkerApp/TouchBar/Actions/*.swift for the call sites and why).

/// What `GlassHUD` shows after a Touch Bar gesture or button changes display brightness, keyboard
/// backlight or output volume.
public struct TouchBarHUD: Equatable, Sendable {
    public let symbol: String
    public let title: String
    public let subtitle: String?
    /// On a 0…1 bar; nil for no bar.
    public let level: Double?

    public init(symbol: String, title: String, subtitle: String?, level: Double?) {
        self.symbol = symbol; self.title = title; self.subtitle = subtitle; self.level = level
    }

    /// Display brightness, after the one-finger pan or the `brightnessUp`/`brightnessDown` button.
    /// `level` is 0…1, clamped. Only the built-in panel's backlight can be driven, so with another
    /// display connected (`otherDisplays`) the HUD says which screen it changed — otherwise a Mac
    /// docked to an external main display shows a moving bar while the screen in front of you
    /// stays as it was.
    public static func brightness(level: Float, otherDisplays: Bool = false) -> TouchBarHUD {
        let clamped = clampedUnit(level)
        return TouchBarHUD(symbol: clamped > 0 ? "sun.max.fill" : "sun.min.fill", title: "Brightness",
                           subtitle: otherDisplays ? "Built-in Display" : nil, level: Double(clamped))
    }

    /// Keyboard backlight, after the three-finger pan or the `illuminationUp`/`illuminationDown`
    /// button. `level` is 0…1, clamped.
    public static func keyboardBrightness(level: Float) -> TouchBarHUD {
        let clamped = clampedUnit(level)
        return TouchBarHUD(symbol: clamped > 0 ? "light.max" : "light.min", title: "Keyboard Brightness",
                           subtitle: nil, level: Double(clamped))
    }

    /// Output volume, after the two-finger pan. `deviceName` is the default output device's name.
    /// `level` is nil when the device has no settable volume (some HDMI and DisplayPort outputs):
    /// the pan is a no-op, and the HUD says so instead of drawing an empty bar.
    public static func volume(level: Float?, muted: Bool, deviceName: String) -> TouchBarHUD {
        guard let level else {
            return TouchBarHUD(symbol: "speaker.slash", title: "Volume",
                               subtitle: "\(deviceName) has no volume control", level: nil)
        }
        if muted {
            return TouchBarHUD(symbol: "speaker.slash.fill", title: "Volume",
                               subtitle: "\(deviceName) · Muted", level: 0)
        }
        return TouchBarHUD(symbol: speakerSymbol(level), title: "Volume", subtitle: deviceName,
                           level: Double(clampedUnit(level)))
    }

    /// The speaker for a level: waves by thirds of 100%, none at silence. Same thresholds as
    /// `AppAudioHUD.speaker(_:)` (AppAudioShortcuts.swift) — kept as a small local duplicate
    /// rather than a shared helper, since the two HUDs otherwise have nothing in common.
    private static func speakerSymbol(_ volume: Float) -> String {
        switch volume {
        case ...0: return "speaker.fill"
        case ...(1 / 3): return "speaker.wave.1.fill"
        case ...(2 / 3): return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }

    private static func clampedUnit(_ value: Float) -> Float { min(1, max(0, value)) }
}
