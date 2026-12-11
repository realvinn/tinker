import AppKit
import TinkerCore
import TouchBarCore

/// The default output as a glyph for its kind (speakers, headphones, Bluetooth, a display,
/// AirPlay), optionally with a short name. Tap switches to the next output through Sound Devices'
/// own cycle (the shortcut's path, so its HUD says what it switched to).
///
/// It redraws when Sound Devices reports a change (`ToyWidgetSignal`), which is when the default
/// output or the device list moves; nothing polls and nothing is read from the HAL here.
final class OutputDeviceItem: ToyWidgetItem {
    private let iconView = ToyWidgetItem.makeGlyphView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let showName: Bool

    init(identifier: NSTouchBarItem.Identifier, showName: Bool) {
        self.showName = showName
        super.init(identifier: identifier, toyID: SoundDevicesToy.descriptor.id,
                   toyName: SoundDevicesToy.descriptor.metadata.name)

        iconView.image = IconLibrary.image(named: OutputKind.speakers.glyph)
        passiveView.addSubview(iconView)
        passiveView.widthAnchor.constraint(
            equalToConstant: CGFloat(OutputDeviceLayout.width(showName: showName))).isActive = true
        iconView.centerYAnchor.constraint(equalTo: passiveView.centerYAnchor).isActive = true

        if showName {
            nameLabel.font = .systemFont(ofSize: 11, weight: .medium)
            nameLabel.lineBreakMode = .byTruncatingTail
            nameLabel.maximumNumberOfLines = 1
            nameLabel.translatesAutoresizingMaskIntoConstraints = false
            passiveView.addSubview(nameLabel)
            NSLayoutConstraint.activate([
                iconView.leadingAnchor.constraint(equalTo: passiveView.leadingAnchor, constant: ChipStyle.hInset),
                nameLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor,
                                                   constant: ChipStyle.iconLabelSpacing),
                nameLabel.trailingAnchor.constraint(equalTo: passiveView.trailingAnchor,
                                                    constant: -ChipStyle.hInset),
                nameLabel.centerYAnchor.constraint(equalTo: passiveView.centerYAnchor),
            ])
        } else {
            iconView.centerXAnchor.constraint(equalTo: passiveView.centerXAnchor).isActive = true
        }
        setFaceAlpha(1)
        start()
    }

    override func refresh() {
        guard let toy = liveToy(SoundDevicesToy.self), let output = toy.currentOutput else {
            iconView.image = IconLibrary.image(named: OutputKind.speakers.glyph)
            nameLabel.stringValue = ""
            setFaceAlpha(1)
            return
        }
        let kind = OutputKind.classify(transport: Self.transport(of: output), name: output.name)
        iconView.image = IconLibrary.image(named: kind.glyph)
        nameLabel.stringValue = showName ? OutputKind.shortName(output.name) : ""
        setFaceAlpha(1)
    }

    override func tapped() {
        liveToy(SoundDevicesToy.self)?.cycleOutputFromTouchBar()
    }

    /// Core Audio's transport boiled down to what a glyph can tell apart.
    private static func transport(of device: SoundDevice) -> OutputTransport {
        switch device.transport {
        case .builtIn: return .builtIn
        case .usb: return .usb
        case .bluetooth: return .bluetooth
        case .hdmi, .displayPort: return .display
        case .airPlay: return .airPlay
        default: return .other
        }
    }
}

/// A microphone that is crossed out while every microphone is muted. Tap toggles Sound Devices'
/// mute-all (the shortcut's path, so it mutes every input and shows the same HUD).
final class MicMuteItem: ToyWidgetItem {
    private let iconView = ToyWidgetItem.makeGlyphView()

    init(identifier: NSTouchBarItem.Identifier) {
        super.init(identifier: identifier, toyID: SoundDevicesToy.descriptor.id,
                   toyName: SoundDevicesToy.descriptor.metadata.name)
        passiveView.addSubview(iconView)
        NSLayoutConstraint.activate([
            passiveView.widthAnchor.constraint(equalToConstant: ChipStyle.iconButtonWidth),
            iconView.centerXAnchor.constraint(equalTo: passiveView.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: passiveView.centerYAnchor),
        ])
        draw(muted: false)
        start()
    }

    private func draw(muted: Bool) {
        iconView.image = IconLibrary.image(named: MicMuteFace.glyph(muted: muted))
        // Muted is the state worth noticing, so it is drawn in the system red; open is plain.
        iconView.contentTintColor = muted ? .systemRed : nil
        setFaceAlpha(1)
    }

    override func refresh() {
        draw(muted: liveToy(SoundDevicesToy.self)?.microphonesMuted ?? false)
    }

    override func tapped() {
        liveToy(SoundDevicesToy.self)?.toggleMicrophoneMuteFromTouchBar()
    }
}
