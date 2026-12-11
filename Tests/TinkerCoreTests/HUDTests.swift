import CoreGraphics
import Testing
@testable import TinkerCore

// MARK: Level bar

@Test func levelClampsToItsTrack() {
    #expect(HUDLevel(0.5)?.fraction == 0.5)
    #expect(HUDLevel(-0.2)?.value == 0)
    #expect(HUDLevel(1.4)?.value == 1)                          // plain 0–1 track
    #expect(HUDLevel(2.5, maxLevel: 2)?.value == 2)
    #expect(HUDLevel(nil) == nil)
    #expect(HUDLevel(.nan) == nil)
    #expect(HUDLevel(0.5, maxLevel: 0)?.maxLevel == 1)         // a track never ends below 1
    #expect(HUDLevel(0.5, maxLevel: .infinity)?.maxLevel == 1)
}

@Test func boostTrackHasATickAtUnity() {
    let boosted = HUDLevel(1.5, maxLevel: 2)!
    #expect(boosted.fraction == 0.75)
    #expect(boosted.unityFraction == 0.5)
    #expect(boosted.isBoosted)
    #expect(boosted.percent == 150)
    let plain = HUDLevel(1, maxLevel: 1)!
    #expect(plain.unityFraction == nil)
    #expect(!plain.isBoosted)
    #expect(HUDLevel(0.333)?.percent == 33)
}

// MARK: Placement

private let left = CGRect(x: -1440, y: 0, width: 1440, height: 900)
private let main = CGRect(x: 0, y: 0, width: 1728, height: 1117)

@Test func screenIsTheOneUnderThePointer() {
    #expect(HUDLayout.screenIndex(containing: CGPoint(x: 100, y: 100), in: [left, main]) == 1)
    #expect(HUDLayout.screenIndex(containing: CGPoint(x: -100, y: 100), in: [left, main]) == 0)
    // AppKit reports the top row as y == maxY, which a half-open test would miss.
    #expect(HUDLayout.screenIndex(containing: CGPoint(x: 100, y: 1117), in: [left, main]) == 1)
    // On a shared edge the first listed screen wins.
    #expect(HUDLayout.screenIndex(containing: CGPoint(x: 0, y: 10), in: [left, main]) == 0)
    // Off every screen (the gap beside a shorter display): the nearest.
    #expect(HUDLayout.screenIndex(containing: CGPoint(x: -20, y: 1000), in: [left, main]) == 1)
    #expect(HUDLayout.screenIndex(containing: .zero, in: []) == nil)
}

@Test func capsuleSitsInTheTopRightCorner() {
    let visible = CGRect(x: 0, y: 0, width: 1728, height: 1084)    // below a 33 pt menu bar
    let frame = HUDLayout.frame(size: CGSize(width: 280, height: 60), in: visible)
    #expect(frame == CGRect(x: 1728 - 16 - 280, y: 1084 - 12 - 60, width: 280, height: 60))
    // On a screen left of the main one, in global coordinates.
    let other = HUDLayout.frame(size: CGSize(width: 280, height: 60), in: left)
    #expect(other.maxX == left.maxX - 16); #expect(other.maxY == left.maxY - 12)
    // Too big for a tiny visible frame: pulled back inside it.
    let tiny = CGRect(x: 100, y: 100, width: 200, height: 40)
    #expect(HUDLayout.frame(size: CGSize(width: 280, height: 60), in: tiny).origin == CGPoint(x: 100, y: 100))
}

// MARK: Timeline

private final class Recorder {
    var steps: [HUDTimeline.Step] = []
}

private func timeline(_ scheduler: ManualScheduler, _ recorder: Recorder) -> HUDTimeline {
    HUDTimeline(holdDuration: 1.2, fadeDuration: 0.25, releaseAfter: 10, scheduler: scheduler) {
        recorder.steps.append($0)
    }
}

@Test func showHoldsThenFadesThenOrdersOutThenReleases() {
    let clock = ManualScheduler(); let rec = Recorder()
    let hud = timeline(clock, rec)
    hud.show()
    #expect(rec.steps == [.appear]); #expect(hud.phase == .visible)
    clock.advance(by: 1.1)
    #expect(rec.steps == [.appear])
    clock.advance(by: 0.15)                          // 1.25: past the 1.2 s hold
    #expect(rec.steps == [.appear, .fadeOut(0.25)]); #expect(hud.phase == .fading)
    clock.advance(by: 0.25)                          // 1.5: the fade (from 1.2) is over
    #expect(rec.steps.last == .orderOut); #expect(hud.phase == .parked)
    clock.advance(by: 9.9)                           // 11.4: not yet 10 s after the order-out
    #expect(rec.steps.last == .orderOut)
    clock.advance(by: 0.1)
    #expect(rec.steps == [.appear, .fadeOut(0.25), .orderOut, .release]); #expect(hud.phase == .hidden)
    #expect(clock.pendingCount == 0)                 // released: nothing left booked
}

@Test func repeatedShowsExtendTheHoldWithoutReappearing() {
    let clock = ManualScheduler(); let rec = Recorder()
    let hud = timeline(clock, rec)
    hud.show()
    clock.advance(by: 1.0); hud.show()
    clock.advance(by: 1.0); hud.show()
    #expect(rec.steps == [.appear])
    #expect(clock.pendingCount == 1)                 // one booking, not one per show
    clock.advance(by: 1.25)
    #expect(rec.steps == [.appear, .fadeOut(0.25)])
}

@Test func showDuringTheFadeCancelsIt() {
    let clock = ManualScheduler(); let rec = Recorder()
    let hud = timeline(clock, rec)
    hud.show(); clock.advance(by: 1.3)
    #expect(hud.phase == .fading)
    hud.show()
    #expect(rec.steps == [.appear, .fadeOut(0.25), .cancelFade]); #expect(hud.phase == .visible)
    clock.advance(by: 1.1)                           // 2.4: the old order-out (1.45) never fired
    #expect(rec.steps.last == .cancelFade)
    clock.advance(by: 0.15)                          // 2.55: past the new hold (2.5)
    #expect(rec.steps.last == .fadeOut(0.25))
}

@Test func showWhileParkedReappearsWithoutARelease() {
    let clock = ManualScheduler(); let rec = Recorder()
    let hud = timeline(clock, rec)
    hud.show(); clock.advance(by: 6.5)               // ordered out at 1.45
    #expect(hud.phase == .parked)
    hud.show()
    #expect(rec.steps == [.appear, .fadeOut(0.25), .orderOut, .appear])
    clock.advance(by: 6)                             // 12.5: past the old release (11.45)
    #expect(!rec.steps.contains(.release))
}

@Test func reduceMotionLeavesWithoutAFade() {
    let clock = ManualScheduler(); let rec = Recorder()
    let hud = timeline(clock, rec)
    hud.animatesFade = { false }
    hud.show(); clock.advance(by: 1.25)
    #expect(rec.steps == [.appear, .orderOut]); #expect(hud.phase == .parked)
}

@Test func hideNowSkipsOrShortensTheFade() {
    let clock = ManualScheduler(); let rec = Recorder()
    let hud = timeline(clock, rec)
    hud.show(); hud.hide(animated: false)
    #expect(rec.steps == [.appear, .orderOut])
    hud.hide(); hud.hide(animated: false)            // parked: nothing more
    #expect(rec.steps == [.appear, .orderOut])

    hud.show(); hud.hide()                           // fading …
    hud.hide(animated: false)                        // … cut short
    #expect(rec.steps == [.appear, .orderOut, .appear, .fadeOut(0.25), .orderOut])
    #expect(clock.pendingCount == 1)                 // just the release
}

@Test func hudSitsBelowTheClickingPill() {
    let visible = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let pill = HUDLayout.frame(size: CGSize(width: 120, height: 34), in: visible)
    #expect(pill == CGRect(x: 864, y: 754, width: 120, height: 34))
    let hud = HUDLayout.frame(size: CGSize(width: 280, height: 44), in: visible, below: pill)
    #expect(hud == CGRect(x: 704, y: 702, width: 280, height: 44))   // top 8 pt under the pill
    #expect(!hud.intersects(pill))
    // No pill, or a pill on another screen: the usual corner.
    let usual = HUDLayout.frame(size: CGSize(width: 280, height: 44), in: visible)
    #expect(HUDLayout.frame(size: CGSize(width: 280, height: 44), in: visible, below: nil) == usual)
    let elsewhere = pill.offsetBy(dx: 2000, dy: 0)
    #expect(HUDLayout.frame(size: CGSize(width: 280, height: 44), in: visible, below: elsewhere) == usual)
}
