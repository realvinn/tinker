import TouchBarCore

/// The carousel's timing, worked out once per sheet (the extra delay used to be re-read from
/// UserDefaults for every line on every frame).
func runLyricSheetTests() {
    suite("LyricSheet")

    let lines = [
        LyricLine(time: 10, text: "one"),
        LyricLine(time: 13, text: "two"),     // 3 s gap → 0.3 s takeover delay
        LyricLine(time: 14, text: "three"),   // 1 s gap → clamped up to 0.1 s
        LyricLine(time: 24, text: "four"),    // 10 s gap → clamped down to 0.6 s
    ]
    let sheet = LyricSheet(lines: lines)
    expect(sheet.effectiveTimes.count == 4, "one effective time per line")
    expect(abs(sheet.effectiveTimes[0] - 10.1) < 1e-9, "the first line takes over 0.1 s after its stamp")
    expect(abs(sheet.effectiveTimes[1] - 13.3) < 1e-9, "0.1 s per second of the gap it follows")
    expect(abs(sheet.effectiveTimes[2] - 14.1) < 1e-9, "short gaps clamp to 0.1 s")
    expect(abs(sheet.effectiveTimes[3] - 24.6) < 1e-9, "long gaps clamp to 0.6 s")

    let delayed = LyricSheet(lines: lines, extraDelay: 0.4)
    expect(abs(delayed.effectiveTimes[1] - 13.7) < 1e-9, "the user's extra delay adds on")
    expect(abs(delayed.effectiveTimes[0] - 10.1) < 1e-9, "but not to the first line (unchanged rule)")
    expect(LyricSheet(lines: lines, extraDelay: 9).extraDelay == 2, "extra delay clamps at 2 s")
    expect(LyricSheet(lines: lines, extraDelay: -1).extraDelay == 0, "and at 0")

    expect(sheet.lineIndex(at: 10.05) == nil, "before the first takeover: no current line")
    expect(sheet.lineIndex(at: 10.1) == 0, "at a takeover the line is current")
    expect(sheet.lineIndex(at: 13.2) == 0, "a stamp passed but its delay not yet: previous line")
    expect(sheet.lineIndex(at: 30) == 3, "past the end holds the last line")
    expect(LyricSheet.empty.lineIndex(at: 5) == nil && LyricSheet.empty.isEmpty, "an empty sheet has no line")

    // Tempo: median of the in-range gaps [1, 3, 10] is 3 s → 1.0.
    expect(abs(sheet.tempoScale - 1) < 1e-9, "a 3 s median gap is normal tempo")
    let fast = LyricSheet(lines: (0..<6).map { LyricLine(time: Double($0) * 1.5, text: "x") })
    expect(abs(fast.tempoScale - 1.4) < 1e-9, "short gaps clamp the tempo at 1.4")
    expect(LyricSheet(lines: Array(lines.prefix(2))).tempoScale == 1, "two lines are too few to judge")

    runLyricStillnessTests()
}

/// Frames the carousel may skip: only those provably identical to the one before.
private func runLyricStillnessTests() {
    suite("LyricSheet: still frames")

    let lines = [
        LyricLine(time: 10, text: "one"),
        LyricLine(time: 13, text: "two"),     // takes over at 13.3
        LyricLine(time: 17, text: "three"),   // 4 s gap → 0.4 s takeover → 17.4
        LyricLine(time: 40, text: "four"),    // 23 s gap: an instrumental break after "three"; 40.6
    ]
    let sheet = LyricSheet(lines: lines)

    // Line "two" runs 13.3 → 17.4: span 4.1 s, so it glides from 16.2.
    let two = sheet.timeline(of: 1)
    expect(abs(two.start - 13.3) < 1e-9 && abs(two.end - 17.4) < 1e-9, "the timeline runs between takeovers")
    expect(abs(two.glideStart - 16.2) < 1e-9, "the glide is the last 1.2 s of the span")
    // The last line has no next one: 12 s span, gliding for its last 1.2 s.
    let last = sheet.timeline(of: 3)
    expect(abs(last.end - (40.6 + 12)) < 1e-9 && abs(last.glideStart - (40.6 + 10.8)) < 1e-9,
           "the last line's span is 12 s")
    // A line capped at 20 s: the span ends 20 s on however far the next one is.
    expect(abs(LyricSheet(lines: [LyricLine(time: 0, text: "a"), LyricLine(time: 50, text: "b")])
        .timeline(of: 0).end - 20.1) < 1e-9, "a span is capped at 20 s")
    // Under 1.2 s the glide covers the whole line.
    let quick = LyricSheet(lines: [LyricLine(time: 0, text: "a"), LyricLine(time: 0.8, text: "b"),
                                   LyricLine(time: 1.6, text: "c")])
    expect(abs(quick.timeline(of: 1).glideStart - quick.timeline(of: 1).start) < 1e-9,
           "a line shorter than the glide glides throughout")

    expect(sheet.isStill(from: 14, to: 14.03), "inside a hold, two frames are the same")
    expect(sheet.isStill(from: 14.03, to: 14), "and a small step back too")
    expect(sheet.isStill(from: 13.3, to: 16.2), "up to the moment the glide begins")
    expect(!sheet.isStill(from: 16.1, to: 16.3), "a frame that crosses into the glide changes")
    expect(!sheet.isStill(from: 16.5, to: 16.53), "inside the glide every frame changes")
    expect(!sheet.isStill(from: 17.3, to: 17.5), "across a takeover the line changes")
    expect(!sheet.isStill(from: 11, to: 15), "a seek across lines changes")
    expect(!sheet.isStill(from: 3, to: 3.03), "before the first line the dancer moves")
    expect(!sheet.isStill(from: 9, to: 11), "from the pre-song dancer onto the first line changes")
    // "three" holds from 17.4, then a break: the gap to 40.6 is over 12 s until 28.6.
    expect(!sheet.isStill(from: 20, to: 20.03), "a break's dancer moves while it is shown")
    expect(!sheet.isStill(from: 28.0, to: 28.5), "right up to the end of the break")
    expect(sheet.isStill(from: 28.7, to: 29), "after it the next line is simply waiting: still again")
    expect(!sheet.isStill(from: 36.5, to: 36.53), "until the glide, capped at 20 s into the span, begins")
    expect(sheet.isInBreak(line: 2, at: 20) && !sheet.isInBreak(line: 2, at: 30), "break detection is by the gap left")
    expect(!sheet.isInBreak(line: 3, at: 50), "the last line has no gap after it")
    // The last line holds for 10.8 s, then glides.
    expect(sheet.isStill(from: 45, to: 45.03), "the last line is still while it is held")
    expect(!sheet.isStill(from: 51.5, to: 51.53), "and moves in its last 1.2 s")
    expect(LyricSheet.empty.isStill(from: 1, to: 2) == false, "an empty sheet has nothing to skip")
}

