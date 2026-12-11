import CoreGraphics
import Testing
@testable import TinkerCore

// Window Layout's pure logic: the rectangle each layout asks for (rounding, gaps, portrait and
// negative-origin displays), the cycle and restore bookkeeping, display-to-display mapping, the
// AppKit/Accessibility coordinate flip, saved settings and the recommended preset. No windows and
// no Accessibility: the app layer only reads a frame, calls `WindowLayoutPlanner`, and writes one.

private let visible = CGRect(x: 0, y: 25, width: 1440, height: 875)

private func rect(_ action: WindowLayoutAction, step: Int = 0, in v: CGRect = visible,
                  gap: Int = 0, almost: Int = 24) -> CGRect {
    WindowGeometry.rect(for: action, step: step, in: v, gap: gap, almostInset: almost)!
}

// MARK: Tiles

@Test func halvesFillTheirHalfOfTheVisibleFrame() {
    #expect(rect(.leftHalf) == CGRect(x: 0, y: 25, width: 720, height: 875))
    #expect(rect(.rightHalf) == CGRect(x: 720, y: 25, width: 720, height: 875))
    #expect(rect(.topHalf) == CGRect(x: 0, y: 25, width: 1440, height: 438))
    #expect(rect(.bottomHalf).maxY == 900)
}

@Test func topAndBottomHalvesMeetOnOneWholePointLine() {
    let top = rect(.topHalf), bottom = rect(.bottomHalf)
    #expect(top.maxY == bottom.minY)
    #expect(top.minY == 25 && bottom.maxY == 900)
    #expect(top.height + bottom.height == 875)
}

@Test func anOddWidthGivesTheRemainingPointToTheRightHalf() {
    let v = CGRect(x: 0, y: 0, width: 1001, height: 600)
    let left = rect(.leftHalf, in: v), right = rect(.rightHalf, in: v)
    #expect(left.maxX == right.minX)
    #expect(left.width + right.width == 1001)
    #expect(left.width == 501 && right.width == 500)   // 500.5 rounds up, in global coordinates
}

@Test func quartersAreTheFourCorners() {
    #expect(rect(.topLeft) == CGRect(x: 0, y: 25, width: 720, height: 438))
    #expect(rect(.topRight).origin == CGPoint(x: 720, y: 25))
    #expect(rect(.bottomLeft).origin == CGPoint(x: 0, y: 463))
    #expect(rect(.bottomRight) == CGRect(x: 720, y: 463, width: 720, height: 437))
}

@Test func thirdsTileTheWidthWithoutGapsOrOverlaps() {
    let l = rect(.leftThird), c = rect(.centreThird), r = rect(.rightThird)
    #expect(l == CGRect(x: 0, y: 25, width: 480, height: 875))
    #expect(c.minX == 480 && c.maxX == 960)
    #expect(r.minX == 960 && r.maxX == 1440)
}

@Test func thirdsOfAWidthThatDoesNotDivideRoundEachLineOnce() {
    let v = CGRect(x: 0, y: 0, width: 1000, height: 500)
    let l = rect(.leftThird, in: v), c = rect(.centreThird, in: v), r = rect(.rightThird, in: v)
    #expect([l.minX, l.maxX, c.maxX, r.maxX] == [0, 333, 667, 1000])
    #expect(l.maxX == c.minX && c.maxX == r.minX)
}

@Test func twoThirdsMeetTheOppositeThird() {
    #expect(rect(.leftTwoThirds) == CGRect(x: 0, y: 25, width: 960, height: 875))
    #expect(rect(.rightTwoThirds) == CGRect(x: 480, y: 25, width: 960, height: 875))
}

@Test func maximiseFillsTheVisibleFrameAndNotMore() {
    #expect(rect(.maximise) == visible)
}

@Test func tilesFollowAPositiveOrNegativeOrigin() {
    let left = CGRect(x: -1920, y: 25, width: 1920, height: 1055)   // a display left of the primary
    #expect(rect(.leftHalf, in: left) == CGRect(x: -1920, y: 25, width: 960, height: 1055))
    #expect(rect(.rightHalf, in: left) == CGRect(x: -960, y: 25, width: 960, height: 1055))
    let above = CGRect(x: 100, y: -1080, width: 1920, height: 1080)   // a display above it
    #expect(rect(.topRight, in: above) == CGRect(x: 1060, y: -1080, width: 960, height: 540))
    #expect(rect(.bottomLeft, in: above) == CGRect(x: 100, y: -540, width: 960, height: 540))
}

@Test func negativeFractionalEdgesRoundTheSameForBothNeighbours() {
    let v = CGRect(x: -1001, y: 0, width: 1001, height: 600)   // the half line is at -500.5
    let left = rect(.leftHalf, in: v), right = rect(.rightHalf, in: v)
    #expect(left.maxX == right.minX)
    #expect(left.width + right.width == 1001)
}

@Test func portraitDisplaysSplitTopAndBottomIntoTallerHalvesOfTheirOwn() {
    let portrait = CGRect(x: 0, y: 0, width: 900, height: 1600)
    #expect(rect(.topHalf, in: portrait) == CGRect(x: 0, y: 0, width: 900, height: 800))
    #expect(rect(.bottomHalf, in: portrait) == CGRect(x: 0, y: 800, width: 900, height: 800))
    #expect(rect(.leftHalf, in: portrait) == CGRect(x: 0, y: 0, width: 450, height: 1600))
}

// MARK: Gaps

@Test func aGapPullsTheOuterEdgesInByTheGap() {
    #expect(rect(.maximise, gap: 8) == CGRect(x: 8, y: 33, width: 1424, height: 859))
}

@Test func aGapLeavesExactlyThatMuchBetweenTwoTilesThatMeet() {
    for gap in [1, 2, 5, 10, 16] {
        let left = rect(.leftHalf, gap: gap), right = rect(.rightHalf, gap: gap)
        #expect(right.minX - left.maxX == CGFloat(gap))
        #expect(left.minX == CGFloat(gap) && 1440 - right.maxX == CGFloat(gap))
        let top = rect(.topHalf, gap: gap), bottom = rect(.bottomHalf, gap: gap)
        #expect(bottom.minY - top.maxY == CGFloat(gap))
    }
}

@Test func anOddGapSplitsWithTheSmallerHalfOnTheLeftOrTopTile() {
    let left = rect(.leftHalf, gap: 5), right = rect(.rightHalf, gap: 5)
    #expect(left.maxX == 718 && right.minX == 723)
}

@Test func aGapAppliesToQuartersAndThirdsToo() {
    let tl = rect(.topLeft, gap: 8), br = rect(.bottomRight, gap: 8)
    #expect(br.minX - tl.maxX == 8 && br.minY - tl.maxY == 8)
    let l = rect(.leftThird, gap: 6), c = rect(.centreThird, gap: 6), r = rect(.rightThird, gap: 6)
    #expect(c.minX - l.maxX == 6 && r.minX - c.maxX == 6)
    #expect(l.minX == 6 && 1440 - r.maxX == 6)
}

@Test func aGapIsClampedToZeroThroughSixteen() {
    #expect(rect(.maximise, gap: -4) == visible)
    #expect(rect(.maximise, gap: 40) == rect(.maximise, gap: 16))
}

@Test func aGapNeverInvertsATinyDisplay() {
    let tiny = CGRect(x: 0, y: 0, width: 20, height: 20)
    let r = rect(.rightThird, in: tiny, gap: 16)
    #expect(r.width >= 0 && r.height >= 0)
}

// MARK: Cycling

@Test func leftAndRightHalvesCycleHalfThirdTwoThirdsOnTheirSide() {
    #expect([0, 1, 2, 3].map { rect(.leftHalf, step: $0).width } == [720, 480, 960, 720])
    #expect(rect(.rightHalf, step: 1) == CGRect(x: 960, y: 25, width: 480, height: 875))
    #expect(rect(.rightHalf, step: 2) == CGRect(x: 480, y: 25, width: 960, height: 875))
    #expect(rect(.leftHalf, step: 1).minX == 0)
}

@Test func topAndBottomHalvesCycleVertically() {
    let heights = [0, 1, 2].map { rect(.topHalf, step: $0).height }
    #expect(heights == [438, 292, 583])
    #expect(rect(.bottomHalf, step: 1).maxY == 900)
    #expect(rect(.bottomHalf, step: 2).maxY == 900 && rect(.bottomHalf, step: 2).minY == 317)
}

@Test func onlyTheFourHalvesCycle() {
    for action in WindowLayoutAction.allCases {
        #expect(action.cycles == [.leftHalf, .rightHalf, .topHalf, .bottomHalf].contains(action))
    }
}

@Test func theCycleNamesEachStep() {
    #expect(WindowLayoutAction.leftHalf.title(step: 0) == "Left Half")
    #expect(WindowLayoutAction.rightHalf.title(step: 1) == "Right Third")
    #expect(WindowLayoutAction.bottomHalf.title(step: 2) == "Bottom Two-Thirds")
    #expect(WindowLayoutAction.maximise.title(step: 5) == "Maximise")
}

// MARK: Almost maximise and centre

@Test func almostMaximiseLeavesTheConfiguredMargin() {
    #expect(rect(.almostMaximise, almost: 24) == CGRect(x: 24, y: 49, width: 1392, height: 827))
    #expect(rect(.almostMaximise, almost: 0) == visible)
}

@Test func almostMaximiseNeverLeavesLessThanTheGap() {
    #expect(rect(.almostMaximise, gap: 12, almost: 4) == rect(.almostMaximise, gap: 0, almost: 12))
}

@Test func almostMaximiseStaysAWindowOnATinyDisplay() {
    let r = rect(.almostMaximise, in: CGRect(x: 0, y: 0, width: 100, height: 60), almost: 100)
    #expect(r.width >= 1 && r.height >= 1)
}

@Test func centreKeepsTheSizeAndMiddlesIt() {
    let r = WindowGeometry.centred(size: CGSize(width: 800, height: 600), in: visible, gap: 0)
    #expect(r == CGRect(x: 320, y: 163, width: 800, height: 600))   // 162.5 rounds up
}

@Test func centreShrinksAWindowThatDoesNotFit() {
    let r = WindowGeometry.centred(size: CGSize(width: 3000, height: 2000), in: visible, gap: 10)
    #expect(r == CGRect(x: 10, y: 35, width: 1420, height: 855))
}

// MARK: Settling a window that refuses the size

@Test func anOversizedWindowOnTheRightTileKeepsTheRightEdge() {
    let origin = WindowGeometry.settledOrigin(target: rect(.rightHalf), size: CGSize(width: 900, height: 875), bounds: visible)
    #expect(origin == CGPoint(x: 540, y: 25))
}

@Test func anOversizedWindowOnTheLeftTileKeepsTheLeftEdge() {
    let origin = WindowGeometry.settledOrigin(target: rect(.leftHalf), size: CGSize(width: 900, height: 875), bounds: visible)
    #expect(origin == CGPoint(x: 0, y: 25))
}

@Test func anOversizedWindowOnTheCentreThirdIsCentredOnIt() {
    let origin = WindowGeometry.settledOrigin(target: rect(.centreThird), size: CGSize(width: 600, height: 875), bounds: visible)
    #expect(origin.x == 420)
}

@Test func aWindowTallerThanTheScreenIsPinnedToTheTopLeft() {
    let origin = WindowGeometry.settledOrigin(target: rect(.maximise), size: CGSize(width: 2000, height: 1200), bounds: visible)
    #expect(origin == CGPoint(x: 0, y: 25))
}

@Test func aBottomRightTileKeepsItsBottomRightCorner() {
    let origin = WindowGeometry.settledOrigin(target: rect(.bottomRight), size: CGSize(width: 900, height: 600), bounds: visible)
    #expect(origin == CGPoint(x: 540, y: 300))
}

@Test func aGappedTileStillCountsAsTouchingTheEdge() {
    let target = rect(.rightHalf, gap: 16)
    let origin = WindowGeometry.settledOrigin(target: target, size: CGSize(width: 900, height: 600), bounds: visible)
    #expect(origin.x == 524)   // keeps its 16 pt gap: 1440 - 16 - 900
}

@Test func clampedMovesAWindowBackInsideAndShrinksOnlyWhenItMust() {
    let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
    #expect(WindowGeometry.clamped(CGRect(x: 900, y: -50, width: 300, height: 200), into: bounds)
            == CGRect(x: 700, y: 0, width: 300, height: 200))
    #expect(WindowGeometry.clamped(CGRect(x: 0, y: 0, width: 2000, height: 100), into: bounds).width == 1000)
}

// MARK: Displays

private let primary = WindowDisplay(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visible: visible)
private let leftOfPrimary = WindowDisplay(frame: CGRect(x: -1920, y: -180, width: 1920, height: 1080),
                                          visible: CGRect(x: -1920, y: -155, width: 1920, height: 1055))
private let rightOfPrimary = WindowDisplay(frame: CGRect(x: 1440, y: 0, width: 2560, height: 1440),
                                           visible: CGRect(x: 1440, y: 25, width: 2560, height: 1415))

@Test func aWindowIsOnTheDisplayHoldingMostOfIt() {
    let displays = [primary, rightOfPrimary]
    #expect(WindowGeometry.displayIndex(for: CGRect(x: 1000, y: 100, width: 600, height: 400), in: displays) == 0)
    #expect(WindowGeometry.displayIndex(for: CGRect(x: 1300, y: 100, width: 600, height: 400), in: displays) == 1)
}

@Test func aWindowOffEveryDisplayBelongsToTheNearest() {
    let displays = [leftOfPrimary, primary]
    #expect(WindowGeometry.displayIndex(for: CGRect(x: -4000, y: 0, width: 300, height: 300), in: displays) == 0)
    #expect(WindowGeometry.displayIndex(for: CGRect(x: 5000, y: 0, width: 300, height: 300), in: displays) == 1)
    #expect(WindowGeometry.displayIndex(for: .zero, in: []) == nil)
}

@Test func displaysAreOrderedLeftToRightAndWrap() {
    // Listed in a different order from where they sit.
    let displays = [primary, rightOfPrimary, leftOfPrimary]
    #expect(WindowGeometry.adjacentDisplayIndex(from: 0, forward: true, in: displays) == 1)
    #expect(WindowGeometry.adjacentDisplayIndex(from: 1, forward: true, in: displays) == 2)   // wraps to the left one
    #expect(WindowGeometry.adjacentDisplayIndex(from: 2, forward: true, in: displays) == 0)
    #expect(WindowGeometry.adjacentDisplayIndex(from: 2, forward: false, in: displays) == 1)
    #expect(WindowGeometry.adjacentDisplayIndex(from: 0, forward: false, in: displays) == 2)
}

@Test func displaysStackedOnOneLeftEdgeAreOrderedTopToBottom() {
    let top = WindowDisplay(frame: CGRect(x: 0, y: -1080, width: 1920, height: 1080),
                            visible: CGRect(x: 0, y: -1080, width: 1920, height: 1080))
    #expect(WindowGeometry.adjacentDisplayIndex(from: 0, forward: true, in: [top, primary]) == 1)
    #expect(WindowGeometry.adjacentDisplayIndex(from: 1, forward: true, in: [top, primary]) == 0)
}

@Test func aSingleDisplayHasNoNeighbour() {
    #expect(WindowGeometry.adjacentDisplayIndex(from: 0, forward: true, in: [primary]) == nil)
    #expect(WindowGeometry.adjacentDisplayIndex(from: 3, forward: true, in: [primary, primary]) == nil)
}

@Test func aFrameKeepsItsRelativePlaceAndSizeOnTheOtherDisplay() {
    let source = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let destination = CGRect(x: 1000, y: -100, width: 2000, height: 1600)
    let moved = WindowGeometry.mapped(CGRect(x: 100, y: 80, width: 500, height: 400), from: source, to: destination)
    #expect(moved == CGRect(x: 1200, y: 60, width: 1000, height: 800))
}

@Test func aFullDisplayWindowFillsTheOtherDisplayEvenWhenItIsPortrait() {
    let source = CGRect(x: 0, y: 0, width: 1600, height: 900)
    let portrait = CGRect(x: 1600, y: 0, width: 900, height: 1600)
    #expect(WindowGeometry.mapped(source, from: source, to: portrait) == portrait)
}

@Test func aMappedFrameIsWholePointsAndInsideTheDestination() {
    let source = CGRect(x: 0, y: 25, width: 1440, height: 875)
    let destination = CGRect(x: -1920, y: -155, width: 1920, height: 1055)
    let moved = WindowGeometry.mapped(CGRect(x: 1300, y: 600, width: 400, height: 500), from: source, to: destination)
    #expect(destination.contains(moved))
    #expect(moved == moved.integral)
}

// MARK: AppKit and Accessibility coordinates

@Test func theFlipPutsTheMenuBarAtTheTopOfThePrimaryDisplay() {
    let appKit = CGRect(x: 0, y: 0, width: 1440, height: 875)   // visibleFrame: Dock hidden, 25 pt menu bar
    #expect(WindowCoordinates.fromAppKit(appKit, primaryHeight: 900) == visible)
}

@Test func aDisplayAboveThePrimaryHasANegativeAccessibilityY() {
    let above = CGRect(x: 0, y: 900, width: 1440, height: 900)
    #expect(WindowCoordinates.fromAppKit(above, primaryHeight: 900) == CGRect(x: 0, y: -900, width: 1440, height: 900))
}

@Test func aDisplayBelowThePrimaryHasAnAccessibilityYPastItsHeight() {
    let below = CGRect(x: 0, y: -600, width: 1000, height: 600)
    #expect(WindowCoordinates.fromAppKit(below, primaryHeight: 900) == CGRect(x: 0, y: 900, width: 1000, height: 600))
}

@Test func theFlipIsItsOwnInverse() {
    let r = CGRect(x: -200, y: 33, width: 640, height: 480)
    #expect(WindowCoordinates.fromAppKit(WindowCoordinates.fromAppKit(r, primaryHeight: 1117), primaryHeight: 1117) == r)
}

// MARK: Planner

private let win = WindowKey(pid: 100, windowID: 7)
private let otherWin = WindowKey(pid: 100, windowID: 8)
private let start = CGRect(x: 200, y: 200, width: 600, height: 400)

private func move(_ outcome: WindowLayoutOutcome) -> WindowLayoutMove? {
    if case .move(let m) = outcome { return m }
    return nil
}

private func press(_ planner: inout WindowLayoutPlanner, _ action: WindowLayoutAction, key: WindowKey = win,
                   frame: CGRect, at now: Double, displays: [WindowDisplay] = [primary],
                   gap: Int = 0) -> WindowLayoutMove {
    let m = move(planner.plan(action, key: key, frame: frame, displays: displays, gap: gap,
                              almostInset: 24, now: now))!
    planner.commit(m, resultingFrame: m.target, now: now)
    return m
}

@Test func repeatedPressesOfTheSameHalfCycleItsWidth() {
    var planner = WindowLayoutPlanner()
    var frame = start
    var widths: [CGFloat] = []
    for i in 0..<4 {
        let m = press(&planner, .leftHalf, frame: frame, at: Double(i) * 0.5)
        widths.append(m.target.width)
        frame = m.target
    }
    #expect(widths == [720, 480, 960, 720])
}

@Test func theCycleStartsOverForAnotherWindow() {
    var planner = WindowLayoutPlanner()
    let first = press(&planner, .leftHalf, frame: start, at: 0)
    let other = press(&planner, .leftHalf, key: otherWin, frame: first.target, at: 0.5)
    #expect(other.step == 0)
}

@Test func theCycleStartsOverAfterADifferentAction() {
    var planner = WindowLayoutPlanner()
    let a = press(&planner, .leftHalf, frame: start, at: 0)
    let b = press(&planner, .rightHalf, frame: a.target, at: 0.5)
    let c = press(&planner, .leftHalf, frame: b.target, at: 1)
    #expect(b.step == 0 && c.step == 0)
}

@Test func theCycleStartsOverAfterANonCyclingAction() {
    var planner = WindowLayoutPlanner()
    let a = press(&planner, .leftHalf, frame: start, at: 0)
    let b = press(&planner, .maximise, frame: a.target, at: 0.5)
    let c = press(&planner, .leftHalf, frame: b.target, at: 1)
    #expect(c.step == 0)
}

@Test func theCycleStartsOverAfterTheTimeWindow() {
    var planner = WindowLayoutPlanner()
    let a = press(&planner, .leftHalf, frame: start, at: 0)
    let inTime = press(&planner, .leftHalf, frame: a.target, at: WindowLayoutCycle.window)
    #expect(inTime.step == 1)
    let late = press(&planner, .leftHalf, frame: inTime.target, at: WindowLayoutCycle.window * 2 + 1)
    #expect(late.step == 0)
}

@Test func theCycleStartsOverWhenTheUserMovedTheWindowMeanwhile() {
    var planner = WindowLayoutPlanner()
    let a = press(&planner, .leftHalf, frame: start, at: 0)
    let dragged = a.target.offsetBy(dx: 40, dy: 10)
    #expect(press(&planner, .leftHalf, frame: dragged, at: 0.5).step == 0)
}

@Test func theCycleToleratesAWindowThatLandedAPointOff() {
    var planner = WindowLayoutPlanner()
    let a = press(&planner, .leftHalf, frame: start, at: 0)
    let offByOne = CGRect(x: a.target.minX, y: a.target.minY + 1, width: a.target.width - 1, height: a.target.height)
    #expect(press(&planner, .leftHalf, frame: offByOne, at: 0.5).step == 1)
}

@Test func theCycleComparesAgainstWhereAStubbornWindowEndedUp() {
    var planner = WindowLayoutPlanner()
    let m = move(planner.plan(.leftHalf, key: win, frame: start, displays: [primary], gap: 0, almostInset: 24, now: 0))!
    let actual = CGRect(x: 0, y: 25, width: 900, height: 875)   // it would not shrink below 900
    planner.commit(m, resultingFrame: actual, now: 0)
    #expect(press(&planner, .leftHalf, frame: actual, at: 0.5).step == 1)
}

@Test func aNonCyclingLayoutAlwaysTakesItsOnlyStep() {
    var planner = WindowLayoutPlanner()
    let a = press(&planner, .leftThird, frame: start, at: 0)
    #expect(press(&planner, .leftThird, frame: a.target, at: 0.5).step == 0)
}

@Test func theMoveNamesTheCycleStepForTheHUD() {
    var planner = WindowLayoutPlanner()
    let a = press(&planner, .topHalf, frame: start, at: 0)
    let b = press(&planner, .topHalf, frame: a.target, at: 0.5)
    #expect(a.title == "Top Half" && b.title == "Top Third")
}

@Test func theGapReachesThePlannedRectangle() {
    var planner = WindowLayoutPlanner()
    let m = press(&planner, .maximise, frame: start, at: 0, gap: 8)
    #expect(m.target == CGRect(x: 8, y: 33, width: 1424, height: 859))
}

@Test func aTileIsPlannedOnTheDisplayTheWindowIsOn() {
    var planner = WindowLayoutPlanner()
    let onRight = CGRect(x: 2000, y: 200, width: 600, height: 400)
    let m = press(&planner, .leftHalf, frame: onRight, at: 0, displays: [primary, rightOfPrimary])
    #expect(m.target == CGRect(x: 1440, y: 25, width: 1280, height: 1415))
    #expect(!m.crossesDisplay)
    #expect(m.bounds == rightOfPrimary.visible)
}

@Test func restoreGoesBackToTheFrameBeforeTheFirstMove() {
    var planner = WindowLayoutPlanner()
    let a = press(&planner, .leftHalf, frame: start, at: 0)
    let b = press(&planner, .maximise, frame: a.target, at: 5)
    #expect(b.original == a.target)
    let restore = press(&planner, .restore, frame: b.target, at: 10)
    #expect(restore.target == start)
    // Restoring forgets it: with nothing moved since, there is nothing more to restore.
    #expect(planner.plan(.restore, key: win, frame: start, displays: [primary], gap: 0, almostInset: 24, now: 11)
            == .nothingToRestore)
}

@Test func aNewMoveAfterARestoreStartsANewMemory() {
    var planner = WindowLayoutPlanner()
    let a = press(&planner, .leftHalf, frame: start, at: 0)
    _ = press(&planner, .restore, frame: a.target, at: 5)
    let next = CGRect(x: 50, y: 60, width: 500, height: 300)
    let b = press(&planner, .rightHalf, frame: next, at: 10)
    #expect(press(&planner, .restore, frame: b.target, at: 15).target == next)
}

@Test func restoreNeedsAFrameTinkerRemembers() {
    var planner = WindowLayoutPlanner()
    #expect(planner.plan(.restore, key: win, frame: start, displays: [primary], gap: 0, almostInset: 24, now: 0)
            == .nothingToRestore)
}

@Test func restoreIsPerWindow() {
    var planner = WindowLayoutPlanner()
    _ = press(&planner, .leftHalf, frame: start, at: 0)
    #expect(planner.plan(.restore, key: otherWin, frame: start, displays: [primary], gap: 0, almostInset: 24, now: 1)
            == .nothingToRestore)
}

@Test func restorePullsAFrameBackOntoADisplayThatStillExists() {
    var planner = WindowLayoutPlanner()
    let onRight = CGRect(x: 3000, y: 300, width: 800, height: 600)
    _ = press(&planner, .maximise, frame: onRight, at: 0, displays: [primary, rightOfPrimary])
    // The right display was unplugged: the remembered frame is off every display.
    let m = move(planner.plan(.restore, key: win, frame: CGRect(x: 0, y: 25, width: 1440, height: 875),
                              displays: [primary], gap: 0, almostInset: 24, now: 5))!
    #expect(primary.visible.contains(m.target))
    #expect(m.target.size == CGSize(width: 800, height: 600))
}

@Test func theRestoreMemoryIsBounded() {
    var store = WindowRestoreStore()
    for id in 0..<(WindowRestoreStore.capacity + 10) {
        store.remember(start, for: WindowKey(pid: 1, windowID: UInt32(id)))
    }
    #expect(store.count == WindowRestoreStore.capacity)
    #expect(store.original(for: WindowKey(pid: 1, windowID: 0)) == nil)
    #expect(store.original(for: WindowKey(pid: 1, windowID: UInt32(WindowRestoreStore.capacity + 9))) == start)
}

@Test func theRestoreMemoryKeepsTheOldestFrame() {
    var store = WindowRestoreStore()
    store.remember(start, for: win)
    store.remember(CGRect(x: 1, y: 2, width: 3, height: 4), for: win)
    #expect(store.original(for: win) == start)
}

@Test func nextDisplayMapsTheFrameAndCrossesDisplays() {
    var planner = WindowLayoutPlanner()
    let frame = CGRect(x: 144, y: 112.5 + 25, width: 720, height: 437.5)
    let m = press(&planner, .nextDisplay, frame: frame, at: 0, displays: [primary, rightOfPrimary])
    #expect(m.crossesDisplay)
    #expect(m.bounds == rightOfPrimary.visible)
    #expect(rightOfPrimary.visible.contains(m.target))
    #expect(m.target.minX == 1440 + (0.1 * 2560).rounded())
    #expect(m.target.width == 1280)
}

@Test func previousDisplayWrapsToTheLastDisplay() {
    var planner = WindowLayoutPlanner()
    let m = press(&planner, .previousDisplay, frame: CGRect(x: 100, y: 100, width: 400, height: 300), at: 0,
                  displays: [primary, rightOfPrimary])
    #expect(m.bounds == rightOfPrimary.visible)
}

@Test func aDisplayMoveWithOneDisplayIsRefused() {
    var planner = WindowLayoutPlanner()
    #expect(planner.plan(.nextDisplay, key: win, frame: start, displays: [primary], gap: 0, almostInset: 24, now: 0)
            == .onlyOneDisplay)
}

@Test func noDisplaysIsRefused() {
    var planner = WindowLayoutPlanner()
    #expect(planner.plan(.leftHalf, key: win, frame: start, displays: [], gap: 0, almostInset: 24, now: 0)
            == .noDisplays)
}

@Test func centreKeepsTheSizeInThePlan() {
    var planner = WindowLayoutPlanner()
    let m = press(&planner, .centre, frame: start, at: 0)
    #expect(m.target.size == start.size)
    #expect(m.target.midX == visible.midX)
}

@Test func aMoveRemembersItsOriginalOnlyAfterItIsCommitted() {
    var planner = WindowLayoutPlanner()
    _ = planner.plan(.leftHalf, key: win, frame: start, displays: [primary], gap: 0, almostInset: 24, now: 0)
    #expect(planner.restore.count == 0)   // planned, but the write may still have failed
}

// MARK: Actions

@Test func everyActionHasItsOwnIdAndTitles() {
    let all = WindowLayoutAction.allCases
    #expect(Set(all.map(\.rawValue)).count == all.count)
    #expect(Set(all.map(\.menuTitle)).count == all.count)
    #expect(Set(all.map(\.shortcutTitle)).count == all.count)
}

@Test func everyActionBelongsToAGroupAndTheGroupsCoverAllOfThem() {
    for group in WindowLayoutAction.Group.allCases {
        #expect(!WindowLayoutAction.allCases.filter { $0.group == group }.isEmpty)
    }
}

@Test func onlyTheStatelessLayoutsAreGridCells() {
    for action in WindowLayoutAction.allCases {
        let isCell = action.cell() != nil
        #expect(isCell == ![.almostMaximise, .centre, .restore, .nextDisplay, .previousDisplay].contains(action))
    }
}

// MARK: Settings

@Test func settingsDefaultToNoGapAFeedbackHUDAndA24PointMargin() {
    let s = WindowLayoutSettingsStore(store: InMemoryStore()).load()
    #expect(s == WindowLayoutSettings(gap: 0, almostMaximiseInset: 24, showsFeedback: true))
}

@Test func windowLayoutSettingsRoundTripThroughTheStore() {
    let backing = InMemoryStore()
    WindowLayoutSettingsStore(store: backing).save(WindowLayoutSettings(gap: 6, almostMaximiseInset: 40, showsFeedback: false))
    #expect(WindowLayoutSettingsStore(store: backing).load()
            == WindowLayoutSettings(gap: 6, almostMaximiseInset: 40, showsFeedback: false))
    #expect(backing.floats.keys.allSatisfy { $0.hasPrefix("window-layout.") })
    #expect(backing.bools.keys.allSatisfy { $0.hasPrefix("window-layout.") })
}

@Test func settingsClampWhatTheStoreHolds() {
    let backing = InMemoryStore()
    backing.floats[WindowLayoutSettingsStore.gapKey] = 99
    backing.floats[WindowLayoutSettingsStore.almostInsetKey] = -5
    let s = WindowLayoutSettingsStore(store: backing).load()
    #expect(s.gap == 16 && s.almostMaximiseInset == 0)
    backing.floats[WindowLayoutSettingsStore.gapKey] = .nan
    #expect(WindowLayoutSettingsStore(store: backing).load().gap == 0)
}

// MARK: Recommended shortcuts

@Test func theRecommendedPresetCoversEveryActionOnce() {
    #expect(WindowLayoutPreset.bindings.map(\.action) == WindowLayoutAction.allCases)
}

@Test func theRecommendedKeysAreDistinctAndUsableAsGlobalHotkeys() {
    let keys = WindowLayoutPreset.bindings.map(\.key)
    #expect(Set(keys).count == keys.count)
    #expect(keys.allSatisfy { $0.isUsableAsGlobalHotkey })
}

@Test func theRecommendedKeysAvoidTinkersOwnDefaults() {
    // The defaults declared by the other toys: ⌥⌘ T, Z, K, and ⌃⌥⌘ with ↑ ↓ 0 O M.
    let optCmd: KeyCombo.Modifiers = [.option, .command]
    let ctrlOptCmd: KeyCombo.Modifiers = [.control, .option, .command]
    let taken: Set<KeyCombo> = [
        KeyCombo(keyCode: 0x11, modifiers: optCmd), KeyCombo(keyCode: 0x06, modifiers: optCmd),
        KeyCombo(keyCode: 0x28, modifiers: optCmd),
        KeyCombo(keyCode: 0x7E, modifiers: ctrlOptCmd), KeyCombo(keyCode: 0x7D, modifiers: ctrlOptCmd),
        KeyCombo(keyCode: 0x1D, modifiers: ctrlOptCmd), KeyCombo(keyCode: 0x1F, modifiers: ctrlOptCmd),
        KeyCombo(keyCode: 0x2E, modifiers: ctrlOptCmd),
    ]
    #expect(Set(WindowLayoutPreset.bindings.map(\.key)).isDisjoint(with: taken))
}

@Test func theRecommendedKeysAreFreeOfCommandSoNoSystemShortcutIsShadowed() {
    #expect(WindowLayoutPreset.bindings.allSatisfy { !$0.key.modifiers.contains(.command) })
}

@Test func theRecommendedPresetBindsEveryShortcutThroughTheManager() {
    final class Spy: SpyToy {
        override class var descriptor: ToyDescriptor {
            .spy("window-layout", shortcuts: WindowLayoutAction.allCases.map { ToyShortcutSpec(id: $0.rawValue, title: $0.shortcutTitle) })
        }
    }
    let manager = ToyManager(store: InMemoryStore())
    manager.register(Spy.self) { Spy() }
    for (action, key) in WindowLayoutPreset.bindings {
        let ref = ShortcutRef(toyId: "window-layout", shortcutId: action.rawValue)
        #expect(manager.setBinding(key, for: ref) == nil)
    }
    #expect(manager.shortcutRefs.allSatisfy { manager.binding(for: $0) != nil })
}

@Test func thePresetKeyLookupMatchesItsTable() {
    #expect(WindowLayoutPreset.key(for: .leftHalf)?.displayString == "⌃⌥←")
    #expect(WindowLayoutPreset.key(for: .maximise)?.displayString == "⌃⌥↩")
}

@Test func theRecommendedEntriesAreTheTableByShortcutId() {
    #expect(WindowLayoutPreset.recommended.map(\.shortcutId) == WindowLayoutAction.allCases.map(\.rawValue))
    #expect(WindowLayoutPreset.recommended.map(\.key) == WindowLayoutPreset.bindings.map(\.key))
}
