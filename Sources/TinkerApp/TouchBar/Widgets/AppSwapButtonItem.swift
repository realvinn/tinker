import AppKit
import TouchBarCore

/// A launcher button whose *identity* you cycle by holding it. Tap launches/toggles the app the
/// button currently represents; a hold swaps it to the next app in the list (its icon changes),
/// so a second tap launches that one instead. Configured with a list of apps, e.g. Claude then
/// ChatGPT — tap opens Claude, hold turns it into the ChatGPT button, tap opens ChatGPT, hold
/// swaps back. Uses a passive `PassiveTouchView` (the interpreter drives tap + hold) so tap + hold
/// both fire reliably on the Touch Bar, and shows each app's real icon (no icon assets needed).
final class AppSwapButtonItem: NSCustomTouchBarItem {
    private let gesture = PassiveTouchView()
    private let imageView = NSImageView()
    private let apps: [AppSwapEntry]
    private var index = 0

    init(identifier: NSTouchBarItem.Identifier, apps: [AppSwapEntry]) {
        // Never empty, so tap/index math is always valid.
        self.apps = apps.isEmpty ? [AppSwapEntry(target: .bundleId(""))] : apps
        super.init(identifier: identifier)

        ChipStyle.applyPill(to: gesture)

        imageView.imageScaling = .scaleProportionallyDown
        imageView.translatesAutoresizingMaskIntoConstraints = false
        gesture.addSubview(imageView)
        NSLayoutConstraint.activate([
            gesture.widthAnchor.constraint(equalToConstant: ChipStyle.iconButtonWidth),
            gesture.heightAnchor.constraint(equalToConstant: ChipStyle.height),
            imageView.centerXAnchor.constraint(equalTo: gesture.centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: gesture.centerYAnchor),
            imageView.widthAnchor.constraint(equalToConstant: ChipStyle.iconSize),
            imageView.heightAnchor.constraint(equalToConstant: ChipStyle.iconSize),
        ])

        gesture.onTap = { [weak self] in
            guard let self else { return }
            AppToggle.toggle(self.apps[self.index].target)
        }
        gesture.onHold = { [weak self] in
            guard let self else { return }
            self.index = (self.index + 1) % self.apps.count
            self.updateIcon()
        }
        updateIcon()
        self.view = gesture
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used — this app builds its UI in code")
    }

    private func updateIcon() {
        let app = apps[index]
        // Prefer the configured white template icon (matches the other bar buttons); fall back to
        // the app's own colour icon only when no icon name is given.
        if let name = app.icon, let image = IconLibrary.image(named: name) {
            imageView.image = image
        } else {
            imageView.image = AppSwapButtonItem.appIcon(for: app.target)
        }
    }

    /// The app's real Finder icon — resolved through `IconLibrary` so it gets the same greyscale
    /// treatment, slot size, and cache as every other app icon on the bar (this used to fetch the
    /// full-colour icon itself, at whatever size the workspace handed back).
    private static func appIcon(for target: OpenAppTarget) -> NSImage? {
        switch target {
        case .bundleId(let id): return IconLibrary.image(named: "app:\(id)")
        case .path(let p): return IconLibrary.image(named: "app:\(p)")
        }
    }
}
