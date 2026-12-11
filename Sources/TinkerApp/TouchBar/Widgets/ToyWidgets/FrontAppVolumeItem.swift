import AppKit
import TinkerCore
import TouchBarCore

/// The frontmost app's icon with its Per-App Audio level under it as a thin bar (0 to 200%, so
/// 100% is the middle). Tap mutes or unmutes that app (the mute shortcut's path, with its HUD);
/// hold and slide sets its volume over the same overlay the mute button's volume slide uses
/// (`HoldSlideDriver` with `AppVolumeSlideBackend`). A muted app's icon is faded and its bar empty.
///
/// It follows the front app through `NSWorkspace`'s activation notification, observed only while
/// the widget runs with its toy on, and the level through `ToyWidgetSignal`; nothing polls.
final class FrontAppVolumeItem: ToyWidgetItem {
    private let iconView = ToyWidgetItem.makeGlyphView()
    private let trackLayer = CALayer()
    private let fillLayer = CALayer()
    private let slide = HoldSlideDriver(backend: AppVolumeSlideBackend())
    private var activationObserver: NSObjectProtocol?
    /// The icon last built, so a refresh for the same app builds nothing.
    private var shownKey: String?
    private var shownImage: NSImage?

    private static let width = ChipStyle.iconButtonWidth
    private static let barInset: CGFloat = 8
    private static let barHeight: CGFloat = 2

    init(identifier: NSTouchBarItem.Identifier) {
        super.init(identifier: identifier, toyID: PerAppAudioToy.descriptor.id,
                   toyName: PerAppAudioToy.descriptor.metadata.name, holdThreshold: 0.3)

        passiveView.addSubview(iconView)
        NSLayoutConstraint.activate([
            passiveView.widthAnchor.constraint(equalToConstant: Self.width),
            iconView.centerXAnchor.constraint(equalTo: passiveView.centerXAnchor),
            // A little above the middle: the bar takes the bottom two points.
            iconView.centerYAnchor.constraint(equalTo: passiveView.centerYAnchor, constant: -1),
        ])

        trackLayer.backgroundColor = NSColor(white: 1, alpha: 0.25).cgColor
        fillLayer.backgroundColor = NSColor.white.cgColor
        for layer in [trackLayer, fillLayer] {
            layer.cornerRadius = Self.barHeight / 2
            passiveView.layer?.addSublayer(layer)
        }
        let barWidth = Self.width - 2 * Self.barInset
        trackLayer.frame = CGRect(x: Self.barInset, y: 1, width: barWidth, height: Self.barHeight)
        setBar(nil)

        // A quick drag still dims the screen; only a deliberate hold takes the drag for the volume.
        passiveView.intent = .holdGated
        passiveView.onHold = { [weak self] in
            guard let self else { return }
            guard self.toyIsOn else {
                self.showOffHint()   // a hold on a dimmed widget says why, as a tap does
                return
            }
            self.slide.begin(anchor: self.passiveView)
        }
        passiveView.onHoldChanged = { [weak self] x, _ in self?.slide.changed(x: x) }
        passiveView.onHoldEnded = { [weak self] in self?.slide.end() }
        passiveView.onHoldCancelled = { [weak self] in self?.slide.abort() }
        slide.onSettled = { [weak self] in self?.refresh() }

        iconView.image = IconLibrary.image(named: "volume-2")
        setFaceAlpha(1)
        start()
    }

    // MARK: Binding

    override func bind() {
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
    }

    override func unbind() {
        slide.abort()
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
    }

    // MARK: Look

    override func refresh() {
        guard let reading = liveToy(PerAppAudioToy.self)?.frontAppReading() else {
            show(key: nil, name: nil)
            setBar(nil)
            setFaceAlpha(1)
            return
        }
        show(key: reading.key, name: reading.name)
        if reading.bypassed {
            setBar(nil)   // not controlled: nothing to show a level of
            setFaceAlpha(0.55)
        } else {
            setBar(FrontAppVolumeFace.barFraction(volume: reading.volume, muted: reading.muted))
            setFaceAlpha(FrontAppVolumeFace.iconAlpha(muted: reading.muted))
        }
    }

    /// The app's own icon, desaturated like the app-swap buttons'; the speaker when there is no app
    /// or its icon cannot be found (a key that is a process name, not a bundle ID).
    private func show(key: String?, name: String?) {
        if key != shownKey {
            shownKey = key
            shownImage = key.flatMap { IconLibrary.image(named: "app:\($0)") }
        }
        iconView.image = shownImage ?? IconLibrary.image(named: "volume-2")
    }

    /// The level bar as a fraction of its track; nil hides it.
    private func setBar(_ fraction: Double?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.isHidden = fraction == nil
        fillLayer.isHidden = fraction == nil
        let barWidth = Self.width - 2 * Self.barInset
        fillLayer.frame = CGRect(x: Self.barInset, y: 1, width: barWidth * CGFloat(fraction ?? 0),
                                 height: Self.barHeight)
        CATransaction.commit()
    }

    // MARK: Tap, and lifecycle

    override func tapped() {
        liveToy(PerAppAudioToy.self)?.toggleFrontAppMuteFromTouchBar()
    }

    override func suspend() {
        slide.abort()
        super.suspend()
    }

    override func tearDown() {
        slide.abort()
        super.tearDown()
    }
}
