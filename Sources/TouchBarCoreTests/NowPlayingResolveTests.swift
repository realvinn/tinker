import TouchBarCore

func runNowPlayingResolveTests() {
    suite("resolveNowPlaying")

    let playingMusic = NowPlaying(state: .playing, artist: "a", title: "song")
    let pausedMusic  = NowPlaying(state: .paused,  artist: "a", title: "song")
    let stoppedMusic = NowPlaying(state: .stopped, artist: "", title: "")
    let playingVideo = NowPlaying(state: .playing, artist: "", title: "vid", album: "Netflix")

    // nudge: no override, both playing -> auto picks browser (existing priority)
    var r = resolveNowPlaying(music: playingMusic, browser: playingVideo, override: nil,
                              newlyPlaying: [], pinMode: .nudge)
    expect(r.shown.source == .browser, "nudge auto: playing browser beats playing music")
    expect(r.keepOverride == nil, "nudge auto keeps no override")

    // nudge: override music held while nothing newly starts (browser already playing)
    r = resolveNowPlaying(music: playingMusic, browser: playingVideo, override: .music,
                          newlyPlaying: [], pinMode: .nudge)
    expect(r.shown.source == .music, "nudge: override music held when no new playback")
    expect(r.keepOverride == .music, "nudge: override retained")

    // nudge: override cleared when a source NEWLY starts playing
    r = resolveNowPlaying(music: pausedMusic, browser: playingVideo, override: .music,
                          newlyPlaying: [.browser], pinMode: .nudge)
    expect(r.shown.source == .browser, "nudge: new playback overrides the pin")
    expect(r.keepOverride == nil, "nudge: override cleared on new playback")

    // nudge: override cleared when its source becomes unavailable (stopped)
    r = resolveNowPlaying(music: stoppedMusic, browser: playingVideo, override: .music,
                          newlyPlaying: [], pinMode: .nudge)
    expect(r.shown.source == .browser, "nudge: unavailable override falls to auto")
    expect(r.keepOverride == nil, "nudge: unavailable override cleared")

    // sticky: override music held EVEN when browser newly starts playing
    r = resolveNowPlaying(music: pausedMusic, browser: playingVideo, override: .music,
                          newlyPlaying: [.browser], pinMode: .sticky)
    expect(r.shown.source == .music, "sticky: override survives new playback")
    expect(r.keepOverride == .music, "sticky: override retained through new playback")

    // sticky: override cleared only when its source stops
    r = resolveNowPlaying(music: stoppedMusic, browser: playingVideo, override: .music,
                          newlyPlaying: [], pinMode: .sticky)
    expect(r.shown.source == .browser, "sticky: cleared when override source stops")
    expect(r.keepOverride == nil, "sticky: override cleared when unavailable")

    suite("nextSource")
    expect(nextSource(current: .music, available: [.music, .browser]) == .browser, "music -> browser")
    expect(nextSource(current: .browser, available: [.music, .browser]) == .music, "browser -> music")
    expect(nextSource(current: .none, available: [.music, .browser]) == .music, "none -> first (music)")
    expect(nextSource(current: .music, available: [.music]) == nil, "only current available -> nil")
    expect(nextSource(current: .browser, available: [.music]) == .music, "current absent -> the one available")
    expect(nextSource(current: .music, available: []) == nil, "nothing available -> nil")
}
