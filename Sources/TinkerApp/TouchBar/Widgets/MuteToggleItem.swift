import AppKit
import CoreAudio
import TinkerCore

/// A mute button that reflects the current state: a speaker icon when unmuted, a
/// muted-speaker icon when muted. Tap toggles mute; the icon also updates when mute is
/// changed elsewhere, and follows the default output device when the user switches outputs
/// (a `DefaultOutputFollower`). Every HAL read and write runs off the main thread.
///
/// Hold-and-slide, as on the Control Strip: a still hold (0.3 s) opens a volume slider over the
/// bar and sliding sets the default output's volume (`VolumeHoldSlide`); lifting closes it, and
/// does NOT toggle mute — the interpreter reports a hold or a tap, never both. A quick drag over
/// the button still dims the screen (`.holdGated`), and a second finger landing cancels the slide
/// and hands over to the two-finger volume pan.
///
/// The root view is a passive `PassiveTouchView` (no gesture recognizer, no button/control
/// whose cell tracking would swallow the touch) so `PanContainerView` — the bar's sole touch
/// interpreter — can hit-test through to it and still classify 2/3-finger slides that land on
/// top of the icon.
final class MuteToggleItem: NSCustomTouchBarItem, WidgetLifecycle {
    private let passiveView = PassiveTouchView(holdThreshold: 0.3)
    private let holdSlide = VolumeHoldSlide()
    private let iconView = NSImageView()
    private let fallbackLabel = NSTextField(labelWithString: "")
    private var follower: DefaultOutputFollower?
    /// The mute state a mute button last showed, shared by every instance: a rebuilt bar paints it
    /// at once instead of asking coreaudiod on the main thread, and the follower's first report,
    /// milliseconds later, corrects it. Nil until the first report of the app's life, when the
    /// chip starts empty.
    private static var lastShown: Bool?

    override init(identifier: NSTouchBarItem.Identifier) {
        super.init(identifier: identifier)

        // Rounded chip background so it reads as a tappable button, matching the other pill
        // buttons on the bar (same ChipStyle as ChipButtonView / the app-swap launcher).
        ChipStyle.applyPill(to: passiveView)

        iconView.imageScaling = .scaleProportionallyDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        passiveView.addSubview(iconView)

        fallbackLabel.alignment = .center
        fallbackLabel.isHidden = true
        // Sized to fill the same slot a glyph would: emoji carry their own internal padding, so a
        // point size a little under `iconSize` renders at about the icon's visual weight.
        fallbackLabel.font = .systemFont(ofSize: ChipStyle.iconSize - 4)
        fallbackLabel.translatesAutoresizingMaskIntoConstraints = false
        passiveView.addSubview(fallbackLabel)

        NSLayoutConstraint.activate([
            // Uniform icon-button size, matching every other glyph button on the bar.
            passiveView.widthAnchor.constraint(equalToConstant: ChipStyle.iconButtonWidth),
            passiveView.heightAnchor.constraint(equalToConstant: ChipStyle.height),
            iconView.centerXAnchor.constraint(equalTo: passiveView.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: passiveView.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: ChipStyle.iconSize),
            iconView.heightAnchor.constraint(equalToConstant: ChipStyle.iconSize),
            fallbackLabel.centerXAnchor.constraint(equalTo: passiveView.centerXAnchor),
            fallbackLabel.centerYAnchor.constraint(equalTo: passiveView.centerYAnchor),
        ])

        passiveView.onTap = { [weak self] in self?.tap() }
        // Quick drags still dim; only a deliberate hold takes the drag for the volume.
        passiveView.intent = .holdGated
        passiveView.onHold = { [weak self] in self?.holdBegan() }
        passiveView.onHoldChanged = { [weak self] x, _ in self?.holdSlide.changed(x: x) }
        passiveView.onHoldEnded = { [weak self] in self?.holdSlide.end() }
        passiveView.onHoldCancelled = { [weak self] in self?.holdSlide.abort() }
        holdSlide.onSettled = { [weak self] in self?.refreshIcon() }

        self.view = passiveView
        // No HAL call here: bar builds run on main, on every config save.
        if let muted = Self.lastShown {
            updateIcon(muted: muted)
        } else {
            iconView.isHidden = true
        }

        follower = DefaultOutputFollower(address: MuteControl.muteAddress) { [weak self] device in
            let muted = MuteControl.isMuted(device)
            DispatchQueue.main.async { self?.updateIcon(muted: muted) }
        }
        follower?.start()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used — this app builds its UI in code")
    }

    /// Shows the lucide speaker glyph for the current mute state, so this button matches the rest
    /// of the bar's icon set. The 🔇/🔊 emoji is kept as the fallback for the unlikely case the
    /// bundled SVG cannot be loaded (running the bare binary with no app bundle around it).
    private func updateIcon(muted: Bool) {
        Self.lastShown = muted
        if let image = IconLibrary.image(named: muted ? "volume-x" : "volume-2") {
            iconView.image = image
            iconView.isHidden = false
            fallbackLabel.isHidden = true
        } else {
            iconView.image = nil
            iconView.isHidden = true
            fallbackLabel.stringValue = muted ? "🔇" : "🔊"
            fallbackLabel.isHidden = false
        }
    }

    private func holdBegan() {
        guard let follower else { return }
        holdSlide.begin(anchor: passiveView, withDevice: { follower.withDevice($0) })
    }

    /// Reads the device's real mute state and shows it: after a slide, which may have unmuted it.
    /// Goes through the follower so a default output switched mid-hold shows the NEW device.
    private func refreshIcon() {
        follower?.withDevice { [weak self] device in
            let muted = MuteControl.isMuted(device)
            DispatchQueue.main.async { self?.updateIcon(muted: muted) }
        }
    }

    private func tap() {
        follower?.withDevice { [weak self] device in
            MuteControl.setMuted(!MuteControl.isMuted(device), on: device)
            // Read back and show the device's real state, not the request. An output with no main
            // mute (HDMI or DisplayPort audio, some USB devices) refuses the write, and no listener
            // would ever correct an icon that claimed otherwise. A device that applies the change
            // late is corrected by the listener, which fires on the real change.
            let muted = MuteControl.isMuted(device)
            let level = VolumeSliderItem.volume(of: device)
            let name = caDeviceName(device) ?? "Output"
            DispatchQueue.main.async {
                self?.updateIcon(muted: muted)
                let hud = TouchBarHUD.volume(level: level, muted: muted, deviceName: name)
                GlassHUD.shared.show(symbol: hud.symbol, title: hud.title, subtitle: hud.subtitle, level: hud.level)
            }
        }
    }

    // Nothing to poll: the listeners only matter while the bar can be seen. Resuming re-binds to
    // whatever the default output is now, which also refreshes the icon.
    func suspend() {
        holdSlide.abort()
        follower?.stop()
    }
    func resume() { follower?.start() }

    func tearDown() {
        holdSlide.abort()
        follower?.stop()
        follower = nil
    }
}
