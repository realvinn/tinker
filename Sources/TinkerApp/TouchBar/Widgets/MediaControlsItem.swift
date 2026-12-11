import AppKit
import TouchBarCore

/// Previous / play-pause / next, posted as real hardware media keys so whichever app
/// currently owns media playback responds — no MediaRemote entitlement required.
final class MediaControlsItem: NSCustomTouchBarItem {
    // Same signature as NSCustomTouchBarItem's designated init, hence `override`.
    override init(identifier: NSTouchBarItem.Identifier) {
        super.init(identifier: identifier)

        let previous = NSButton(title: "⏮", target: self, action: #selector(tapPrevious))
        let playPause = NSButton(title: "⏯", target: self, action: #selector(tapPlayPause))
        let next = NSButton(title: "⏭", target: self, action: #selector(tapNext))

        let stack = NSStackView(views: [previous, playPause, next])
        stack.orientation = .horizontal
        stack.spacing = 2
        self.view = stack
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used — this app builds its UI in code")
    }

    @objc private func tapPrevious() { KeyPress.postHID(.previous) }
    @objc private func tapPlayPause() { KeyPress.postHID(.playPause) }
    @objc private func tapNext() { KeyPress.postHID(.next) }
}
