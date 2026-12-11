import TouchBarCore

/// The now-playing marquee. The rule that matters: it restarts when the *text* (or a width)
/// changes, never merely because the controller republished. Republishing every poll is what kept
/// long titles from ever reaching their end.
func runMarqueeTests() {
    suite("Marquee")

    let song = Marquee.Text(title: "A Very Long Song Title That Overflows", subtitle: "Artist · Album",
                            source: "music")

    // Fits: centred, no timer.
    var marquee = Marquee()
    expect(marquee.update(text: song, textWidth: 80, containerWidth: 100, now: 0), "first text restarts")
    expect(marquee.phase == .fits && marquee.wake == .never, "a title that fits never needs a timer")
    expect(abs(marquee.offset - 10) < 0.001, "a fitting title is centred")

    // Overflows by 48 pt: 1 s pause, 2 s scroll at 24 pt/s.
    marquee = Marquee()
    marquee.update(text: song, textWidth: 148, containerWidth: 100, now: 0)
    expect(marquee.phase == .pausedAtStart, "overflowing text starts paused at the start")
    expect(marquee.wake == .at(Marquee.startPause), "the start pause needs one wake-up, not frames")

    marquee.tick(now: 1.5)
    expect(marquee.phase == .scrolling && marquee.wake == .frames, "then scrolls, one frame at a time")
    expect(abs(marquee.offset - -12) < 0.001, "scroll offset is elapsed time × 24 pt/s")

    // THE BUG: the same text republished mid-scroll must not snap it back.
    let restarted = marquee.update(text: song, textWidth: 148, containerWidth: 100, now: 1.6)
    expect(!restarted, "republishing the same text does not restart")
    expect(marquee.phase == .scrolling && abs(marquee.offset - -12) < 0.001, "the scroll carries on")
    expect(!marquee.update(text: song, textWidth: 148.3, containerWidth: 100.2, now: 1.7),
           "sub-point width jitter is not a change")

    // It reaches the end: 48 pt takes 2 s after the 1 s start pause.
    marquee.tick(now: 3.0)
    expect(abs(marquee.offset - -48) < 0.001, "long titles scroll all the way to the end")
    expect(marquee.phase == .pausedAtEnd, "and pause there")
    expect(marquee.wake == .at(3.0 + Marquee.endPause), "the end pause is one wake-up")

    // A late tick crosses phase boundaries from the exact boundary times.
    marquee.tick(now: 3.0 + Marquee.endPause + Marquee.fadeDuration / 2)
    expect(marquee.phase == .fadingOut, "fades out after the end pause")
    expect(abs(marquee.alpha - 0.5) < 0.001, "halfway through the fade is half transparent")
    marquee.tick(now: 3.0 + Marquee.endPause + Marquee.fadeDuration + 0.01)
    expect(marquee.phase == .fadingIn && abs(marquee.offset) < 0.001,
           "jumps back to the start while invisible, then fades in")
    marquee.tick(now: 3.0 + Marquee.endPause + 2 * Marquee.fadeDuration + 0.01)
    expect(marquee.phase == .pausedAtStart && marquee.alpha == 1, "and pauses at the start again")

    // A changed title restarts; so does a changed subtitle or source.
    marquee = Marquee()
    marquee.update(text: song, textWidth: 148, containerWidth: 100, now: 0)
    marquee.tick(now: 2)
    var next = song
    next.title = "Another Long Title That Also Overflows"
    expect(marquee.update(text: next, textWidth: 160, containerWidth: 100, now: 2),
           "a new title restarts the cycle")
    expect(marquee.phase == .pausedAtStart && marquee.offset == 0, "from the start")
    marquee.tick(now: 3.5)
    var swapped = next
    swapped.source = "browser"
    expect(marquee.update(text: swapped, textWidth: 160, containerWidth: 100, now: 3.5),
           "a source swap with the same title restarts")

    // A width change re-measures: wider field → now fits → centred and still.
    marquee = Marquee()
    marquee.update(text: song, textWidth: 148, containerWidth: 100, now: 0)
    marquee.tick(now: 2)
    expect(marquee.update(text: song, textWidth: 148, containerWidth: 200, now: 2),
           "a new field width re-measures")
    expect(marquee.phase == .fits && abs(marquee.offset - 26) < 0.001 && marquee.wake == .never,
           "a field that grew past the title centres it and stops the timer")

    // Sleeping through whole cycles starts over instead of replaying them.
    marquee = Marquee()
    marquee.update(text: song, textWidth: 148, containerWidth: 100, now: 0)
    marquee.tick(now: 1000)
    expect(marquee.phase == .pausedAtStart && marquee.wake == .at(1000 + Marquee.startPause),
           "a tick after a long gap restarts the cycle")
}
