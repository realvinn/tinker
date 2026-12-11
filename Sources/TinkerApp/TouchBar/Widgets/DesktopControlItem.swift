import AppKit
import TouchBarCore

/// The third face of the app-context slot: while NEITHER Chrome nor Terminal is frontmost, a
/// monitor button appears where the Chrome / Terminal controls live (same 34pt width, adjacent
/// in the config, so the slot's icon just switches). Tap shows the desktop; hold opens Mission
/// Control.
///
/// Hiding uses `isHidden` like its two siblings — the group's NSStackView detaches a hidden
/// view (width AND spacing), so whichever of the three is visible renders in the same slot.
final class DesktopControlItem: NSCustomTouchBarItem, WidgetLifecycle {
    private let gesture = PassiveTouchView()
    private let icon = NSImageView()
    private var observer: NSObjectProtocol?

    private let terminalBundleId = "com.apple.Terminal"
    private let zedBundleId = "dev.zed.Zed"
    /// Same width as ChromeControlItem/TerminalColorItem, so the three swap in place — and the same
    /// uniform icon-button width as every other glyph button on the bar.
    private let shownWidth: CGFloat = ChipStyle.iconButtonWidth

    override init(identifier: NSTouchBarItem.Identifier) {
        super.init(identifier: identifier)

        icon.image = IconLibrary.image(named: "monitor")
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

        gesture.onTap = { DesktopControlItem.showDesktop() }
        gesture.onHold = { DesktopControlItem.missionControl() }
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
        // Visible exactly when NONE of its siblings is: Chrome frontmost → Chrome control,
        // Terminal frontmost → Terminal button, Zed frontmost → Zed button, anything else → this.
        let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let inTerminal = frontmost == terminalBundleId
        let inZed = frontmost == zedBundleId
        gesture.isHidden = ChromeControl.isFrontmost || inTerminal || inZed
    }

    // MARK: - Actions

    /// Mission Control.app (com.apple.exposelauncher) performs both gestures: launched with no
    /// argument it toggles Mission Control, with "1" it shows the desktop. It MUST go through
    /// LaunchServices — exec'ing its binary directly gets SIGKILLed by the platform policy
    /// (measured: exit 137). It exits right after toggling, so every open is a fresh launch and
    /// the arguments are honoured. No permissions needed (unlike a synthesized F11 key press,
    /// which would silently die whenever the self-signed rebuild loses Accessibility).
    static func showDesktop() { launchMissionControl(arguments: ["1"]) }
    static func missionControl() { launchMissionControl(arguments: []) }

    private static func launchMissionControl(arguments: [String]) {
        guard let url = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: "com.apple.exposelauncher") else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = arguments
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    func tearDown() {
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observer = nil
    }
}
