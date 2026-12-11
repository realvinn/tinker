import AppKit
import TinkerCore
import TouchBarCore

// The other things a hold can slide, each a `HoldSlideBackend` for `HoldSlideDriver`. The default
// output's is `VolumeHoldSlide`.

/// Display brightness, for a brightness button's hold-and-slide. Reads and writes on the main
/// thread, as the bar's one-finger brightness pan always has (DisplayServices is a quick call, and
/// the Displays toy's DDC levels are cached with the transfer queued behind them).
@MainActor
final class BrightnessSlideBackend: HoldSlideBackend {
    let style = HoldSlide.Style.brightness
    /// Set at `read`, so the HUD matches the display the hold began on.
    private var target: BrightnessControl.SlideTarget?

    func read(_ done: @escaping @MainActor (HoldSlideSource) -> Void) {
        let target = BrightnessControl.slideTarget()
        self.target = target
        done(HoldSlideSource(level: target.level, muted: false, name: target.name,
                             write: { target.write($0.level) }))
    }

    func showHUD(_ display: HoldSlide.Display, name: String) {
        guard let hud = target?.hud(display.level) else { return }
        GlassHUD.shared.show(symbol: hud.symbol, title: hud.title, subtitle: hud.subtitle, level: hud.level)
    }

    func showUnavailable(name: String) {
        GlassHUD.shared.show(symbol: "sun.max", title: "Brightness", subtitle: "\(name) can't be read")
    }
}

/// The keyboard backlight, for an illumination button's hold-and-slide.
@MainActor
final class KeyboardLightSlideBackend: HoldSlideBackend {
    let style = HoldSlide.Style.keyboardLight

    func read(_ done: @escaping @MainActor (HoldSlideSource) -> Void) {
        let level = KeyboardBrightnessControl.isAvailable ? KeyboardBrightnessControl.current() : nil
        done(HoldSlideSource(level: level, muted: false, name: "Keyboard backlight",
                             write: { KeyboardBrightnessControl.setQuietly($0.level) }))
    }

    func showHUD(_ display: HoldSlide.Display, name: String) {
        let hud = TouchBarHUD.keyboardBrightness(level: display.level)
        GlassHUD.shared.show(symbol: hud.symbol, title: hud.title, subtitle: hud.subtitle, level: hud.level)
    }

    func showUnavailable(name: String) {
        GlassHUD.shared.show(symbol: "light.max", title: "Keyboard Brightness", subtitle: "Can't be read here")
    }
}

/// The front app's Per-App Audio volume, for the front-app volume widget's hold-and-slide. The
/// track covers 0 to 200%, so the level the slide works in is the volume over two
/// (`FrontAppVolumeFace`). The app is pinned by key when the hold begins; the toy is looked up by
/// id at each write and never kept.
@MainActor
final class AppVolumeSlideBackend: HoldSlideBackend {
    let style = HoldSlide.Style.appVolume

    func read(_ done: @escaping @MainActor (HoldSlideSource) -> Void) {
        guard let toy = ActionDispatcher.toyManager?.toy(PerAppAudioToy.self),
              let reading = toy.frontAppReading() else {
            done(HoldSlideSource(level: nil, muted: false, name: "", write: { _ in }))   // no app in front
            return
        }
        guard !reading.bypassed else {
            done(HoldSlideSource(level: nil, muted: false, name: reading.name, write: { _ in }))
            return
        }
        let key = reading.key
        done(HoldSlideSource(
            level: FrontAppVolumeFace.track(forVolume: reading.volume), muted: reading.muted,
            name: reading.name,
            write: { write in
                ActionDispatcher.toyManager?.toy(PerAppAudioToy.self)?.setAppVolumeFromTouchBar(
                    key: key, volume: FrontAppVolumeFace.volume(forTrack: write.level), unmute: write.unmute)
            }))
    }

    func showHUD(_ display: HoldSlide.Display, name: String) {
        let settings = AppAudioSettings(volume: FrontAppVolumeFace.volume(forTrack: display.level),
                                        muted: display.muted)
        let hud = AppAudioHUD(name: name, settings: settings)
        GlassHUD.shared.show(symbol: hud.symbol, title: hud.title, subtitle: hud.subtitle,
                             level: hud.level, maxLevel: AppAudioHUD.maxLevel)
    }

    func showUnavailable(name: String) {
        let hud = name.isEmpty ? AppAudioHUD.noApp
            : AppAudioHUD(name: name, settings: AppAudioSettings(bypassed: true))
        GlassHUD.shared.show(symbol: hud.symbol, title: hud.title, subtitle: hud.subtitle)
    }
}
