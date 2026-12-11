import AppKit
import TouchBarCore

/// The fourth face of the app-context slot: a chip showing Zed's real app icon that appears ONLY
/// while Zed is frontmost. Tapping it opens the Zed sub-menu (see TouchBarController.showZedMenu).
/// Structurally mirrors DesktopControlItem — icon-based, and hidden via `isHidden` so the group's
/// NSStackView detaches it (width AND spacing), letting whichever sibling is visible render in the
/// same slot. Frontmost-app changes are observed via NSWorkspace; the observer is removed in tearDown
/// (the bar is rebuilt on every reload).
///
/// Unlike the other bar glyphs this is the app's real colour icon (via NSWorkspace.icon(forFile:)),
/// not a monochrome template — the same trade-off AppSwapButtonItem already makes. Zed exposes no
/// AppleScript dictionary and no accessibility tree (verified on-device: System Events reports 0
/// windows for the Zed process), so the tap assumes the terminal panel has focus.
final class ZedControlItem: NSCustomTouchBarItem, WidgetLifecycle {
    private let gesture = PassiveTouchView()
    private let icon = NSImageView()
    private var observer: NSObjectProtocol?

    private let zedBundleId = "dev.zed.Zed"
    /// Same width as its three siblings, so all four swap in place — the uniform icon-button width.
    private let shownWidth: CGFloat = ChipStyle.iconButtonWidth

    override init(identifier: NSTouchBarItem.Identifier) {
        super.init(identifier: identifier)

        icon.image = ZedControlItem.zedIcon()
        icon.imageScaling = .scaleProportionallyDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        ChipStyle.applyPill(to: gesture)
        gesture.addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: gesture.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: gesture.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: ChipStyle.iconSize),
            icon.heightAnchor.constraint(equalToConstant: ChipStyle.iconSize),
            gesture.widthAnchor.constraint(equalToConstant: shownWidth),
            gesture.heightAnchor.constraint(equalToConstant: ChipStyle.height),
        ])

        gesture.onTap = { TouchBarController.shared.showZedMenu() }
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
        gesture.isHidden = NSWorkspace.shared.frontmostApplication?.bundleIdentifier != zedBundleId
    }

    /// Zed's real Finder icon, resolved from its bundle id. nil if Zed isn't installed (the chip
    /// then simply shows no image — it's still only visible when Zed is frontmost anyway).
    /// Resolved via `IconLibrary` so it is greyscaled and sized like every other app icon on the bar.
    private static func zedIcon() -> NSImage? {
        IconLibrary.image(named: "app:dev.zed.Zed")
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
