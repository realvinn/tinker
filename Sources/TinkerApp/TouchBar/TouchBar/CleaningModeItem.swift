import AppKit

/// Full-bar takeover shown while cleaning mode is active (built the same "sole full-width
/// item" way as BarContainerItem, so it gets the same automatic full-width treatment from
/// SystemModal). Touches are otherwise inert — nothing is wired to tap/swipe — so wiping the
/// surface can't trigger anything; only a still long-press (via LongPressView, immune to the
/// continuous motion of an actual wipe) calls `onUnlock`. A sparkle slides back and forth for
/// a bit of life while a countdown label auto-unlocks after `duration` seconds.
final class CleaningModeItem: NSCustomTouchBarItem, WidgetLifecycle {
    private let root = LongPressView()
    private let sparkle = NSImageView()
    private let countdownLabel = NSTextField(labelWithString: "")
    private var slideLeading: NSLayoutConstraint!
    private var slideOffset: CGFloat = 0
    private var slideDirection: CGFloat = 1
    private var slideTimer: Timer?
    private var countdownTimer: Timer?
    private var secondsLeft: Int

    init(identifier: NSTouchBarItem.Identifier, duration: Int, onUnlock: @escaping () -> Void) {
        self.secondsLeft = duration
        super.init(identifier: identifier)

        root.onLongPress = onUnlock

        countdownLabel.font = .systemFont(ofSize: 12, weight: .medium)
        countdownLabel.alignment = .center
        countdownLabel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(countdownLabel)

        sparkle.image = IconLibrary.image(named: "sparkles")
        sparkle.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(sparkle)

        let slideLeading = sparkle.leadingAnchor.constraint(equalTo: root.leadingAnchor)
        NSLayoutConstraint.activate([
            countdownLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            countdownLabel.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            slideLeading,
            sparkle.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            sparkle.widthAnchor.constraint(equalToConstant: 18),
            sparkle.heightAnchor.constraint(equalToConstant: 18),
        ])
        self.slideLeading = slideLeading

        self.view = root
        updateCountdownLabel()

        // 10% slack on both, as on the bar's other timers, so the system can batch the wake-ups.
        let slide = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.slideTick() }
        slide.tolerance = 1.0 / 300.0
        RunLoop.main.add(slide, forMode: .common)
        slideTimer = slide

        let countdown = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in self?.tickCountdown() }
        countdown.tolerance = 0.1
        RunLoop.main.add(countdown, forMode: .common)
        countdownTimer = countdown
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used — this app builds its UI in code")
    }

    private func tickCountdown() {
        secondsLeft = max(0, secondsLeft - 1)
        updateCountdownLabel()
    }

    private func updateCountdownLabel() {
        countdownLabel.stringValue = "🧼 Cleaning… \(secondsLeft)s — hold to unlock"
    }

    private func slideTick() {
        let travel = root.bounds.width - 18
        guard travel > 0 else { return }
        let pointsPerSecond: CGFloat = 40
        slideOffset += (pointsPerSecond / 30) * slideDirection
        if slideOffset >= travel { slideOffset = travel; slideDirection = -1 }
        if slideOffset <= 0 { slideOffset = 0; slideDirection = 1 }
        slideLeading.constant = slideOffset
    }

    func tearDown() {
        slideTimer?.invalidate()
        slideTimer = nil
        countdownTimer?.invalidate()
        countdownTimer = nil
    }
}

/// Full-bar takeover while a Clean Mode session (the `cleanmode` helper) runs. The helper freezes
/// the system's Touch Bar renderers but spares Tinker, whose audio taps must keep running, so
/// this item stands in for Tinker's bar: a still line of text with nothing wired to it, no
/// gesture and no timer. The helper's own unlock paths (Touch ID, holding Esc, the countdown) end
/// the session, and Tinker takes it down when the helper exits.
final class CleanModeLockItem: NSCustomTouchBarItem {
    override init(identifier: NSTouchBarItem.Identifier) {
        super.init(identifier: identifier)
        let root = NSView()
        let label = NSTextField(labelWithString: "Clean Mode: unlock with Touch ID or by holding Esc")
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: root.centerYAnchor),
        ])
        view = root
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used — this app builds its UI in code")
    }
}
