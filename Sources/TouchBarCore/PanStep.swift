import Foundation

/// Turns a continuous horizontal pan into discrete up/down steps.
///
/// A finger dragging across the Touch Bar produces a stream of positions. We want one
/// brightness/volume notch per `stepDistance` points of travel, in whichever direction —
/// like the physical keys. This accumulator is pure so the stepping is testable without
/// touching hardware; the effectful part (which control to nudge) lives in the app.
public struct PanStepper {
    /// Points of travel per emitted step. ~8pt feels close to the hardware keys.
    public let stepDistance: CGFloat

    private var anchor: CGFloat = 0
    private var started = false

    public init(stepDistance: CGFloat = 8) {
        self.stepDistance = max(1, stepDistance)
    }

    /// Begin a new gesture at `position` (the x location where the pan started).
    public mutating func begin(at position: CGFloat) {
        anchor = position.isFinite ? position : 0
        started = true
    }

    /// Feed the current x position. Returns the number of steps crossed since the last
    /// emission: positive = moved right (up), negative = moved left (down), 0 = not enough
    /// travel yet. The anchor advances by exactly the steps consumed, so fractional travel
    /// is preserved across calls.
    public mutating func update(to position: CGFloat) -> Int {
        guard started, position.isFinite else { return 0 }
        let delta = position - anchor
        let steps = (delta / stepDistance).rounded(.towardZero)
        guard steps != 0 else { return 0 }
        anchor += steps * stepDistance
        return Int(steps)
    }

    public mutating func end() {
        started = false
    }
}
