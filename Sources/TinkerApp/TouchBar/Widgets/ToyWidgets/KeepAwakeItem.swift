import AppKit
import TinkerCore
import TouchBarCore

/// A cup for Keep Awake. Tap starts the session Settings picked for the shortcut, or stops the one
/// that runs (the shortcut's own path, with its HUD). While a session runs the cup is full
/// strength and the time left sits beside it; a session with no end reads "∞".
///
/// The time left is the only thing here that changes by itself, and it changes once a minute: one
/// one-shot timer, booked for the moment the rounded-up minute turns over
/// (`KeepAwakeFace.nextRefresh`, never under a second nor over a minute), exists only while the
/// widget runs, its toy is on and a session with an end is running. Nothing else polls: a start,
/// stop, pause or end arrives as a `ToyWidgetSignal`.
final class KeepAwakeItem: ToyWidgetItem {
    private let iconView = ToyWidgetItem.makeGlyphView()
    private let timeLabel = NSTextField(labelWithString: "")
    private var widthConstraint: NSLayoutConstraint!
    private var iconCentered: NSLayoutConstraint!
    private var iconLeading: NSLayoutConstraint!
    private var timer: Timer?

    /// Room for the longest label ("12h 30m", 50 pt measured at the label's 11 pt semibold digits;
    /// "1h 05m" is 42), fixed so the bar does not shuffle each minute. The label clips rather than
    /// truncates, so anything narrower would cut the "m" off a session of an hour or more.
    private static let labelWidth: CGFloat = 52
    private static let runningWidth: CGFloat = 10 + ChipStyle.iconSize + 3 + labelWidth + 8

    init(identifier: NSTouchBarItem.Identifier) {
        super.init(identifier: identifier, toyID: KeepAwakeToy.descriptor.id,
                   toyName: KeepAwakeToy.descriptor.metadata.name)

        iconView.image = IconLibrary.image(named: KeepAwakeFace.glyph)
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        timeLabel.alignment = .left
        timeLabel.lineBreakMode = .byClipping
        timeLabel.isHidden = true
        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        passiveView.addSubview(iconView)
        passiveView.addSubview(timeLabel)

        widthConstraint = passiveView.widthAnchor.constraint(equalToConstant: ChipStyle.iconButtonWidth)
        iconCentered = iconView.centerXAnchor.constraint(equalTo: passiveView.centerXAnchor)
        iconLeading = iconView.leadingAnchor.constraint(equalTo: passiveView.leadingAnchor, constant: 10)
        iconLeading.isActive = false
        NSLayoutConstraint.activate([
            widthConstraint, iconCentered,
            iconView.centerYAnchor.constraint(equalTo: passiveView.centerYAnchor),
            timeLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 3),
            timeLabel.widthAnchor.constraint(equalToConstant: Self.labelWidth),
            timeLabel.centerYAnchor.constraint(equalTo: passiveView.centerYAnchor),
        ])
        setFaceAlpha(KeepAwakeFace.alpha(.idle))
        start()
    }

    override func refresh() {
        let state = liveToy(KeepAwakeToy.self)?.touchBarState() ?? .idle
        let label = KeepAwakeFace.label(state)
        timeLabel.stringValue = label ?? ""
        timeLabel.isHidden = label == nil
        // The cup moves left to make room for the time, and back to the middle without one.
        iconCentered.isActive = label == nil
        iconLeading.isActive = label != nil
        widthConstraint.constant = label == nil ? ChipStyle.iconButtonWidth : Self.runningWidth
        setFaceAlpha(KeepAwakeFace.alpha(state))
        scheduleRefresh(for: state)
    }

    override func tapped() {
        liveToy(KeepAwakeToy.self)?.toggleFromTouchBar()
    }

    // MARK: The once-a-minute refresh

    /// One timer, for the next turn-over of the label; none when it never changes by itself. Booked
    /// afresh on every refresh, so a start, stop or pause moves it.
    private func scheduleRefresh(for state: KeepAwakeFace.State) {
        timer?.invalidate()
        timer = nil
        guard isRunning, toyIsOn, let delay = KeepAwakeFace.nextRefresh(state) else { return }
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            self?.refresh()
        }
        timer.tolerance = min(1, delay / 4)   // a minute's label does not need exact timing
        // `.common`, so it still fires while the bar is being touched or a menu is open.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    override func unbind() { stopTimer() }
    override func didStop() { stopTimer() }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}
