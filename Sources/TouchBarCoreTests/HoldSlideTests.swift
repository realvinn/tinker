import CoreGraphics
import Foundation
import TouchBarCore

func runHoldSlideTests() {
    suite("HoldSlide: mapping")

    // Relative: the level at the anchor is the start level, whatever the anchor's x.
    var s = HoldSlide()
    s.begin()
    expect(s.phase == .opening, "begin opens the session")
    expect(s.display == nil, "nothing to show before the device reports")
    expect(s.deviceReported(level: 0.5, muted: false) == nil, "the device report alone writes nothing")
    expect(s.phase == .sliding, "a reported level starts sliding")
    expect(s.display == HoldSlide.Display(level: 0.5, muted: false), "shows the device's own level at first")
    expect(s.move(x: 700) == nil, "the first change only anchors: no jump")
    expect(s.display?.level == 0.5, "level still the start level after anchoring")
    let up = s.move(x: 700 + HoldSlide.trackWidth / 4)
    expect(up == HoldSlide.Write(level: 0.75, unmute: false), "a quarter track right adds a quarter", "\(String(describing: up))")
    let down = s.move(x: 700 - HoldSlide.trackWidth / 4)
    expect(down == HoldSlide.Write(level: 0.25, unmute: false), "a quarter track left subtracts a quarter, from the anchor not the last x")
    expect(s.display?.level == 0.25, "display follows the write")

    // Clamp both ends, and the level returns as soon as the finger does.
    expect(s.move(x: 700 + 10_000) == HoldSlide.Write(level: 1, unmute: false), "clamps at full volume")
    expect(s.move(x: 700 + 10_001) == nil, "already at 1: no repeat write")
    expect(s.move(x: 700 - 10_000) == HoldSlide.Write(level: 0, unmute: false), "clamps at silence")
    expect(s.move(x: 700 + HoldSlide.trackWidth / 4) == HoldSlide.Write(level: 0.75, unmute: false),
           "level comes back with the finger after overshooting (absolute against the anchor)")

    // Jitter below 0.1% is not written; a real step is.
    var jitter = HoldSlide()
    jitter.begin()
    _ = jitter.deviceReported(level: 0.4, muted: false)
    _ = jitter.move(x: 300)
    expect(jitter.move(x: 300.1) == nil, "0.1pt of wobble writes nothing")
    expect(jitter.move(x: 301) != nil, "a point of travel writes")
    expect(jitter.changed, "changed is set once a write was issued")

    // A custom track width scales the travel.
    var wide = HoldSlide(trackWidth: 100)
    wide.begin()
    _ = wide.deviceReported(level: 0, muted: false)
    _ = wide.move(x: 0)
    expect(wide.move(x: 50) == HoldSlide.Write(level: 0.5, unmute: false), "100pt track: 50pt is half")
    expect(HoldSlide(trackWidth: 0).trackWidth == 1, "a zero track width is floored, never divides by zero")

    suite("HoldSlide: order of arrival")

    // The finger moves before the HAL read comes back: travel counts from the anchor.
    var early = HoldSlide()
    early.begin()
    expect(early.move(x: 100) == nil, "a move before the report anchors, writes nothing")
    expect(early.move(x: 100 + HoldSlide.trackWidth / 2) == nil, "still nothing without a start level")
    let late = early.deviceReported(level: 0.25, muted: false)
    expect(late == HoldSlide.Write(level: 0.75, unmute: false), "the report applies the travel so far", "\(String(describing: late))")

    // Report with the finger still: no write, but there is something to draw.
    var still = HoldSlide()
    still.begin()
    expect(still.deviceReported(level: 0.6, muted: false) == nil, "report without travel writes nothing")
    expect(still.display?.level == 0.6, "and shows the level")
    expect(still.end() == false, "ending without a change reports no change")

    // Non-finite input is ignored.
    var nan = HoldSlide()
    nan.begin()
    _ = nan.deviceReported(level: 0.5, muted: false)
    _ = nan.move(x: 10)
    expect(nan.move(x: .nan) == nil && nan.move(x: .infinity) == nil, "non-finite x is ignored")
    var nanLevel = HoldSlide()
    nanLevel.begin()
    _ = nanLevel.deviceReported(level: .nan, muted: false)
    expect(nanLevel.phase == .unavailable, "a NaN level counts as no volume control")

    suite("HoldSlide: mute rule")

    // Muted: sliding down keeps it muted; the first rise unmutes, once.
    var muted = HoldSlide()
    muted.begin()
    _ = muted.deviceReported(level: 0.5, muted: true)
    expect(muted.display == HoldSlide.Display(level: 0.5, muted: true), "shows the muted state")
    _ = muted.move(x: 500)
    expect(muted.move(x: 500 - 40) == HoldSlide.Write(level: 0.3, unmute: false), "lowering while muted does not unmute")
    expect(muted.display?.muted == true, "still muted after lowering")
    expect(muted.move(x: 500 - 20) == HoldSlide.Write(level: 0.4, unmute: true), "the first raise unmutes at its own level")
    expect(muted.display == HoldSlide.Display(level: 0.4, muted: false), "no longer muted after the raise")
    expect(muted.move(x: 500) == HoldSlide.Write(level: 0.5, unmute: false), "only the first raise carries the unmute")

    // Merging keeps a pending unmute when a newer write replaces it.
    let merged = HoldSlide.Write(level: 0.4, unmute: true).merged(with: HoldSlide.Write(level: 0.6, unmute: false))
    expect(merged == HoldSlide.Write(level: 0.6, unmute: true), "a coalesced pair keeps the newer level and the unmute")

    // Unmuted device: raising never asks to unmute.
    var loud = HoldSlide()
    loud.begin()
    _ = loud.deviceReported(level: 0.5, muted: false)
    _ = loud.move(x: 0)
    expect(loud.move(x: 20) == HoldSlide.Write(level: 0.6, unmute: false), "unmuted device: no unmute flag")

    // Muted at full volume: the level has nowhere to go, but a slide to the right still unmutes.
    var full = HoldSlide()
    full.begin()
    _ = full.deviceReported(level: 1, muted: true)
    _ = full.move(x: 300)
    expect(full.move(x: 300.1) == nil, "muted at full volume: a resting finger's wobble does not unmute")
    expect(full.display?.muted == true, "still muted after the wobble")
    expect(full.move(x: 300 + 10) == HoldSlide.Write(level: 1, unmute: true),
           "muted at full volume: sliding right unmutes, at the level it already had")
    expect(full.display == HoldSlide.Display(level: 1, muted: false), "and shows it unmuted")
    expect(full.changed, "the unmute alone counts as a change, so the icon is resynced on lift")
    expect(full.move(x: 300 + 40) == nil, "further right at full volume, now unmuted: nothing more to write")

    // Muted at full volume, sliding left: lowers, and stays muted until the finger turns back.
    var fullDown = HoldSlide()
    fullDown.begin()
    _ = fullDown.deviceReported(level: 1, muted: true)
    _ = fullDown.move(x: 300)
    expect(fullDown.move(x: 300 - 40) == HoldSlide.Write(level: 0.8, unmute: false), "muted at full volume: sliding left lowers without unmuting")
    expect(fullDown.display?.muted == true, "still muted")

    // Past the right end and coming back: the first stretch right unmutes once; turning left
    // while still past the end writes nothing, and nothing re-mutes.
    var past = HoldSlide()
    past.begin()
    _ = past.deviceReported(level: 0.9, muted: true)
    _ = past.move(x: 0)
    expect(past.move(x: 100) == HoldSlide.Write(level: 1, unmute: true), "the slide that reaches the end unmutes")
    expect(past.move(x: 60) == nil, "back left while still past the end: no write")
    expect(past.display?.muted == false, "and still unmuted")

    // Past the left end, muted: turning right unmutes even though the level stays at silence.
    var silent = HoldSlide()
    silent.begin()
    _ = silent.deviceReported(level: 0.1, muted: true)
    _ = silent.move(x: 500)
    expect(silent.move(x: 500 - 100) == HoldSlide.Write(level: 0, unmute: false), "past the left end: silence, still muted")
    expect(silent.move(x: 500 - 120) == nil, "further left past the end: nothing to write")
    expect(silent.move(x: 500 - 90) == HoldSlide.Write(level: 0, unmute: true),
           "turning right past the left end unmutes: any rightward slide does")

    // The finger moved right before the device reported: the report applies the unmute.
    var earlyFull = HoldSlide()
    earlyFull.begin()
    _ = earlyFull.move(x: 100)
    _ = earlyFull.move(x: 130)
    expect(earlyFull.deviceReported(level: 1, muted: true) == HoldSlide.Write(level: 1, unmute: true),
           "travel to the right before the report still unmutes a device at full volume")

    // An unmuted device at full volume: sliding right writes nothing at all.
    var loudFull = HoldSlide()
    loudFull.begin()
    _ = loudFull.deviceReported(level: 1, muted: false)
    _ = loudFull.move(x: 0)
    expect(loudFull.move(x: 50) == nil && !loudFull.changed, "unmuted at full volume: a slide right is a no-op")

    suite("HoldSlide: no volume control")

    var none = HoldSlide()
    none.begin()
    expect(none.deviceReported(level: nil, muted: false) == nil, "no level: no write")
    expect(none.phase == .unavailable, "phase says unavailable, so the app shows the HUD message and no slider")
    expect(none.display == nil, "nothing to draw")
    expect(none.move(x: 10) == nil && none.move(x: 500) == nil, "moving over a device with no volume writes nothing")
    expect(none.end() == false, "and ends with no change")

    suite("HoldSlide: traces")

    // Trace: tap. No hold ever fires, so no session exists; moves and ends are inert.
    var tap = HoldSlide()
    expect(tap.phase == .idle, "tap: never begun")
    expect(tap.move(x: 50) == nil, "tap: a stray move before begin does nothing")
    expect(tap.end() == false, "tap: ending an idle slide reports no change")

    // Trace: still hold then lift. Begin, device reports, lift: no write, no change, so the app
    // must not touch mute either (the tap's job).
    var holdLift = HoldSlide()
    holdLift.begin()
    _ = holdLift.deviceReported(level: 0.3, muted: false)
    expect(holdLift.end() == false, "still hold then lift: no change")
    expect(holdLift.phase == .idle, "the session is over")

    // Trace: hold then slide then lift.
    var slide = HoldSlide()
    slide.begin()
    _ = slide.deviceReported(level: 0.3, muted: false)
    _ = slide.move(x: 40)
    _ = slide.move(x: 80)
    expect(slide.end() == true, "hold then slide: changed")
    expect(slide.display == nil && slide.phase == .idle, "ended session shows nothing")
    expect(slide.move(x: 120) == nil, "moves after the end are ignored")
    expect(slide.deviceReported(level: 0.9, muted: false) == nil, "a late device report after the end is ignored")

    // Trace: hold then second finger. The interpreter calls handleHoldCancelled, which ends the
    // session the same way; later moves belong to the two-finger pan and never reach us.
    var cancelled = HoldSlide()
    cancelled.begin()
    _ = cancelled.deviceReported(level: 0.5, muted: false)
    _ = cancelled.move(x: 100)
    _ = cancelled.move(x: 130)
    expect(cancelled.end() == true, "second finger: the session ends, the level it reached stays")
    expect(cancelled.move(x: 300) == nil, "second finger: no further writes from the slide")

    // Trace: bar rebuilt / toy off mid-hold (abort before the device even reported), then a new
    // hold starts clean — nothing leaks across sessions.
    var rebuilt = HoldSlide()
    rebuilt.begin()
    _ = rebuilt.move(x: 10)
    expect(rebuilt.end() == false, "aborted before the report: no change")
    rebuilt.begin()
    _ = rebuilt.deviceReported(level: 0.8, muted: false)
    expect(rebuilt.move(x: 999) == nil, "a new session re-anchors; the old x is gone")
    expect(rebuilt.display?.level == 0.8, "a new session starts from the device's level")
    rebuilt.begin()
    expect(rebuilt.phase == .opening && rebuilt.display == nil, "begin mid-session resets it")

    // Trace: output switched mid-hold. The app pins the device it read at the start, so this type
    // sees one session with one start level: the device switch changes nothing here.
    var switched = HoldSlide()
    switched.begin()
    _ = switched.deviceReported(level: 0.5, muted: false)
    _ = switched.move(x: 0)
    expect(switched.move(x: 20) == HoldSlide.Write(level: 0.6, unmute: false), "device switch: levels stay relative to the pinned start")
    expect(switched.deviceReported(level: 0.1, muted: true) == nil && switched.display?.level == 0.6,
           "a second report in one session is ignored, not re-based")

    // Trace with the classifier, as the interpreter wires it: hold fires at the threshold if the
    // finger stayed within tolerance; a quick drag disqualifies it (that is brightness).
    var held = SingleFingerClassifier(holdThreshold: 0.3)
    held.begin(x: 40, time: 0)
    expect(held.update(x: 41, time: 0.1) == .none, "trace: not yet a hold at 0.1 s")
    expect(held.update(x: 42, time: 0.31) == .holdBegan, "trace: hold fires at 0.3 s")
    var driven = HoldSlide()
    driven.begin()
    _ = driven.deviceReported(level: 0.5, muted: false)
    _ = driven.move(x: 42)
    expect(driven.move(x: 42 + 20) != nil, "trace: sliding after the hold changes the level")
    expect(held.end(x: 62, time: 1.0) == .none, "trace: lifting after a hold is not a tap, so mute is not toggled")

    var quick = SingleFingerClassifier(holdThreshold: 0.3)
    quick.begin(x: 40, time: 0)
    _ = quick.update(x: 70, time: 0.1)
    expect(quick.update(x: 70, time: 0.5) == .none, "trace: a quick drag never becomes a hold")

    var tapOnly = SingleFingerClassifier(holdThreshold: 0.3)
    tapOnly.begin(x: 40, time: 0)
    expect(tapOnly.end(x: 41, time: 0.12) == .tap, "trace: a quick press and release is a tap (toggles mute)")

    suite("HoldSlide: glyph")
    expect(HoldSlide.glyph(level: 0.7, muted: true) == "volume-x", "muted shows the crossed speaker")
    expect(HoldSlide.glyph(level: 0, muted: false) == "volume-x", "silence shows the crossed speaker")
    expect(HoldSlide.glyph(level: 0.3, muted: false) == "volume-1", "quiet shows one wave")
    expect(HoldSlide.glyph(level: 0.5, muted: false) == "volume-1", "half is still one wave")
    expect(HoldSlide.glyph(level: 0.9, muted: false) == "volume-2", "loud shows two waves")

    suite("LatestValueMailbox")
    let box = LatestValueMailbox<Int>()
    expect(box.take() == nil, "empty mailbox has nothing")
    expect(box.post(1) == true, "first post asks for a drain")
    expect(box.post(2) == false, "a post while a drain is pending does not ask again")
    expect(box.post(3) == false, "likewise")
    expect(box.take() == 3, "only the newest value survives")
    expect(box.take() == nil, "then empty, which ends the drain")
    expect(box.post(4) == true, "after a drain ends the next post asks for a new one")
    expect(box.take() == 4, "and delivers it")
    _ = box.take()

    let writes = LatestValueMailbox<HoldSlide.Write>()
    _ = writes.post(HoldSlide.Write(level: 0.4, unmute: true), merging: { $0.merged(with: $1) })
    _ = writes.post(HoldSlide.Write(level: 0.6, unmute: false), merging: { $0.merged(with: $1) })
    expect(writes.take() == HoldSlide.Write(level: 0.6, unmute: true), "coalescing a drag keeps the unmute")

    // A post that lands while the drain is mid-write is picked up by the same drain's next take.
    let busy = LatestValueMailbox<Int>()
    _ = busy.post(1)
    _ = busy.take()                       // the drain is writing 1…
    expect(busy.post(2) == false, "…a post during the write does not start a second drain")
    expect(busy.take() == 2, "…and the running drain loops to it")
}
