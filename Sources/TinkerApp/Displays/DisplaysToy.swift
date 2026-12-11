import AppKit
import SwiftUI
import TinkerCore

/// Displays: brightness, and volume where the monitor has speakers, for external monitors, which
/// macOS does not drive. It talks DDC/CI to the monitor through IOAVService (`IOAVServices`), the
/// way Apple Silicon Macs reach it. Everything about that conversation (packets, checksums, pauses,
/// retries) is TinkerCore's `DDCClient`; which monitor is which is `DisplayMatcher`; the live state
/// is `DisplayManager`.
///
/// Where it shows:
/// - the Tinker menu's Screen section: a row per controllable monitor with a brightness slider
///   (and a volume slider and mute button where the monitor reports them), or a greyed line for a
///   monitor with no DDC;
/// - two shortcuts, brightness up and down on the display under the pointer, with a GlassHUD that
///   names the display. Both start unbound. With the pointer on the built-in panel they move it
///   through DisplayServices instead, so one pair of keys works on every screen;
/// - the Touch Bar's brightness pan and buttons, when Settings says "Display under the pointer"
///   (`BrightnessControl` asks `touchBarDisplay()` and drives the monitor through `adjustBrightness`);
/// - Settings: the detected displays and what each supports, the shortcut step, and that choice.
///
/// Idle at rest: it listens for the screens changing and waking (notifications, no timers) and reads
/// each monitor once when it finds it. The only writes are the ones a slider, shortcut or gesture
/// asks for. No permission is needed: DDC goes through an IOKit service, not an accessibility or
/// screen-capture grant.
///
/// Opt-in, although it is idle: switching it on asks every external monitor what it supports, and
/// so does every plug-in and wake after that, and some monitors blink or flicker when they are
/// asked. That must never happen because Tinker was launched for the first time, so the toy stays
/// out of the first-run preset and its page says why.
@MainActor
final class DisplaysToy: NSObject, @preconcurrency Toy, @preconcurrency ToyMenuProviding,
                         @preconcurrency ToyViewProviding {
    nonisolated static let descriptor = ToyDescriptor(
        metadata: ToyMetadata(id: "displays", name: "Displays", symbol: "sun.max",
                              summary: "Brightness and volume for external monitors, over DDC."),
        restCost: .idle,
        shortcuts: [
            ToyShortcutSpec(id: "brightness-up", title: "Brightness up on the display under the pointer"),
            ToyShortcutSpec(id: "brightness-down", title: "Brightness down on the display under the pointer"),
        ],
        optIn: true,
        optInReason: "it asks each external monitor what it supports, and some monitors flicker when asked.")
    var isEnabled = false

    let manager = DisplayManager(settings: DisplaysSettingsStore(store: DefaultsStore()).load())

    func activate() {
        // No capture of the toy: the HUD outlives it, and the toy must be freed on switch-off.
        manager.onWriteFailed = { entry in
            let hud = DisplayHUD.unreachable(displayName: entry.name)
            GlassHUD.shared.show(symbol: hud.symbol, title: hud.title, subtitle: hud.subtitle)
        }
        manager.start()
    }

    func deactivate() { manager.stop() }

    func handleShortcut(id: String) {
        switch id {
        case "brightness-up": adjustUnderPointer(direction: 1)
        case "brightness-down": adjustUnderPointer(direction: -1)
        default: break
        }
    }

    // MARK: Brightness

    /// The shortcut: one step on the display the pointer is on.
    private func adjustUnderPointer(direction: Int) {
        guard let id = DisplayTargeting.display(under: NSEvent.mouseLocation, in: DisplayRegistry.screenFrames()),
              let entry = manager.entry(id) else { return }
        if let level = manager.step(.brightness, direction: direction, on: id) {
            show(brightness: level, of: entry)
        } else if entry.isBuiltIn {
            // Not DDC's: the built-in panel keeps its own path (and its own HUD).
            _ = BrightnessControl.adjustBuiltIn(by: Float(direction * manager.settings.stepPercent) / 100)
        } else {
            let hud = DisplayHUD.notControllable(displayName: entry.name, reason: entry.state.status.brightnessRefusal)
            GlassHUD.shared.show(symbol: hud.symbol, title: hud.title, subtitle: hud.subtitle)
        }
    }

    /// The Touch Bar's pan and buttons: moves a monitor by `delta` of its scale and names it in the
    /// HUD. False when the display can't be driven now, so the caller can fall back.
    func adjustBrightness(of display: UInt32, by delta: Float) -> Bool {
        guard let entry = manager.entry(display),
              let level = manager.moveBrightness(by: Double(delta), on: display) else { return false }
        show(brightness: level, of: entry)
        return true
    }

    private func show(brightness level: Double, of entry: DisplayManager.Entry) {
        let hud = DisplayHUD.brightness(level: level, displayName: entry.name)
        GlassHUD.shared.show(symbol: hud.symbol, title: hud.title, subtitle: hud.subtitle, level: hud.level)
    }

    // MARK: ToyMenuProviding

    var menuGroup: MenuGroup { .screen }
    /// The sliders first: they are what the section is for; Screen Tools' commands follow.
    var menuRank: Int { -1 }

    func menuRows(_ context: ToyMenuContext) -> [NSMenuItem] {
        DisplaysMenu.rows(manager: manager, context: context)
    }

    // MARK: ToyViewProviding

    func makeSettingsView() -> AnyView {
        AnyView(DisplaysSettingsView(store: DisplaysSettingsStore(store: DefaultsStore()), manager: manager))
    }
}

// MARK: ToyStoredSettingsProviding

extension DisplaysToy: ToyStoredSettingsProviding {
    /// The step and the Touch Bar choice live on disk, so the page edits them while the toy is off.
    static func makeStoredSettingsView() -> AnyView {
        AnyView(DisplaysSettingsView(store: DisplaysSettingsStore(store: DefaultsStore()), manager: nil))
    }
}
