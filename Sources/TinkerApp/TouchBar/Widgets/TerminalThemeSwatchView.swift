import AppKit
import TouchBarCore

/// NSColor conversion for the AppKit layer (TerminalTheme itself is AppKit-free tuples).
extension TerminalTheme {
    var backgroundColor: NSColor {
        NSColor(srgbRed: CGFloat(background.r), green: CGFloat(background.g), blue: CGFloat(background.b), alpha: 1)
    }
    var textColor: NSColor {
        NSColor(srgbRed: CGFloat(text.r), green: CGFloat(text.g), blue: CGFloat(text.b), alpha: 1)
    }
}

/// A tappable terminal-theme chip for the Terminal menu: a rounded rect filled with the theme's
/// background colour, showing "Ag" in the theme's text colour. Tapping fires `onTap`. Uses an
/// NSPressGestureRecognizer because nested Touch Bar subviews never receive raw `.direct` touch
/// callbacks — only the view that IS an item's view does, and a chip nested inside a shared
/// NSStackView item is not that view.
final class TerminalThemeSwatchView: NSView {
    var onTap: (() -> Void)?
    private let label = NSTextField(labelWithString: "Ag")

    init(theme: TerminalTheme, width: CGFloat) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = ChipStyle.cornerRadius
        layer?.masksToBounds = true
        layer?.backgroundColor = theme.backgroundColor.cgColor

        label.font = .monospacedSystemFont(ofSize: 13, weight: .semibold)
        label.textColor = theme.textColor
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            widthAnchor.constraint(equalToConstant: width),
            heightAnchor.constraint(equalToConstant: ChipStyle.height),
        ])

        let press = NSPressGestureRecognizer(target: self, action: #selector(handlePress(_:)))
        press.minimumPressDuration = 0
        press.allowedTouchTypes = .direct
        addGestureRecognizer(press)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used — this app builds its UI in code")
    }

    @objc private func handlePress(_ recognizer: NSPressGestureRecognizer) {
        if recognizer.state == .ended { onTap?() }
    }
}
