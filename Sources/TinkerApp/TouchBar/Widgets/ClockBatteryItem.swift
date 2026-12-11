import AppKit
import QuartzCore
import TouchBarCore

/// Clock and battery in one widget: `14:03  [icon] 87%`. The digits change on the minute and the
/// battery when IOKit reports a power-source change; nothing polls. The colon BLINKS, on for a
/// second and off the next, which reads as the seconds ticking by: it is its own layer running a
/// Core Animation loop, so blinking costs the app no wake-ups (and it holds still while Reduce
/// Motion is on, following the setting live, or while the bar is suspended). Tap swaps between
/// the configured 24-hour format (plain white) and 12-hour, where the text is tinted by time of
/// day — yellow through the day (6am–6pm), purple overnight — as an ambient day/night cue
/// (12-hour without it would be ambiguous). Hold-down (still, ~1.2s) toggles cleaning-mode lock —
/// the long 1.2s `holdThreshold` keeps that immune to accidental triggers while wiping the bar.
final class ClockBatteryItem: NSCustomTouchBarItem, WidgetLifecycle {
    private let format: String
    /// The digits, with every colon painted clear (so it still takes its width).
    private let timeLabel = NSTextField(labelWithString: "")
    /// The same text laid exactly over `timeLabel`, with everything BUT the colons painted clear:
    /// the blinking layer. Same string, same font, same frame, so its colons land exactly in the
    /// gaps the digits layer leaves, whatever glyph the font picks for a colon between digits.
    private let colonLabel = BlinkingLabel(labelWithString: "")
    private let batteryIcon = NSImageView()
    private let batteryLabel = NSTextField(labelWithString: "")
    private var ticker: ClockTicker?
    private var powerWatcher: PowerSourceWatcher?
    /// Follows the Reduce Motion setting while watching, so the colon stops or starts blinking the
    /// moment it is switched, not at the next rebuild.
    private var reduceMotionObserver: NSObjectProtocol?
    /// The `ClockTouchView` wrapping the labels; its intrinsic width tracks the content, so we
    /// invalidate it whenever the clock/battery content changes width.
    private weak var holdView: ClockTouchView?
    /// Tap toggles 12-hour mode (with AM/PM tint); 24-hour is the plain-white default.
    /// Not persisted — resets to the configured format on relaunch/reload.
    private var use12Hour = false
    private var shownTime: (text: String, tint: NSColor)?
    private var shownBattery: BatteryStatus??
    /// Widths the pill was last sized for; the layout is invalidated only when they change.
    private var sizedFor: (time: CGFloat, battery: CGFloat, iconHidden: Bool)?

    init(identifier: NSTouchBarItem.Identifier, format: String) {
        self.format = format
        super.init(identifier: identifier)

        // Larger and semibold: this cluster is the bar's at-a-glance status readout, and at the
        // default 13pt regular it was the only text on the bar still at system default weight while
        // its neighbours run 14-15pt bold/semibold. Monospaced digits keep the width steady so the
        // clock doesn't jitter as the minutes tick.
        for label in [timeLabel, colonLabel, batteryLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 15, weight: .semibold)
        }
        // Square, and the same glyph size every other pill uses (was 18 wide with no height).
        NSLayoutConstraint.activate([
            batteryIcon.widthAnchor.constraint(equalToConstant: ChipStyle.iconSize),
            batteryIcon.heightAnchor.constraint(equalToConstant: ChipStyle.iconSize),
        ])

        let stack = NSStackView(views: [timeLabel, batteryIcon, batteryLabel])
        stack.orientation = .horizontal
        stack.spacing = ChipStyle.iconLabelSpacing
        stack.translatesAutoresizingMaskIntoConstraints = false

        // 1.2s hold matches the old long-press duration so the cleaning-lock stays deliberate.
        let holdView = ClockTouchView(holdThreshold: 1.2)
        holdView.onTap = { [weak self] in
            guard let self else { return }
            self.use12Hour.toggle()
            self.refreshClock()
        }
        holdView.onHold = { TouchBarController.shared.toggleCleaning() }
        // The one bare-text widget on a bar of pills — give it the same chip so the right-hand
        // status cluster reads as part of the same set of controls.
        ChipStyle.applyPill(to: holdView)
        holdView.addSubview(stack)

        // The colon layer rides on top of the digits, pinned to them (not part of the stack, so
        // it never takes a slot or a spacing of its own).
        colonLabel.translatesAutoresizingMaskIntoConstraints = false
        colonLabel.setAccessibilityElement(false)   // `timeLabel` already carries the time
        for orientation in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            colonLabel.setContentHuggingPriority(.defaultLow, for: orientation)
            colonLabel.setContentCompressionResistancePriority(.defaultLow, for: orientation)
        }
        holdView.addSubview(colonLabel)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: holdView.leadingAnchor, constant: ChipStyle.hInset),
            stack.trailingAnchor.constraint(equalTo: holdView.trailingAnchor, constant: -ChipStyle.hInset),
            stack.centerYAnchor.constraint(equalTo: holdView.centerYAnchor),
            holdView.heightAnchor.constraint(equalToConstant: ChipStyle.height),
            colonLabel.leadingAnchor.constraint(equalTo: timeLabel.leadingAnchor),
            colonLabel.trailingAnchor.constraint(equalTo: timeLabel.trailingAnchor),
            colonLabel.topAnchor.constraint(equalTo: timeLabel.topAnchor),
            colonLabel.bottomAnchor.constraint(equalTo: timeLabel.bottomAnchor),
        ])
        self.view = holdView
        self.holdView = holdView

        ticker = ClockTicker(format: format) { [weak self] in self?.refreshClock() }
        powerWatcher = PowerSourceWatcher { [weak self] in self?.refreshBattery() }
        refreshClock()
        refreshBattery()
        startWatching()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used — this app builds its UI in code")
    }

    private func startWatching() {
        ticker?.start()
        powerWatcher?.start()
        if reduceMotionObserver == nil {
            reduceMotionObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.followReduceMotion() }
            }
        }
        followReduceMotion()
    }

    private func stopWatching() {
        ticker?.stop()
        powerWatcher?.stop()
        if let reduceMotionObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(reduceMotionObserver)
            self.reduceMotionObserver = nil
        }
        colonLabel.isBlinking = false
    }

    /// The colon blinks unless Reduce Motion is on; then it holds still.
    private func followReduceMotion() {
        colonLabel.isBlinking = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func refreshClock() {
        let now = Date()
        // 24-hour uses the configured format and stays white; 12-hour drops the AM/PM text and
        // conveys time of day through the tint instead: yellow for daytime (6am–6pm), purple for
        // night (6pm–6am).
        // "hh" (zero-padded 12-hour) keeps the width fixed so tapping between 12h/24h
        // doesn't shift the layout: 7:25 PM renders as "07:25", same width as "19:25".
        let text = clockTitle(date: now, format: use12Hour ? "hh:mm" : format)
        let hour = Calendar.current.component(.hour, from: now)
        let tint: NSColor = !use12Hour ? .labelColor
            : ((6..<18).contains(hour) ? .systemYellow : .systemPurple)
        if let shownTime, shownTime.text == text, shownTime.tint == tint { return }
        shownTime = (text, tint)

        timeLabel.attributedStringValue = styled(text, tint: tint, colonsOnly: false)
        colonLabel.attributedStringValue = styled(text, tint: tint, colonsOnly: true)
        resizeIfNeeded()
    }

    /// The time in `tint` with the colons painted clear (the digits layer), or with only the colons
    /// showing (`colonsOnly`, the blinking layer). A clear glyph still takes its width, so both
    /// layers lay out identically.
    private func styled(_ text: String, tint: NSColor, colonsOnly: Bool) -> NSAttributedString {
        let font = timeLabel.font as Any
        let attributed = NSMutableAttributedString(string: text, attributes: [
            .foregroundColor: colonsOnly ? NSColor.clear : tint,
            .font: font,
        ])
        let ns = text as NSString
        var searchStart = 0
        while searchStart < ns.length {
            let found = ns.range(of: ":", range: NSRange(location: searchStart, length: ns.length - searchStart))
            if found.location == NSNotFound { break }
            attributed.addAttribute(.foregroundColor, value: colonsOnly ? tint : NSColor.clear, range: found)
            searchStart = found.location + found.length
        }
        return attributed
    }

    private func refreshBattery() {
        let status = BatteryItem.readStatus()
        // Time-remaining estimates change often and show nothing here.
        if let shownBattery, shownBattery == status { return }
        shownBattery = .some(status)

        batteryLabel.stringValue = batteryTitle(status)
        if let image = IconLibrary.image(named: batteryIconName(status)) {
            batteryIcon.image = image
            batteryIcon.isHidden = false
        } else {
            batteryIcon.isHidden = true
        }
        resizeIfNeeded()
    }

    /// Re-sizes the pill only when its content's width actually changed. Monospaced digits keep
    /// the clock's width steady, so most minutes (and every blink) cost no layout at all.
    private func resizeIfNeeded() {
        let current = (time: timeLabel.intrinsicContentSize.width,
                       battery: batteryLabel.intrinsicContentSize.width,
                       iconHidden: batteryIcon.isHidden)
        if let sizedFor, sizedFor == current { return }
        sizedFor = current
        holdView?.invalidateIntrinsicContentSize()
    }

    func suspend() { stopWatching() }

    /// Time and charge moved on while paused: read both now, then follow them again.
    func resume() {
        refreshClock()
        refreshBattery()
        startWatching()
    }

    func tearDown() {
        stopWatching()
        ticker = nil
        powerWatcher = nil
    }
}

/// A passive tap/hold target that also reports a content-based intrinsic width, so
/// `BarContainerItem`'s required content-hugging actually resists stretching. Without this, a plain
/// `NSView` (or bare `PassiveTouchView`) has no intrinsic size, so when it wraps the clock/battery
/// labels and sits last in the layout chain it stretches to fill all the slack instead of letting
/// the flexible widgets absorb it. Call `invalidateIntrinsicContentSize()` when the wrapped
/// content's size changes.
final class ClockTouchView: PassiveTouchView {
    override var intrinsicContentSize: NSSize {
        let content = subviews.first?.fittingSize.width ?? NSView.noIntrinsicMetric
        // The wrapped stack is inset by hInset on both sides, so the view is that much wider than
        // its content — without this the pill under-reports its width and clips the battery text.
        let width = content > 0 ? content + ChipStyle.hInset * 2 : NSView.noIntrinsicMetric
        return NSSize(width: width, height: NSView.noIntrinsicMetric)
    }
}

/// A label whose layer blinks, shown for a second and hidden the next, as a repeating Core
/// Animation keyframe animation that the render server runs on its own: no timer, no app
/// wake-ups. It is discrete, so Core Animation asks for one frame per flip, not one per display
/// refresh (`CARenderer.nextFrameTime()` lands on the next flip; a linear fade asks for every
/// frame). The phase follows the wall clock's seconds (shown on even ones). The animation is
/// re-added whenever the label lands in a window, in case AppKit rebuilt its backing layer.
final class BlinkingLabel: NSTextField {
    var isBlinking = false {
        didSet { if isBlinking != oldValue { updateBlink() } }
    }

    private static let animationKey = "tinker.blink"

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateBlink()
    }

    private func updateBlink() {
        wantsLayer = true
        guard let layer else { return }
        layer.removeAnimation(forKey: Self.animationKey)
        guard isBlinking else { return }   // the model opacity stays 1: a steady colon

        let blink = CAKeyframeAnimation(keyPath: "opacity")
        blink.values = [1, 0]
        blink.keyTimes = [0, 0.5, 1]   // discrete: one more key time than values
        blink.calculationMode = .discrete
        blink.duration = 2
        blink.repeatCount = .infinity
        blink.isRemovedOnCompletion = false
        // Start in the past so the cycle is already `phase` seconds in: on for even seconds.
        let phase = Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2)
        blink.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - phase
        layer.add(blink, forKey: Self.animationKey)
    }
}
