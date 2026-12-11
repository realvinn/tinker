import AppKit

/// A passive tap/(still-)hold target for the Touch Bar. Installs NO gesture recognizer and
/// overrides no `touchesBegan`/`mouseDown` — the single interpreter (`PanContainerView`) reads the
/// raw touches and calls the `BarTouchTarget` hooks. Reuse this wherever a widget just needs a tap
/// (and optionally a still-hold) over its own custom content, instead of hand-rolling a target.
///
/// Not `final` on purpose: `ClockBatteryItem` subclasses it to add a content-based
/// `intrinsicContentSize` (see `ClockTouchView`) while inheriting the passive tap/hold plumbing.
class PassiveTouchView: NSView, BarTouchTarget {
    /// A plain tap resolved by the interpreter.
    var onTap: (() -> Void)?
    /// A still finger that rested past `holdThreshold` — the interpreter's `handleHoldBegan`.
    var onHold: (() -> Void)?
    /// The finger moved after a hold fired (`x` in the bar's coordinates, `width` the bar's).
    var onHoldChanged: ((CGFloat, CGFloat) -> Void)?
    /// The held finger lifted.
    var onHoldEnded: (() -> Void)?
    /// The interpreter took the touch away mid-hold (a second finger landed).
    var onHoldCancelled: (() -> Void)?
    /// A single-finger swipe resolved by the interpreter (only fires when `intent` is `.ownDrag`).
    var onSwipe: ((Bool) -> Void)?

    let holdThreshold: TimeInterval

    /// The single-finger intent reported to the interpreter. Defaults to `.brightness` so every
    /// existing user (clock, visualizer, app-swap, terminal-color, mute, album) is unaffected;
    /// set to `.ownDrag` to have the interpreter route single-finger swipes to `handleSwipe`.
    var intent: SingleFingerIntent = .brightness
    var singleFingerIntent: SingleFingerIntent { intent }

    init(holdThreshold: TimeInterval = 0.35) {
        self.holdThreshold = holdThreshold
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used — this app builds its UI in code")
    }

    func handleTap() { onTap?() }
    func handleHoldBegan() { onHold?() }
    func handleHoldChanged(x: CGFloat, width: CGFloat) { onHoldChanged?(x, width) }
    func handleHoldEnded() { onHoldEnded?() }
    func handleHoldCancelled() { onHoldCancelled?() }
    func handleSwipe(forward: Bool) { onSwipe?(forward) }
}
