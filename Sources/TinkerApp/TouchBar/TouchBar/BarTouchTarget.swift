import AppKit

/// What a single-finger drag over a widget means. The interpreter reads this at finger-down.
enum SingleFingerIntent {
    /// One-finger drag drives display brightness (the default for almost every widget). Tap and
    /// a still hold still reach the widget via `handleTap` / `handleHoldBegan`.
    case brightness
    /// The widget fully owns one finger — brightness never fires. It receives tap / swipe / hold
    /// as its own semantics (the song: play-pause / skip / scrub).
    case ownDrag
    /// Brightness on a quick drag; once the hold fires, the widget takes over the drag
    /// (Chrome-control while Chrome is frontmost: quick drag dims, hold-then-drag switches tabs).
    case holdGated
}

/// Adopted by a widget's root `NSView` so the single interpreter (`PanContainerView`) can, per
/// widget, decide whether a one-finger drag is brightness or the widget's own gesture, and can
/// deliver tap / swipe / hold to it. Nothing here receives touches directly — the interpreter is
/// the sole toucher and calls these.
protocol BarTouchTarget: NSView {
    var singleFingerIntent: SingleFingerIntent { get }
    /// Seconds a still finger must rest before a hold fires. Clock/battery lengthens this so its
    /// cleaning-lock isn't triggered casually.
    var holdThreshold: TimeInterval { get }

    func handleTap()
    /// A quick horizontal flick (only delivered to `.ownDrag` widgets — brightness widgets commit
    /// brightness before a swipe would classify). `forward` = rightwards.
    func handleSwipe(forward: Bool)
    /// The hold threshold was crossed while still. For `.brightness` widgets this is a discrete
    /// action (clock lock); for `.ownDrag` / `.holdGated` it opens a drag the widget then tracks.
    func handleHoldBegan()
    func handleHoldChanged(x: CGFloat, width: CGFloat)
    func handleHoldEnded()
    /// The interpreter took the touch away (e.g. a second finger landed for volume). Tear down
    /// without committing.
    func handleHoldCancelled()
}

extension BarTouchTarget {
    var singleFingerIntent: SingleFingerIntent { .brightness }
    var holdThreshold: TimeInterval { 0.35 }
    func handleTap() {}
    func handleSwipe(forward: Bool) {}
    func handleHoldBegan() {}
    func handleHoldChanged(x: CGFloat, width: CGFloat) {}
    func handleHoldEnded() {}
    func handleHoldCancelled() {}
}
