import AppKit
import TouchBarCore

/// The passive root view for the Chrome control. It installs no recognizer and never touches an
/// `NSEvent` itself — the single interpreter (`PanContainerView`) classifies the finger and calls
/// these `BarTouchTarget` methods directly, forwarding through closures so `ChromeControlItem`
/// keeps owning the actual toggle/tab/window behavior.
///
/// The intent is dynamic: while Chrome is frontmost, a hold-then-drag switches tabs/windows
/// (`.holdGated`), so a quick drag still dims the screen and only a deliberate hold opens the
/// gesture. When Chrome isn't frontmost there's nothing for the hold to drive, so it falls back
/// to plain `.brightness`.
final class ChromeTouchView: NSView, BarTouchTarget {
    var singleFingerIntent: SingleFingerIntent { ChromeControl.isFrontmost ? .holdGated : .brightness }

    var onTap: (() -> Void)?
    var onDragBegan: (() -> Void)?
    var onDragChanged: ((CGFloat) -> Void)?

    func handleTap() { onTap?() }

    func handleHoldBegan() {
        guard ChromeControl.isFrontmost else { return }
        onDragBegan?()
    }

    func handleHoldChanged(x: CGFloat, width: CGFloat) {
        guard ChromeControl.isFrontmost else { return }
        onDragChanged?(x)
    }
}

/// A Chrome button with gestures:
///   • tap             → show/hide Chrome (toggle, returns to your previous app)
///   • hold, then drag → switches tabs (slow, deliberate movement) or windows (a fast drag) —
///                        one continuous gesture, drag speed picks the mode
final class ChromeControlItem: NSCustomTouchBarItem, WidgetLifecycle {
    private let gestureView = ChromeTouchView()

    private var lastX: CGFloat = .nan
    private var lastMoveTime: CFAbsoluteTime = 0
    private var smoothedSpeed: CGFloat = 0   // pt/s, EMA — smooths per-touch-update jitter
    private var accumulated: CGFloat = 0     // signed movement since the last step

    private let tabStepDistance: CGFloat = 16
    private let windowStepDistance: CGFloat = 44
    /// Above this instantaneous drag speed, a movement counts as "fast" (windows); below it,
    /// "slow" (tabs).
    private let fastSpeedThreshold: CGFloat = 250

    /// While Chrome isn't frontmost this hides via `isHidden`, so the group's NSStackView
    /// DETACHES it (width and spacing both vanish) and the Terminal control — same 34pt width,
    /// adjacent in the config — renders in this exact slot: the Apple-style per-app swap with
    /// no positional shift, just the icon switching.
    private var widthConstraint: NSLayoutConstraint!
    private var frontmostObserver: NSObjectProtocol?
    /// Uniform icon-button width, shared with the terminal/desktop controls it swaps with and every
    /// other glyph button on the bar.
    private let fullWidth: CGFloat = ChipStyle.iconButtonWidth

    private let icon = NSImageView()
    private let counterLabel = NSTextField(labelWithString: "")
    private var revertTimer: Timer?
    private var windowOrdinal = 1
    private let counterWidth: CGFloat = 54

    override init(identifier: NSTouchBarItem.Identifier) {
        super.init(identifier: identifier)

        icon.image = IconLibrary.image(named: "googlechrome")   // white monochrome mark
        icon.imageScaling = .scaleProportionallyDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        // clip the icon when collapsed to 0 width
        ChipStyle.applyPill(to: gestureView)
        gestureView.addSubview(icon)
        widthConstraint = gestureView.widthAnchor.constraint(equalToConstant: fullWidth)
        widthConstraint.isActive = true
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: gestureView.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: gestureView.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: ChipStyle.iconSize),
            icon.heightAnchor.constraint(equalToConstant: ChipStyle.iconSize),
            gestureView.heightAnchor.constraint(equalToConstant: ChipStyle.height),
        ])

        counterLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        counterLabel.alignment = .center
        counterLabel.textColor = .white
        counterLabel.isHidden = true
        counterLabel.translatesAutoresizingMaskIntoConstraints = false
        gestureView.addSubview(counterLabel)
        NSLayoutConstraint.activate([
            counterLabel.centerXAnchor.constraint(equalTo: gestureView.centerXAnchor),
            counterLabel.centerYAnchor.constraint(equalTo: gestureView.centerYAnchor),
        ])

        gestureView.onTap = { ChromeControl.toggle() }
        gestureView.onDragBegan = { [weak self] in
            guard let self else { return }
            self.lastX = .nan
            self.smoothedSpeed = 0
            self.accumulated = 0
            self.windowOrdinal = 1
        }
        gestureView.onDragChanged = { [weak self] x in self?.handleDrag(x: x) }

        self.view = gestureView

        frontmostObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.updateVisibility()
        }
        updateVisibility()
    }

    private func updateVisibility() {
        // Show the Chrome control ONLY while Chrome is frontmost — it swaps with the terminal
        // control (which shows only in Terminal), and neither shows on any other app.
        // isHidden (not zero width): the stack detaches a hidden view, removing its spacing too,
        // so the swap happens in place instead of shifting the neighbouring buttons.
        gestureView.isHidden = !ChromeControl.isFrontmost
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used — this app builds its UI in code")
    }

    /// Drag speed decides the mode per movement — a slow, deliberate drag steps tabs (fine
    /// control), a fast one steps windows (coarse control).
    private func handleDrag(x: CGFloat) {
        let now = CFAbsoluteTimeGetCurrent()
        guard !lastX.isNaN else {
            lastX = x
            lastMoveTime = now
            return
        }
        let dx = x - lastX
        let dt = max(0.001, now - lastMoveTime)
        lastX = x
        lastMoveTime = now

        let instantSpeed = abs(dx) / dt
        smoothedSpeed = smoothedSpeed * 0.7 + instantSpeed * 0.3
        accumulated += dx

        let isFast = smoothedSpeed >= fastSpeedThreshold
        let stepDistance = isFast ? windowStepDistance : tabStepDistance
        guard abs(accumulated) >= stepDistance else { return }

        let forward = accumulated > 0
        if isFast {
            let step = forward ? 1 : -1
            forward
                ? ChromeControl.nextWindow { [weak self] pos in self?.showWindow(pos, step: step) }
                : ChromeControl.previousWindow { [weak self] pos in self?.showWindow(pos, step: step) }
        } else {
            forward
                ? ChromeControl.nextTab { [weak self] pos in self?.showTab(pos) }
                : ChromeControl.previousTab { [weak self] pos in self?.showTab(pos) }
        }
        accumulated = 0
    }

    private func showTab(_ pos: ChromePosition?) {
        guard let pos else { return }
        present("\(pos.index) / \(pos.count)")
    }

    private func showWindow(_ pos: ChromePosition?, step: Int) {
        guard let pos, pos.count > 0 else { return }
        // No stable per-window index after a rotate; track a session ordinal, wrapped to the count.
        windowOrdinal = ((windowOrdinal - 1 + step) % pos.count + pos.count) % pos.count + 1
        present("⧉ \(windowOrdinal) / \(pos.count)")
    }

    private func present(_ text: String) {
        // A switch's AppleScript completion can land after the user has jumped away from Chrome
        // (where this widget collapses to 0). Don't widen/show the counter over a collapsed slot —
        // that would leave an invisible gap until the revert timer. Nothing to show if we're hidden.
        guard ChromeControl.isFrontmost else { return }
        counterLabel.stringValue = text
        counterLabel.isHidden = false
        icon.isHidden = true
        widthConstraint.constant = counterWidth
        revertTimer?.invalidate()
        revertTimer = Timer(timeInterval: 1.0, repeats: false) { [weak self] _ in self?.revert() }
        RunLoop.main.add(revertTimer!, forMode: .common)
    }

    private func revert() {
        counterLabel.isHidden = true
        icon.isHidden = false
        revertTimer = nil
        // Restore the normal icon width — present() widened us to counterWidth to fit the counter,
        // and updateVisibility() only toggles isHidden, so without this the control stays stuck at
        // the wider counter size for the rest of the session (visibly bigger than its swap siblings).
        widthConstraint.constant = fullWidth
        // Then reconcile visibility with the current frontmost app rather than assuming we're shown.
        updateVisibility()
    }

    func tearDown() {
        if let frontmostObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(frontmostObserver)
        }
        frontmostObserver = nil
        revertTimer?.invalidate()
        revertTimer = nil
    }
}
