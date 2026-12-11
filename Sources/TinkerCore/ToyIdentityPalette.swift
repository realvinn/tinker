import Foundation

/// Settings-style tile colours, one per toy id, matched loosely to System Settings' own panes so a
/// long-time System Settings user recognises the grouping at a glance: Touch Bar and General share
/// Keyboard/General's grey, Permissions takes Privacy & Security's blue, Per-App Audio takes
/// Sound's pink/red, Keep Awake a coffee-cup brown. Every colour clears 3:1 contrast for the white
/// glyph on top (the WCAG formula, pinned by a test, not eyeballed), and toys that sit next to one
/// another in Settings' sidebar are kept visibly apart (a test too). An id this table hasn't caught
/// up with gets a neutral grey rather than no tile at all. Plain 0-255 values here so the rules can
/// be tested; the app layer turns them into a SwiftUI `Color`.
public enum ToyIdentityPalette {
    public struct RGB: Equatable, Sendable {
        public let red: Int, green: Int, blue: Int
        public init(_ red: Int, _ green: Int, _ blue: Int) { self.red = red; self.green = green; self.blue = blue }
    }

    public static let byID: [String: RGB] = [
        "general": RGB(110, 110, 118),
        "touch-bar": RGB(110, 110, 118),
        "permissions": RGB(0, 90, 200),
        "always-on-top": RGB(0, 130, 140),
        "auto-clicker": RGB(30, 130, 76),
        "keep-awake": RGB(128, 90, 55),
        "eject-helper": RGB(88, 86, 214),
        "clean-mode": RGB(200, 40, 40),
        "per-app-audio": RGB(200, 30, 90),
        "sound-devices": RGB(200, 90, 10),
        "screen-tools": RGB(130, 60, 170),
        "quick-actions": RGB(150, 105, 10),
        // A slate blue, 5.9:1 against the white glyph. Close to Permissions' blue in hue, but
        // greyer, and the two are never neighbours: Permissions sits above the toys.
        "window-layout": RGB(50, 100, 170),
        // Olive, 5.0:1. The warm end is full (Clean Mode's red, Sound Devices' orange, Keep
        // Awake's brown and Quick Actions' amber sit within 41° of hue), and the terracotta this
        // had at first landed in the middle of them; olive has that stretch of the wheel to itself.
        "clipboard-history": RGB(95, 120, 25),
        // Magenta, 6.2:1, between Per-App Audio's pink and Screen Tools' purple.
        "dictation": RGB(170, 40, 140),
        // Wine, 8.0:1: a power key's red, darker and bluer than Clean Mode's.
        "quit-guard": RGB(140, 50, 60),
        // Bluetooth's blue, 5.1:1; lighter than Permissions' blue, and never beside it.
        "bluetooth-sleep": RGB(40, 110, 200),
        // A leaf green, 4.2:1: the System group's own colour, a step yellower than Auto Clicker's
        // emerald (the two are in different groups, so never neighbours in the sidebar).
        "system-monitor": RGB(55, 140, 45),
        // Deep teal-green, 6.1:1: a gauge in the System group's own company, away from Always On
        // Top's cyan-teal and Auto Clicker's green.
        "agent-usage": RGB(20, 110, 100),
        // A deep display blue, 8.5:1. It sits right under Screen Tools and above Always On Top's
        // teal in the sidebar, and the sky cyan it had first was only a step from that teal; this
        // is clearly darker and bluer than the teal and clear of Screen Tools' purple.
        "displays": RGB(20, 75, 150),
    ]
    public static let fallback = RGB(124, 124, 129)

    public static func rgb(forToyID id: String) -> RGB { byID[id] ?? fallback }

    /// WCAG contrast ratio of white against this colour.
    public static func contrastWithWhite(_ color: RGB) -> Double {
        1.05 / (luminance(color) + 0.05)
    }

    private static func linear(_ value: Int) -> Double {
        let c = Double(value) / 255
        return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    private static func luminance(_ c: RGB) -> Double {
        0.2126 * linear(c.red) + 0.7152 * linear(c.green) + 0.0722 * linear(c.blue)
    }

    /// Perceptual distance in OKLab, times 100: about 2 is the least a person can tell apart side
    /// by side, 10 and up reads as a different colour at a glance.
    public static func distance(_ a: RGB, _ b: RGB) -> Double {
        let (l1, a1, b1) = oklab(a), (l2, a2, b2) = oklab(b)
        return 100 * (pow(l1 - l2, 2) + pow(a1 - a2, 2) + pow(b1 - b2, 2)).squareRoot()
    }

    private static func oklab(_ c: RGB) -> (Double, Double, Double) {
        let r = linear(c.red), g = linear(c.green), b = linear(c.blue)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }
}
