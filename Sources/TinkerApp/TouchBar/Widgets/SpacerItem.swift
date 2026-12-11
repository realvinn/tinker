import AppKit
import TouchBarCore

/// Blank space between items. `.flexible` expands to fill; the others are fixed width.
final class SpacerItem: NSCustomTouchBarItem {
    init(identifier: NSTouchBarItem.Identifier, size: SpacerSize) {
        super.init(identifier: identifier)

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false

        switch size {
        case .small, .large:
            spacer.widthAnchor.constraint(equalToConstant: CGFloat(size.points)).isActive = true
        case .flexible:
            // Low hugging priority lets the stack stretch this view.
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 8).isActive = true
        }

        self.view = spacer
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used — this app builds its UI in code")
    }
}
