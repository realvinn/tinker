import TouchBarCore

/// Netflix removes its `[data-uia=video-title]` overlay from the DOM while the on-screen controls
/// are hidden, so a *playing* Netflix tab reports `playing␟␟␟…␟Netflix` — state and position are
/// right, show/episode are blank. These cover the two places that blankness used to break.
func runBrowserTitleHoldTests() {
    suite("shouldHoldPreviousText")

    let ph = nowPlayingPlaceholder

    // Same source, blank title mid-episode: hold the text so the episode name doesn't blink out.
    expect(shouldHoldPreviousText(newTitle: ph, newSource: .browser, isPlaying: true,
                                  sourceSite: "Netflix", previousTitle: "Episode 5",
                                  previousSource: .browser),
           "same source + blank title while playing -> hold previous text")

    // THE BUG: a blank-titled browser read while the bar shows music is a SOURCE SWAP. Holding
    // there left Spotify's title/artist painted over Netflix's album art and scrubber.
    expect(!shouldHoldPreviousText(newTitle: ph, newSource: .browser, isPlaying: true,
                                   sourceSite: "Netflix", previousTitle: "Tragedy",
                                   previousSource: .music),
           "source swap must repaint even when the new title is blank")

    // The mirror case: swapping back to music must repaint too.
    expect(!shouldHoldPreviousText(newTitle: ph, newSource: .music, isPlaying: true,
                                   sourceSite: "", previousTitle: "Episode 5",
                                   previousSource: .browser),
           "swap back to music repaints")

    // A real title always paints.
    expect(!shouldHoldPreviousText(newTitle: "Episode 6", newSource: .browser, isPlaying: true,
                                   sourceSite: "Netflix", previousTitle: "Episode 5",
                                   previousSource: .browser),
           "a non-blank title always repaints")

    // Paused with a blank title is genuinely nothing to show — don't hold.
    expect(!shouldHoldPreviousText(newTitle: ph, newSource: .browser, isPlaying: false,
                                   sourceSite: "Netflix", previousTitle: "Episode 5",
                                   previousSource: .browser),
           "not playing -> no hold")

    // Nothing meaningful was on screen before, so there is nothing worth holding.
    expect(!shouldHoldPreviousText(newTitle: ph, newSource: .browser, isPlaying: true,
                                   sourceSite: "Netflix", previousTitle: ph,
                                   previousSource: .browser),
           "previous text was the placeholder -> no hold")

    // A music source carries no sourceSite, so the browser-only hold can't apply to it.
    expect(!shouldHoldPreviousText(newTitle: ph, newSource: .music, isPlaying: true,
                                   sourceSite: "", previousTitle: "Tragedy",
                                   previousSource: .music),
           "no sourceSite -> no hold")

    suite("carryForwardBrowserTitle")

    let titled = NowPlaying(state: .playing, artist: "My Name", title: "Episode 5",
                            position: 10, duration: 100, album: "E5", sourceSite: "Netflix")
    // The exact read Tinker gets mid-episode: playing, positioned, but blank show/episode.
    let blank = NowPlaying(state: .playing, artist: "", title: "",
                           position: 167, duration: 2993, album: "", sourceSite: "Netflix")

    var carried = carryForwardBrowserTitle(blank, previous: titled)
    expect(carried.title == "Episode 5", "blank title refilled from the previous read", carried.title)
    expect(carried.artist == "My Name", "show refilled too", carried.artist)
    expect(carried.album == "E5", "season/episode marker refilled", carried.album)
    // Position must stay live — only the text is carried forward.
    expect(carried.position == 167, "position is NOT carried over", "\(carried.position)")
    expect(carried.duration == 2993, "duration is NOT carried over", "\(carried.duration)")

    // A different site is a different video — never borrow its title.
    let otherSite = NowPlaying(state: .playing, artist: "chan", title: "clip", sourceSite: "YouTube")
    carried = carryForwardBrowserTitle(blank, previous: otherSite)
    expect(carried.title.isEmpty, "never borrow a title across sites", carried.title)

    // A real title is left alone.
    let real = NowPlaying(state: .playing, artist: "My Name", title: "Episode 6",
                          sourceSite: "Netflix")
    expect(carryForwardBrowserTitle(real, previous: titled).title == "Episode 6",
           "a real title is never overwritten")

    // Stopped means the video is gone — don't resurrect its title.
    let stopped = NowPlaying(state: .stopped, artist: "", title: "", sourceSite: "Netflix")
    expect(carryForwardBrowserTitle(stopped, previous: titled).title.isEmpty,
           "a stopped read stays blank")
}
