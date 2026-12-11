import AppKit
import TinkerCore
import TouchBarCore

/// A microphone button for Dictation. Tap starts a dictation and the next tap finishes it (the
/// "Start/stop dictating" shortcut's path, so Esc and the pill behave as with the key). The glyph
/// is red while it is listening and softer while it gets ready or finishes.
///
/// It redraws on Dictation's phase changes (`ToyWidgetSignal`); no timer, no polling. The pill and
/// the microphone belong to the toy, so nothing is held here that would outlive a hidden bar.
final class DictationItem: ToyWidgetItem {
    private let iconView = ToyWidgetItem.makeGlyphView()

    init(identifier: NSTouchBarItem.Identifier) {
        super.init(identifier: identifier, toyID: DictationToy.descriptor.id,
                   toyName: DictationToy.descriptor.metadata.name)
        iconView.image = IconLibrary.image(named: DictationFace.glyph)
        passiveView.addSubview(iconView)
        NSLayoutConstraint.activate([
            passiveView.widthAnchor.constraint(equalToConstant: ChipStyle.iconButtonWidth),
            iconView.centerXAnchor.constraint(equalTo: passiveView.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: passiveView.centerYAnchor),
        ])
        setFaceAlpha(DictationFace.alpha(.idle))
        start()
    }

    override func refresh() {
        let phase = liveToy(DictationToy.self)?.touchBarPhase ?? .idle
        iconView.contentTintColor = DictationFace.isRecording(phase) ? .systemRed : nil
        setFaceAlpha(DictationFace.alpha(phase))
    }

    override func tapped() {
        liveToy(DictationToy.self)?.toggleFromTouchBar()
    }
}
