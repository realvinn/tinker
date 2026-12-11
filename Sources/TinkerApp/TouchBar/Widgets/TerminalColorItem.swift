import AppKit
import TouchBarCore

/// An Apple-style app-specific control: a ">_" Terminal button that appears ONLY while Terminal
/// is the frontmost app (replacing the Chrome control, which collapses then). Tapping it opens
/// the Terminal sub-menu — colour sliders and the claude command shortcut (see
/// TouchBarController.showTerminalMenu()).
///
/// When you're not in Terminal it hides via `isHidden`, which makes the group's NSStackView
/// DETACH it — width AND inter-button spacing disappear, so the Chrome control (kept at the
/// same 34pt width, adjacent in the config) renders in exactly the same slot and the swap reads
/// as one button whose icon switches. (The old zero-width collapse left the 16pt stack gaps
/// behind, so the visible button and its neighbours shifted on every app switch.) Frontmost-app
/// changes are observed via NSWorkspace; the observer is removed in tearDown (the bar is
/// rebuilt on every reload).
final class TerminalColorItem: NSCustomTouchBarItem, WidgetLifecycle {
    private let gesture = PassiveTouchView()
    /// The lucide `terminal` glyph, replacing a hand-typed ">_" text label so this chip matches
    /// the rest of the bar's icon set instead of being the one widget drawn as characters.
    private let icon = NSImageView()
    private var widthConstraint: NSLayoutConstraint!
    private var observer: NSObjectProtocol?

    private let terminalBundleId = "com.apple.Terminal"
    /// Same width as ChromeControlItem's fullWidth, so the two swap in place without a shift — the
    /// uniform icon-button width shared across the bar.
    private let shownWidth: CGFloat = ChipStyle.iconButtonWidth

    override init(identifier: NSTouchBarItem.Identifier) {
        super.init(identifier: identifier)

        icon.image = IconLibrary.image(named: "terminal")
        icon.imageScaling = .scaleProportionallyDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        // masksToBounds clips the glyph when this collapses to 0 width on an app switch
        ChipStyle.applyPill(to: gesture)
        gesture.addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: gesture.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: gesture.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: ChipStyle.iconSize),
            icon.heightAnchor.constraint(equalToConstant: ChipStyle.iconSize),
            gesture.heightAnchor.constraint(equalToConstant: ChipStyle.height),
        ])
        widthConstraint = gesture.widthAnchor.constraint(equalToConstant: shownWidth)
        widthConstraint.isActive = true

        gesture.onTap = { TouchBarController.shared.showTerminalMenu() }
        self.view = gesture

        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.updateVisibility()
        }
        updateVisibility()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used — this app builds its UI in code")
    }

    private func updateVisibility() {
        let inTerminal = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == terminalBundleId
        // isHidden (not zero width): the stack detaches a hidden view, removing its spacing too,
        // so the adjacent Chrome control renders in this exact slot when it takes over.
        gesture.isHidden = !inTerminal
    }

    func tearDown() {
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observer = nil
    }

    deinit {
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }
}
