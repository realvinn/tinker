import AppKit
import AudioToolbox
import CoreAudio
import TinkerCore

/// A slider bound to the default output device's volume, using public CoreAudio only.
/// A `DefaultOutputFollower` keeps the slider in sync when volume changes elsewhere, and moves to
/// the new device when the user switches outputs. The widget's HAL reads and writes all run off the
/// main thread.
final class VolumeSliderItem: NSCustomTouchBarItem, WidgetLifecycle, FlexibleWidthWidget {
    private var slider: NSSlider!
    var flexibleView: NSView { slider }
    let flexibleWeight: CGFloat
    private var follower: DefaultOutputFollower?
    /// When the user last moved the slider. Device reports that land within `dragQuiet` of it are
    /// ignored: they are echoes of our own writes, read back a beat late, and applying them would
    /// tug the knob back under the finger.
    private var userMovedAt: CFTimeInterval = 0
    private static let dragQuiet: CFTimeInterval = 0.5
    /// The volume a slider last showed or set, shared by every instance: a rebuilt bar starts from
    /// it instead of asking coreaudiod on the main thread, and the follower's first report,
    /// milliseconds later, corrects it. Nil until the first report of the app's life, when the
    /// slider starts invisible.
    private static var lastShown: Float32?

    init(identifier: NSTouchBarItem.Identifier, width: Double?, weight: Double? = nil) {
        self.flexibleWeight = CGFloat(weight ?? 0)
        super.init(identifier: identifier)

        // No HAL call here: bar builds run on main, on every config save.
        let slider = NSSlider(value: Double(Self.lastShown ?? 0),
                              minValue: 0,
                              maxValue: 1,
                              target: self,
                              action: #selector(sliderMoved))
        if let width {
            slider.widthAnchor.constraint(equalToConstant: CGFloat(width)).isActive = true
        } else if weight == nil {
            slider.widthAnchor.constraint(equalToConstant: 250).isActive = true
        } else {
            // Weighted: NSSlider has no intrinsic width, so a weighted slider that is NOT
            // center-flexed (left/right-aligned) would collapse. A low-priority natural width
            // holds in that case, and yields to BarContainerItem's required flex multiplier
            // when the slider IS a center member.
            let fallback = slider.widthAnchor.constraint(equalToConstant: 250)
            fallback.priority = .defaultLow
            fallback.isActive = true
        }

        // Invisible, not hidden, so the bar's layout doesn't change when the first report lands.
        if Self.lastShown == nil { slider.alphaValue = 0 }
        self.slider = slider
        self.view = slider

        follower = DefaultOutputFollower(address: VolumeSliderItem.volumeAddress) { [weak self] device in
            let volume = VolumeSliderItem.volume(of: device)
            DispatchQueue.main.async { self?.show(volume) }
        }
        follower?.start()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used — this app builds its UI in code")
    }

    @objc private func sliderMoved() {
        userMovedAt = CACurrentMediaTime()
        let value = Float32(slider.doubleValue)
        Self.lastShown = value
        follower?.withDevice { device in
            VolumeSliderItem.setVolume(value, on: device)
            let muted = MuteControl.isMuted(device)
            let name = caDeviceName(device) ?? "Output"
            DispatchQueue.main.async {
                let hud = TouchBarHUD.volume(level: value, muted: muted, deviceName: name)
                GlassHUD.shared.show(symbol: hud.symbol, title: hud.title, subtitle: hud.subtitle, level: hud.level)
            }
        }
    }

    private func show(_ volume: Float32) {
        guard CACurrentMediaTime() - userMovedAt > Self.dragQuiet else { return }
        Self.lastShown = volume
        slider.doubleValue = Double(volume)
        if slider.alphaValue < 1 { slider.alphaValue = 1 }
    }

    // MARK: - CoreAudio

    private static let volumeAddress = HAL.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                                   scope: kAudioDevicePropertyScopeOutput)

    /// The default output device's volume (0…1). Synchronous HAL calls on the caller's thread:
    /// used by the bar's two-finger volume gesture (`PanContainerView`) and diagnostics, never by
    /// the slider itself.
    static func currentVolume() -> Float32 { volume(of: MuteControl.defaultOutputDevice()) }

    static func setVolume(_ volume: Float32) { setVolume(volume, on: MuteControl.defaultOutputDevice()) }

    /// For display only: a read that fails shows as silence. Anything that goes on to WRITE a
    /// level worked out from this one must use `readVolume(of:)` instead, or a failed read turns
    /// into "set the volume to nearly nothing".
    static func volume(of device: AudioObjectID) -> Float32 {
        readVolume(of: device) ?? 0
    }

    /// The device's volume (0…1), or nil when the HAL would not say (the device went away, or
    /// has no readable main volume right now).
    static func readVolume(of device: AudioObjectID) -> Float32? {
        guard device != 0 else { return nil }
        return HAL.read(Float32.self, device, volumeAddress)
    }

    static func setVolume(_ volume: Float32, on device: AudioObjectID) {
        guard device != 0 else { return }
        var address = volumeAddress
        var value = max(0, min(1, volume))
        let size = UInt32(MemoryLayout<Float32>.size)
        AudioObjectSetPropertyData(device, &address, 0, nil, size, &value)
    }

    /// False for a device with no settable main volume (some HDMI and DisplayPort outputs): the
    /// bar's two-finger pan should neither write nor show a level for it.
    static func hasVolumeControl(_ device: AudioObjectID) -> Bool {
        guard device != 0 else { return false }
        var address = volumeAddress
        return AudioObjectHasProperty(device, &address)
    }

    // Nothing to poll: the listeners only matter while the bar can be seen. Resuming re-binds to
    // whatever the default output is now, which also refreshes the slider.
    func suspend() { follower?.stop() }
    func resume() { follower?.start() }

    /// CoreAudio keeps a listener until it is removed. Without this, every bar rebuild would
    /// strand another listener on the output device.
    func tearDown() {
        follower?.stop()
        follower = nil
    }

    deinit {
        // deinit may never run while the old bar retains us; tearDown() is the real path.
        follower?.stop()
    }
}
