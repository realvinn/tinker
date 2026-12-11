import Foundation
import TouchBarCore

func runSingleFingerClassifierTests() {
    suite("SingleFingerClassifier")

    var c = SingleFingerClassifier()
    c.begin(x: 100, time: 0)
    expect(c.update(x: 100, time: 0.1) == .none, "no hold before threshold")
    expect(c.end(x: 101, time: 0.15) == .tap, "still + quick release = tap")

    var swipeForward = SingleFingerClassifier()
    swipeForward.begin(x: 100, time: 0)
    _ = swipeForward.update(x: 130, time: 0.05)   // moved > tolerance, disqualifies hold
    expect(swipeForward.end(x: 140, time: 0.1) == .swipe(forward: true), "fast rightward travel = swipe forward")

    var swipeBackward = SingleFingerClassifier()
    swipeBackward.begin(x: 100, time: 0)
    _ = swipeBackward.update(x: 70, time: 0.05)
    expect(swipeBackward.end(x: 60, time: 0.1) == .swipe(forward: false), "leftward travel = swipe backward")

    var hold = SingleFingerClassifier(holdThreshold: 0.35)
    hold.begin(x: 100, time: 0)
    expect(hold.update(x: 101, time: 0.2) == .none, "not yet")
    expect(hold.update(x: 101, time: 0.4) == .holdBegan, "still past threshold = holdBegan")
    expect(hold.holding, "holding latched")
    expect(hold.update(x: 105, time: 0.5) == .none, "holdBegan fires only once")
    expect(hold.end(x: 105, time: 0.6) == .none, "end after hold returns none")

    var disqualified = SingleFingerClassifier(holdThreshold: 0.35, moveTolerance: 10)
    disqualified.begin(x: 100, time: 0)
    _ = disqualified.update(x: 120, time: 0.1)          // moved 20 > tolerance 10
    expect(disqualified.update(x: 120, time: 0.5) == .none, "moved-too-far never becomes a hold")
    expect(disqualified.end(x: 130, time: 0.6) == .swipe(forward: true), "it's a swipe, not a hold")
}
