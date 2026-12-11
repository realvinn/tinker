import AppKit
import CPrivateTouchBar
import CoreGraphics
import TinkerCore
import TouchBarCore

/// Display brightness.
///
/// The obvious implementation — post `NX_KEYTYPE_BRIGHTNESS_UP/DOWN` through
/// `IOHIDPostEvent`, exactly as we do for volume and media keys — is silently ignored on
/// Apple Silicon. Measured on this machine (macOS 26.5): posting the aux key left the
/// backlight unchanged, while the identical path for `NX_KEYTYPE_SOUND_UP` moved the
/// volume. So brightness goes through DisplayServices, which does work.
///
/// With the Displays toy on and its Touch Bar choice set to "Display under the pointer", `current()`
/// and `adjust(by:)` drive the external monitor the pointer is on instead (over DDC, with a HUD that
/// names it) whenever that monitor takes DDC commands; anywhere else, and by default, they behave
/// exactly as before. `set(_:)` and `adjustBuiltIn(by:)` always mean the built-in panel.
///
/// Main-thread only: every caller (the bar's one-finger pan, the brightnessUp/Down button,
/// `--diagnose`) already runs there, and `set(_:)` shows the Glass HUD, which is main-actor only.
@MainActor
enum BrightnessControl {
    /// False when the private DisplayServices symbols are missing (a future macOS).
    static var isAvailable: Bool { MyTouchBarHasBrightnessAPI() }

    /// The display whose backlight we drive. DisplayServices brightness only works on the
    /// built-in panel; on an external monitor every get/set returns an error. When a laptop is
    /// docked, the external display is often the *main* one (menu bar), so `CGMainDisplayID()`
    /// would silently target a screen with no controllable backlight. Pick the built-in display
    /// explicitly, falling back to main for a desktop Mac that has no built-in panel.
    private static func targetDisplay() -> CGDirectDisplayID {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            return CGMainDisplayID()
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else {
            return CGMainDisplayID()
        }
        return ids.first(where: { CGDisplayIsBuiltin($0) != 0 }) ?? CGMainDisplayID()
    }

    /// How many displays are on, for the HUD: with more than one, it names the built-in panel.
    private static func activeDisplayCount() -> UInt32 {
        var count: UInt32 = 0
        return CGGetActiveDisplayList(0, nil, &count) == .success ? count : 1
    }

    /// The external monitor the Touch Bar's brightness gestures drive right now, if the Displays toy
    /// is on, set to follow the pointer, and DDC drives the display the pointer is on.
    private static func externalTarget() -> (toy: DisplaysToy, display: UInt32)? {
        guard let toy = ActionDispatcher.toyManager?.toy(DisplaysToy.self),
              let display = toy.manager.touchBarDisplay() else { return nil }
        return (toy, display)
    }

    /// What the gestures are moving now, for the gesture log.
    static var targetDescription: String {
        guard let target = externalTarget() else { return "built-in" }
        return target.toy.manager.entry(target.display)?.name ?? "external"
    }

    static func current() -> Float? {
        if let target = externalTarget() {
            return target.toy.manager.level(of: target.display, .brightness).map { Float($0) }
        }
        return builtInCurrent()
    }

    private static func builtInCurrent() -> Float? {
        guard isAvailable else { return nil }
        var value: Float = 0
        guard DisplayServicesGetBrightness(targetDisplay(), &value) == 0 else { return nil }
        return value
    }

    /// What a hold-and-slide on a brightness button drives, fixed when the hold begins: the external
    /// monitor the gestures follow (over DDC, through the Displays toy's cached levels), else the
    /// built-in panel. Writes show no HUD of their own, since the slide shows its own.
    struct SlideTarget {
        /// 0...1, nil when it cannot be read (so the slide must not start).
        let level: Float?
        let name: String
        let write: @MainActor (Float) -> Void
        let hud: (Float) -> TouchBarHUD
    }

    static func slideTarget() -> SlideTarget {
        if let target = externalTarget() {
            let display = target.display
            let name = target.toy.manager.entry(display)?.name ?? "External display"
            // Weak: the slide outlives no toy, and switching Displays off mid-hold just stops it.
            return SlideTarget(
                level: target.toy.manager.level(of: display, .brightness).map { Float($0) },
                name: name,
                write: { [weak toy = target.toy] value in
                    toy?.manager.setLevel(Double(value), .brightness, on: display)
                },
                hud: { DisplayHUD.brightness(level: Double($0), displayName: name) })
        }
        let others = activeDisplayCount() > 1
        return SlideTarget(
            level: builtInCurrent(),
            name: "Built-in Display",
            write: { writeBuiltIn($0) },
            hud: { TouchBarHUD.brightness(level: $0, otherDisplays: others) })
    }

    @discardableResult
    private static func writeBuiltIn(_ value: Float) -> Bool {
        guard isAvailable else { return false }
        return DisplayServicesSetBrightness(targetDisplay(), min(1, max(0, value))) == 0
    }

    @discardableResult
    static func set(_ value: Float) -> Bool {
        guard isAvailable else { return false }
        let clamped = min(1, max(0, value))
        let ok = writeBuiltIn(clamped)
        // DisplayServices doesn't raise the system HUD; show our own (macOS's OSDManager route is
        // entitlement-gated against us — see GlassHUD).
        if ok {
            let hud = TouchBarHUD.brightness(level: clamped, otherDisplays: activeDisplayCount() > 1)
            GlassHUD.shared.show(symbol: hud.symbol, title: hud.title, subtitle: hud.subtitle, level: hud.level)
        }
        return ok
    }

    /// Moves brightness by `delta`: one system step for the Touch Bar. Returns false if brightness
    /// could not be read or written, so callers can fall back.
    @discardableResult
    static func adjust(by delta: Float) -> Bool {
        if let target = externalTarget() {
            return target.toy.adjustBrightness(of: target.display, by: delta)
        }
        return adjustBuiltIn(by: delta)
    }

    /// The built-in panel, whatever the Touch Bar choice says (the Displays shortcuts use it when the
    /// pointer is on that panel).
    @discardableResult
    static func adjustBuiltIn(by delta: Float) -> Bool {
        guard let value = builtInCurrent() else { return false }
        return set(steppedBrightness(from: value, delta: delta))
    }
}
