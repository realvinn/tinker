import CoreGraphics
import Foundation

/// Classifies a single finger's touch stream into tap / horizontal swipe / hold.
///
/// Pure and time-injected (the caller passes each sample's `time`, e.g. `NSEvent.timestamp`)
/// so it is unit-testable without a Touch Bar or timers. The interpreter feeds it `begin` on
/// finger-down, `update` on every move sample AND on a hold-timer tick (so a perfectly still
/// finger still becomes a hold), and `end` on release.
public struct SingleFingerClassifier {
    public enum Event: Equatable {
        case none
        case holdBegan
        case tap
        case swipe(forward: Bool)
    }

    public let holdThreshold: TimeInterval
    public let swipeThreshold: CGFloat
    public let moveTolerance: CGFloat

    private var startX: CGFloat = 0
    private var startTime: TimeInterval = 0
    private var disqualifiedHold = false
    public private(set) var holding = false

    public init(holdThreshold: TimeInterval = 0.35, swipeThreshold: CGFloat = 18, moveTolerance: CGFloat = 10) {
        self.holdThreshold = holdThreshold
        self.swipeThreshold = swipeThreshold
        self.moveTolerance = moveTolerance
    }

    public mutating func begin(x: CGFloat, time: TimeInterval) {
        startX = x
        startTime = time
        disqualifiedHold = false
        holding = false
    }

    /// Emits `.holdBegan` exactly once when the finger has stayed within `moveTolerance` of its
    /// start for `holdThreshold`. A move beyond the tolerance before then disqualifies the hold
    /// for the rest of the gesture (that's a swipe / brightness drag, not a hold).
    public mutating func update(x: CGFloat, time: TimeInterval) -> Event {
        guard !holding else { return .none }
        if abs(x - startX) > moveTolerance { disqualifiedHold = true }
        if !disqualifiedHold, time - startTime >= holdThreshold {
            holding = true
            return .holdBegan
        }
        return .none
    }

    /// On release: if a hold already began, returns `.none` (caller handles the hold's end).
    /// A still finger that only now crosses the threshold still counts as a hold. Otherwise it
    /// is a tap or, if it travelled past `swipeThreshold`, a swipe.
    public mutating func end(x: CGFloat, time: TimeInterval) -> Event {
        if holding { return .none }
        if !disqualifiedHold, time - startTime >= holdThreshold {
            holding = true
            return .holdBegan
        }
        let dx = x - startX
        return abs(dx) >= swipeThreshold ? .swipe(forward: dx > 0) : .tap
    }
}
