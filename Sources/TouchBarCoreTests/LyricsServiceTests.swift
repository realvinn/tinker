import TouchBarCore

/// LyricsService's pure helpers: LRC text → timed lines, and picking the active line for a
/// playhead. The network path is exercised live (verified against lrclib.net: Coldplay —
/// "Yellow" returns synced lyrics); these cover the deterministic parsing logic.
func runLyricsTests() {
    suite("LyricsService.parse")

    let lrc = """
    [ti:Yellow]
    [00:32.47]Look at the stars
    [00:36.65]Look how they shine for you
    [01:00]Untimestamped-seconds line
    """
    let lines = LyricsService.parse(lrc: lrc)
    expect(lines.count == 3, "metadata tags and blank lines dropped, 3 lines kept")
    expect(lines[0].text == "Look at the stars", "first line text")
    expect(abs(lines[0].time - 32.47) < 0.001, "mm:ss.xx parsed to seconds")
    expect(abs(lines[1].time - 36.65) < 0.001, "second line time")
    expect(abs(lines[2].time - 60.0) < 0.001, "mm:ss (no fraction) parsed")
    expect(lines.map { $0.time } == lines.map { $0.time }.sorted(), "output sorted by time")

    expect(LyricsService.parse(lrc: "[00:10.00]").isEmpty, "blank lyric line dropped")

    // Repeated-chorus form: several timestamps on one physical line → one entry per time.
    let chorus = LyricsService.parse(lrc: "[00:10.00][01:48.94]Same words again")
    expect(chorus.count == 2, "multi-timestamp line expands to one entry per timestamp")
    expect(chorus[0].time == 10 && chorus[1].time == 108.94, "both timestamps parsed")
    expect(chorus[0].text == "Same words again" && chorus[1].text == "Same words again", "shared text on both")

    // Metadata tags must NOT match as timestamps.
    expect(LyricsService.parse(lrc: "[ti:Yellow][ar:Coldplay]Look at the stars").isEmpty,
           "metadata-only line dropped, not mis-parsed")

    suite("currentLine")

    let sheet = [
        LyricLine(time: 0, text: "intro"),
        LyricLine(time: 30, text: "verse"),
        LyricLine(time: 60, text: "chorus"),
    ]
    expect(LyricsService.currentLine(in: sheet, at: 0)?.text == "intro", "at first line's time")
    expect(LyricsService.currentLine(in: sheet, at: 45)?.text == "verse", "mid-line keeps last started line")
    expect(LyricsService.currentLine(in: sheet, at: 59.9)?.text == "verse", "just before next line")
    expect(LyricsService.currentLine(in: sheet, at: 100)?.text == "chorus", "past end holds final line")
    expect(LyricsService.currentLine(in: [], at: 10) == nil, "empty sheet -> nil")
}
