import Foundation
import TouchBarCore

/// The event-driven now-playing pipeline: notification parsing, playhead extrapolation, read
/// bookkeeping, audio gating and the "nothing playing → no timers" rule.
func runNowPlayingSyncTests() {
    runParseRateAndAppTests()
    runSpotifyNotificationTests()
    runMusicNotificationTests()
    runApplyPlayerEventTests()
    runPlayheadClockTests()
    runReadGateTests()
    runAudioGatingTests()
    runMergeBrowserReadTests()
    runPollPlanTests()
    runReviewFixTests()
}

private func near(_ a: Double, _ b: Double, _ eps: Double = 1e-9) -> Bool { abs(a - b) <= eps }

private func runParseRateAndAppTests() {
    suite("parseNowPlaying rate + app")
    let d = nowPlayingDelimiter
    let video = parseNowPlaying("playing\(d)Chan\(d)Clip\(d)\(d)12.5\(d)300\(d)\(d)YouTube\(d)1.5\(d)Google Chrome")
    expect(near(video.rate, 1.5), "9th field is the playback rate", "\(video.rate)")
    expect(video.app == "Google Chrome", "10th field is the app", video.app)
    expect(video.sourceSite == "YouTube", "site still parsed with the extra fields")
    expect(near(video.position, 12.5) && near(video.duration, 300), "position/duration unaffected")

    let old = parseNowPlaying("playing\(d)A\(d)B\(d)\(d)1\(d)2\(d)Album\(d)Netflix")
    expect(near(old.rate, 1) && old.app == "", "8-field (older) output -> rate 1, no app")

    let bad = parseNowPlaying("playing\(d)A\(d)B\(d)\(d)1\(d)2\(d)\(d)\(d)NaN\(d)Safari")
    expect(near(bad.rate, 1), "unusable rate falls back to 1", "\(bad.rate)")
    let huge = parseNowPlaying("playing\(d)A\(d)B\(d)\(d)1\(d)2\(d)\(d)\(d)99\(d)Safari")
    expect(near(huge.rate, 1), "absurd rate falls back to 1", "\(huge.rate)")

    let music = parseNowPlaying("paused\(d)Artist\(d)Song\(d)https://x\(d)42.25\(d)200\(d)LP\(d)\(d)1\(d)Spotify")
    expect(music.app == "Spotify" && music.sourceSite == "", "music read carries its app, empty site")
    expect(music.trackID == "", "10-field output -> no track ID")
    let withID = parseNowPlaying("playing\(d)A\(d)B\(d)\(d)1\(d)2\(d)LP\(d)\(d)1\(d)Spotify\(d)spotify:track:xyz")
    expect(withID.trackID == "spotify:track:xyz" && withID.app == "Spotify", "11th field is the track ID")
    expect(withID.with(state: .paused, position: 3).trackID == "spotify:track:xyz"
           && withID.with(source: .music).trackID == "spotify:track:xyz", "copies keep the track ID")
    expect(music.with(source: .music).app == "Spotify", "with(source:) keeps the app")
    expect(near(music.with(source: .music).rate, 1), "with(source:) keeps the rate")

    let carried = carryForwardBrowserTitle(
        NowPlaying(state: .playing, artist: "", title: "", position: 5, duration: 10,
                   sourceSite: "Netflix", rate: 2, app: "Safari"),
        previous: NowPlaying(state: .playing, artist: "Show", title: "Ep", sourceSite: "Netflix"))
    expect(carried.title == "Ep" && near(carried.rate, 2) && carried.app == "Safari",
           "carryForwardBrowserTitle keeps the live read's rate and app")
}

private func runSpotifyNotificationTests() {
    suite("parseSpotifyPlaybackNotification")

    // The shape captured live (dnlisten.out): NSNumber values, Duration in ms.
    let full: [AnyHashable: Any] = [
        "Player State": "Playing", "Name": "Weird Fishes", "Artist": "Radiohead",
        "Album": "In Rainbows", "Album Artist": "Radiohead", "Track ID": "spotify:track:abc",
        "Duration": NSNumber(value: 318_000), "Playback Position": NSNumber(value: 12.75),
        "Has Artwork": NSNumber(value: true), "Popularity": NSNumber(value: 70),
    ]
    guard let e = parseSpotifyPlaybackNotification(full) else {
        expect(false, "full Spotify payload parses"); return
    }
    expect(e.app == .spotify && e.state == .playing, "state Playing -> .playing")
    expect(e.title == "Weird Fishes" && e.artist == "Radiohead" && e.album == "In Rainbows",
           "track fields")
    expect(e.duration.map { near($0, 318) } == true, "Duration ms -> seconds", "\(String(describing: e.duration))")
    expect(e.position.map { near($0, 12.75) } == true, "Playback Position is seconds")
    expect(e.trackID == "spotify:track:abc", "Track ID", "\(String(describing: e.trackID))")
    expect(e.hasTrack, "full payload names a track")

    // Pausing sends only the state.
    let pause = parseSpotifyPlaybackNotification(["Player State": "Paused"])
    expect(pause?.state == .paused, "pause notification -> .paused")
    expect(pause?.hasTrack == false && pause?.position == nil && pause?.trackID == nil,
           "pause notification is state-only")

    expect(parseSpotifyPlaybackNotification(["Player State": "Stopped"])?.state == .stopped, "Stopped")
    expect(parseSpotifyPlaybackNotification([:]) == nil, "no Player State -> nil")
    expect(parseSpotifyPlaybackNotification(["Player State": "Buffering"]) == nil, "unknown state -> nil")

    // Swift-native numbers (as tests or a bridged dictionary may hand over) work too.
    let native = parseSpotifyPlaybackNotification(["Player State": "Playing", "Name": "x",
                                                   "Duration": 200_000, "Playback Position": 3])
    expect(native?.duration.map { near($0, 200) } == true, "Int duration")
    expect(native?.position.map { near($0, 3) } == true, "Int position")

    // A position in milliseconds would pin the playhead at the end; it is brought back.
    let ms = parseSpotifyPlaybackNotification(["Player State": "Playing", "Name": "x",
                                               "Duration": 200_000, "Playback Position": 61_500.0])
    expect(ms?.position.map { near($0, 61.5) } == true, "a millisecond position is converted",
           "\(String(describing: ms?.position))")
    let late = parseSpotifyPlaybackNotification(["Player State": "Playing", "Name": "x",
                                                 "Duration": 200_000, "Playback Position": 199.0])
    expect(late?.position.map { near($0, 199) } == true, "a late in-range position is left alone")
}

private func runMusicNotificationTests() {
    suite("parseMusicPlayerInfo")
    let info: [AnyHashable: Any] = [
        "Player State": "Playing", "Name": "Song", "Artist": "Band", "Album": "LP",
        "Total Time": NSNumber(value: 245_000), "PersistentID": NSNumber(value: Int64(123)),
    ]
    let e = parseMusicPlayerInfo(info)
    expect(e?.app == .music && e?.state == .playing, "Music Playing")
    expect(e?.title == "Song" && e?.artist == "Band" && e?.album == "LP", "Music track fields")
    expect(e?.duration.map { near($0, 245) } == true, "Total Time ms -> seconds")
    expect(e?.position == nil, "Music never reports a position")
    expect(parseMusicPlayerInfo(["Player State": "Paused"])?.state == .paused, "Music Paused")
    expect(parseMusicPlayerInfo(["Name": "x"]) == nil, "Music without a state -> nil")
}

private func runApplyPlayerEventTests() {
    suite("applyPlayerEvent")

    let spotifyPlaying = NowPlaying(state: .playing, artist: "Radiohead", title: "Weird Fishes",
                                    artworkURL: "https://art", position: 40, duration: 318,
                                    album: "In Rainbows", app: "Spotify")

    // Pause: state-only, same app -> applied in place at the extrapolated position, no read.
    var r = applyPlayerEvent(PlayerEvent(app: .spotify, state: .paused), to: spotifyPlaying)
    expect(r.music.state == .paused && near(r.music.position, 40), "pause freezes at the current position")
    expect(r.music.artworkURL == "https://art" && r.music.title == "Weird Fishes", "pause keeps the track")
    expect(!r.needsRead, "a pause needs no script")

    // Resume with a full payload for the same track: position from the notification, no read.
    r = applyPlayerEvent(PlayerEvent(app: .spotify, state: .playing, title: "Weird Fishes",
                                     artist: "Radiohead", album: "In Rainbows", duration: 318,
                                     position: 41.5),
                         to: spotifyPlaying.with(state: .paused, position: 40))
    expect(r.music.state == .playing && near(r.music.position, 41.5), "resume takes the posted position")
    expect(r.music.artworkURL == "https://art", "same track keeps its artwork")
    expect(!r.needsRead, "same-track resume needs no script")

    // New track: shown at once, artwork blank until the one read fetches it.
    r = applyPlayerEvent(PlayerEvent(app: .spotify, state: .playing, title: "Nude", artist: "Radiohead",
                                     album: "In Rainbows", duration: 255, position: 0.2),
                         to: spotifyPlaying)
    expect(r.music.title == "Nude" && near(r.music.position, 0.2) && near(r.music.duration, 255),
           "track change applied immediately")
    expect(r.music.artworkURL == "https://art" && r.music.app == "Spotify",
           "new track keeps the old cover until the read (no placeholder flash), app set")
    expect(r.needsRead, "track change reads once (Spotify artwork URL)")

    // Music never sends a position: applied, then read for it.
    r = applyPlayerEvent(PlayerEvent(app: .music, state: .playing, title: "Song", artist: "Band",
                                     album: "LP", duration: 245), to: .nothing)
    expect(r.music.app == "Music" && r.music.state == .playing && near(r.music.position, 0),
           "Music track shown at 0 until read")
    expect(r.needsRead, "Music event reads for the position")

    // Another player pausing never hides the one playing.
    r = applyPlayerEvent(PlayerEvent(app: .music, state: .paused, title: "Song", artist: "Band"),
                         to: spotifyPlaying)
    expect(r.music == spotifyPlaying && !r.needsRead, "Music pausing leaves playing Spotify alone")

    // ...but the other player starting to play takes over.
    r = applyPlayerEvent(PlayerEvent(app: .music, state: .playing, title: "Song", artist: "Band"),
                         to: spotifyPlaying)
    expect(r.music.app == "Music" && r.music.state == .playing, "a player starting takes over")
    expect(r.music.artworkURL == "", "another player never inherits Spotify's cover")

    // A state-only event for a player that isn't shown can't name a track: read.
    r = applyPlayerEvent(PlayerEvent(app: .spotify, state: .playing), to: .nothing)
    expect(r.music == .nothing && r.needsRead, "state-only event with nothing shown -> read")

    // Stopped: the shown player stopped -> blank + read (the other player may have a track).
    r = applyPlayerEvent(PlayerEvent(app: .spotify, state: .stopped), to: spotifyPlaying)
    expect(r.music == .nothing && r.needsRead, "shown player stopped -> nothing, then read")
    r = applyPlayerEvent(PlayerEvent(app: .music, state: .stopped), to: spotifyPlaying)
    expect(r.music == spotifyPlaying && !r.needsRead, "a player we aren't showing stopped -> ignored")
}

private func runPlayheadClockTests() {
    suite("PlayheadClock")
    let clock = PlayheadClock(position: 10, sampledAt: 100, isPlaying: true, rate: 1, duration: 60)
    expect(near(clock.position(at: 100), 10), "at the sample")
    expect(near(clock.position(at: 107.5), 17.5), "advances with wall time while playing")
    expect(near(clock.position(at: 95), 10), "a time before the sample never runs it backward")
    expect(near(clock.position(at: 1000), 60), "clamped to the duration")

    let paused = PlayheadClock(position: 10, sampledAt: 100, isPlaying: false, duration: 60)
    expect(near(paused.position(at: 500), 10), "frozen while paused")

    let fast = PlayheadClock(position: 0, sampledAt: 0, isPlaying: true, rate: 1.5)
    expect(near(fast.position(at: 4), 6), "rate 1.5 -> 1.5 s per second")
    expect(near(fast.position(at: 1e6), 1.5e6), "unknown duration -> no upper clamp")
    let broken = PlayheadClock(position: 0, sampledAt: 0, isPlaying: true, rate: .nan)
    expect(near(broken.position(at: 4), 4), "an unusable rate runs at 1")
    let stalled = PlayheadClock(position: 7, sampledAt: 0, isPlaying: true, rate: 0)
    expect(near(stalled.position(at: 4), 7), "rate 0 (stalled video) holds")

    // NowPlaying.advanced: the published snapshot and its stamp describe one line.
    let np = NowPlaying(state: .playing, artist: "a", title: "t", position: 20, duration: 200)
    let later = np.advanced(from: 50, to: 58)
    expect(near(later.position, 28), "advanced carries position to now")
    expect(near(PlayheadClock(later, sampledAt: 58).position(at: 61),
                PlayheadClock(np, sampledAt: 50).position(at: 61)),
           "re-anchored snapshot extrapolates identically (no drift from republishing)")
    let pausedNP = np.with(state: .paused, position: 20)
    expect(pausedNP.advanced(from: 0, to: 99) == pausedNP, "paused snapshot is unchanged (still equal)")

    // The lyric playhead contract: position + (now - stamp) while playing. A read sampled at the
    // midpoint of a 0.2 s round trip and published 0.3 s later must still say where the song is.
    let read = NowPlaying(state: .playing, artist: "a", title: "t", position: 30.0, duration: 200)
    let sampledAt = 1000.1
    let published = read.advanced(from: sampledAt, to: 1000.4)
    let stamp = 1000.4
    let lyricPlayhead = published.position + (1003.4 - stamp)
    expect(near(lyricPlayhead, 33.3, 1e-9), "lyrics clock = sample + elapsed since the sample",
           "\(lyricPlayhead)")
}

private func runReadGateTests() {
    suite("ReadGate")
    var gate = ReadGate()
    expect(gate.request(), "idle gate starts a read")
    expect(!gate.request(), "a second request while in flight doesn't start another")
    var landed = gate.land()
    expect(landed.apply && landed.readAgain, "in-flight request folds into one follow-up read")
    expect(gate.inFlight, "gate stays in flight for the follow-up")
    landed = gate.land()
    expect(landed.apply && !landed.readAgain && !gate.inFlight, "follow-up lands, gate idle")

    // Newer truth while a read is in flight: drop the old result, read again.
    _ = gate.request()
    gate.invalidate()
    landed = gate.land()
    expect(!landed.apply && landed.readAgain, "invalidated read is dropped and re-read")
    landed = gate.land()
    expect(landed.apply && !landed.readAgain, "the re-read is applied")

    // Invalidating an idle gate does nothing.
    gate.invalidate()
    expect(gate == ReadGate(), "invalidate with nothing in flight is a no-op")

    _ = gate.request(); _ = gate.request()
    gate.reset()
    expect(gate == ReadGate() && gate.request(), "reset forgets everything")
}

private func runAudioGatingTests() {
    suite("browsersPlayingAudio / musicAppsPlayingAudio")
    func ids(_ pairs: [(String?, String?)]) -> [AudioProcessIdentity] {
        pairs.map { AudioProcessIdentity(bundleID: $0.0, responsibleBundleID: $0.1) }
    }
    expect(browsersPlayingAudio(ids([("com.google.Chrome.helper", "com.google.Chrome")])) == [.chrome],
           "Chrome's audio-service helper -> Chrome")
    expect(browsersPlayingAudio(ids([("com.google.Chrome.helper", nil)])) == [.chrome],
           "Chrome helper by its own ID alone")
    expect(browsersPlayingAudio(ids([("com.apple.WebKit.GPU", "com.apple.Safari")])) == [.safari],
           "WebKit GPU hosted by Safari -> Safari")
    expect(browsersPlayingAudio(ids([("com.apple.WebKit.GPU", "com.example.cline")])).isEmpty,
           "WebKit GPU of another WebKit app is not Safari")
    expect(browsersPlayingAudio(ids([("com.apple.WebKit.GPU", nil)])) == [.safari],
           "WebKit GPU with an unknown host may be Safari's")
    expect(browsersPlayingAudio(ids([("com.hnc.Discord.helper", "com.hnc.Discord"),
                                     ("com.spotify.client", "com.spotify.client"),
                                     (nil, nil)])).isEmpty,
           "Electron helpers, Spotify and afplay are not browsers")
    expect(browsersPlayingAudio(ids([("com.apple.SafariTechnologyPreview", nil)])).isEmpty,
           "a different app sharing the prefix doesn't count")
    expect(browsersPlayingAudio(ids([("com.google.Chrome.helper", nil),
                                     ("com.apple.WebKit.GPU", "com.apple.Safari")])) == [.chrome, .safari],
           "both browsers")

    expect(musicAppsPlayingAudio(ids([("com.spotify.client", nil)])) == [.spotify], "Spotify")
    expect(musicAppsPlayingAudio(ids([("com.apple.Music", nil)])) == [.music], "Music")
    expect(musicAppsPlayingAudio(ids([("com.apple.MusicRecognition", nil)])).isEmpty,
           "a prefix-sharing app is not Music")
    expect(musicAppsPlayingAudio(ids([("com.google.Chrome.helper", nil)])).isEmpty, "Chrome is not music")

    expect(MediaBrowser(bundleID: "com.google.Chrome") == .chrome && MediaBrowser(appName: "Safari") == .safari,
           "MediaBrowser lookups")
    expect(MusicPlayerApp(bundleID: "com.spotify.client") == .spotify
           && MusicPlayerApp.music.notificationName == "com.apple.Music.playerInfo",
           "MusicPlayerApp lookups")
}

private func runMergeBrowserReadTests() {
    suite("mergeBrowserRead")
    let chromePlaying = NowPlaying(state: .playing, artist: "Chan", title: "Clip", position: 10,
                                   duration: 100, sourceSite: "YouTube", app: "Google Chrome")
    let safariPaused = NowPlaying(state: .paused, artist: "", title: "Ep", position: 5, duration: 50,
                                  sourceSite: "Netflix", app: "Safari")

    // Activating Safari (read only Safari) must not clear the video Chrome is playing.
    var m = mergeBrowserRead(.nothing, into: chromePlaying, readApps: ["Safari"])
    expect(m.browser == chromePlaying && !m.tookRead, "unread browser's playing video survives")
    m = mergeBrowserRead(safariPaused, into: chromePlaying, readApps: ["Safari"])
    expect(m.browser == chromePlaying && !m.tookRead, "a paused read doesn't displace a playing one elsewhere")

    // Re-reading the browser that was playing: its answer is the truth, even "nothing".
    m = mergeBrowserRead(.nothing, into: chromePlaying, readApps: ["Google Chrome"])
    expect(m.browser == .nothing && m.tookRead, "re-read browser with no video clears it")
    let paused = chromePlaying.with(state: .paused, position: 12)
    m = mergeBrowserRead(paused, into: chromePlaying, readApps: ["Google Chrome"])
    expect(m.browser.state == .paused && m.tookRead, "re-read browser now paused")

    // A playing read always wins.
    let safariPlaying = safariPaused.with(state: .playing, position: 6)
    m = mergeBrowserRead(safariPlaying, into: chromePlaying, readApps: ["Safari"])
    expect(m.browser.app == "Safari" && m.tookRead, "a playing read takes over")

    // Nothing shown before: take whatever came back.
    m = mergeBrowserRead(safariPaused, into: .nothing, readApps: ["Safari"])
    expect(m.browser == safariPaused && m.tookRead, "first read is taken")

    // Paused elsewhere, newer paused read: the newer one is shown; an empty read keeps the old.
    let chromePaused = chromePlaying.with(state: .paused, position: 10)
    m = mergeBrowserRead(safariPaused, into: chromePaused, readApps: ["Safari"])
    expect(m.browser.app == "Safari" && m.tookRead, "newer paused read replaces an older paused one")
    m = mergeBrowserRead(.nothing, into: chromePaused, readApps: ["Safari"])
    expect(m.browser == chromePaused && !m.tookRead, "empty read keeps the other browser's paused video")

    // Netflix's blank title mid-episode is still carried forward through the merge.
    let blank = NowPlaying(state: .playing, artist: "", title: "", position: 6, duration: 50,
                           sourceSite: "Netflix", app: "Safari")
    m = mergeBrowserRead(blank, into: safariPaused.with(state: .playing, position: 5), readApps: ["Safari"])
    expect(m.browser.title == "Ep" && near(m.browser.position, 6), "blank Netflix title carried forward")
}

private func runPollPlanTests() {
    suite("nowPlayingPollPlan")
    let playing = NowPlaying(state: .playing, artist: "a", title: "t", duration: 100, app: "Spotify")
    let paused = playing.with(state: .paused, position: 3)

    // The target: Spotify paused or closed, no browser audio -> no timer, so no script ever runs.
    var plan = nowPlayingPollPlan(musicAppRunning: true, music: paused, browserAudioPlaying: false, browser: .nothing,
                                  browserIdleReads: 0, shown: paused)
    expect(plan.isIdle, "music paused + no browser audio -> idle (0 scripts)")
    plan = nowPlayingPollPlan(musicAppRunning: false, music: .nothing, browserAudioPlaying: false, browser: .nothing,
                              browserIdleReads: 0, shown: .nothing)
    expect(plan.isIdle, "no player running + no browser audio -> idle")

    plan = nowPlayingPollPlan(musicAppRunning: true, music: playing, browserAudioPlaying: false, browser: .nothing,
                              browserIdleReads: 0, shown: playing)
    expect(plan.musicResync == NowPlayingCadence.musicResync, "playing music re-reads its position")
    expect(plan.displayTick == NowPlayingCadence.displayTick, "playing music ticks the display")
    expect(plan.browserPoll == nil, "no browser audio -> no browser reads")
    expect(NowPlayingCadence.musicResync >= 5 && NowPlayingCadence.musicResync <= 10,
           "music re-read is every 5–10 s")

    plan = nowPlayingPollPlan(musicAppRunning: false, music: playing, browserAudioPlaying: false, browser: .nothing,
                              browserIdleReads: 0, shown: .nothing)
    expect(plan.musicResync == nil, "a player that quit is never read")

    plan = nowPlayingPollPlan(musicAppRunning: false, music: .nothing, browserAudioPlaying: true, browser: .nothing,
                              browserIdleReads: 0, shown: .nothing)
    expect(plan.browserPoll == 3, "browser audio -> poll at 3 s")

    // A muted video playing with no audio: still re-read (so it can't go stale), backing off.
    let muted = NowPlaying(state: .playing, artist: "", title: "clip", duration: 20,
                           sourceSite: "x.com", app: "Google Chrome")
    plan = nowPlayingPollPlan(musicAppRunning: false, music: .nothing, browserAudioPlaying: false,
                              browser: muted, browserIdleReads: 5, shown: muted)
    expect(plan.browserPoll == NowPlayingCadence.browserPollMax, "silent playing video -> slow re-read")
    plan = nowPlayingPollPlan(musicAppRunning: false, music: .nothing, browserAudioPlaying: false,
                              browser: muted.with(state: .paused, position: 3), browserIdleReads: 0,
                              shown: .nothing)
    expect(plan.browserPoll == nil, "paused browser video with no audio -> no reads")

    expect(NowPlayingCadence.browserPoll(idleReads: 1) == 6
           && NowPlayingCadence.browserPoll(idleReads: 3) == 24
           && NowPlayingCadence.browserPoll(idleReads: 4) == 30
           && NowPlayingCadence.browserPoll(idleReads: 1000) == 30,
           "browser poll backs off 3→6→12→24→30 s while nothing plays")
    expect(NowPlayingCadence.tolerance(for: 2) == 0.5, "2 s tick gets 0.5 s tolerance")
    for interval in [NowPlayingCadence.displayTick, NowPlayingCadence.browserPoll, NowPlayingCadence.musicResync,
                     NowPlayingCadence.browserPollMax] {
        expect(NowPlayingCadence.tolerance(for: interval) >= 0.1 * interval, "tolerance ≥10% of \(interval) s")
    }
}

/// The review fixes: a failed read never blanks, ties go to the shown player, a Music pause runs no
/// script, a track ID beats a respelled artist, and nothing ticks while nobody is looking.
private func runReviewFixTests() {
    suite("applyPlayerEvent — shown track, IDs, Music pause")

    let shownSpotify = NowPlaying(state: .playing, artist: "Beyoncé", title: "Halo",
                                  artworkURL: "https://art", position: 50, duration: 261,
                                  album: "I Am... Sasha Fierce", app: "Spotify",
                                  trackID: "spotify:track:halo")
    // Same ID, artist spelled differently by the notification: same track, the read's text stays.
    var r = applyPlayerEvent(PlayerEvent(app: .spotify, state: .playing, title: "Halo",
                                         artist: "Beyonce", album: "I Am...", duration: 261,
                                         position: 51, trackID: "spotify:track:halo"),
                             to: shownSpotify.with(state: .paused, position: 50))
    expect(r.music.artist == "Beyoncé" && r.music.album == "I Am... Sasha Fierce",
           "same track ID -> the read's text stays (no marquee reset, no lyrics key change)")
    expect(r.music.state == .playing && near(r.music.position, 51) && !r.needsRead,
           "same-ID resume takes the posted position with no script")
    expect(r.music.trackID == "spotify:track:halo" && r.music.artworkURL == "https://art",
           "same-ID resume keeps the ID and cover")

    // A different ID and text: a new track, the new ID recorded, one read.
    r = applyPlayerEvent(PlayerEvent(app: .spotify, state: .playing, title: "Single Ladies",
                                     artist: "Beyoncé", duration: 193, position: 0.1,
                                     trackID: "spotify:track:ladies"), to: shownSpotify)
    expect(r.music.title == "Single Ladies" && r.music.trackID == "spotify:track:ladies" && r.needsRead,
           "new track ID -> new track, read once")

    // No IDs on either side (Music): title and artist decide, as before.
    let shownMusic = NowPlaying(state: .playing, artist: "Band", title: "Song", position: 30,
                                duration: 245, album: "LP", app: "Music")
    r = applyPlayerEvent(PlayerEvent(app: .music, state: .paused, title: "Song", artist: "Band",
                                     album: "LP", duration: 245), to: shownMusic)
    expect(r.music.state == .paused && near(r.music.position, 30),
           "Music pause freezes at the clock's position")
    expect(!r.needsRead, "a same-track Music pause runs no script (u4-2)")
    r = applyPlayerEvent(PlayerEvent(app: .music, state: .playing, title: "Song", artist: "Band",
                                     album: "LP", duration: 245), to: shownMusic.with(state: .paused, position: 30))
    expect(r.music.state == .playing && r.needsRead, "a Music resume reads (Music sends no position)")
    r = applyPlayerEvent(PlayerEvent(app: .music, state: .stopped), to: shownMusic)
    expect(r.music == .nothing && r.needsRead, "the shown player stopping still reads (after a delay)")

    suite("ReadGate.invalidate(readAgain: false)")
    var gate = ReadGate()
    _ = gate.request()
    gate.invalidate(readAgain: false)
    var landed = gate.land()
    expect(!landed.apply && !landed.readAgain && !gate.inFlight,
           "dropped without a follow-up (a Stopped event reads later, on its own)")
    _ = gate.request(); _ = gate.request()
    gate.invalidate(readAgain: false)
    landed = gate.land()
    expect(!landed.apply && landed.readAgain, "an earlier request still gets its follow-up")

    suite("music read failures and presence")
    expect(NowPlayingCadence.musicRetry(failures: 1) == 8 && NowPlayingCadence.musicRetry(failures: 2) == 16
           && NowPlayingCadence.musicRetry(failures: 3) == 32 && NowPlayingCadence.musicRetry(failures: 4) == 60
           && NowPlayingCadence.musicRetry(failures: 50) == 60,
           "failed music reads retry at 8, 16, 32, then 60 s")
    let playing = NowPlaying(state: .playing, artist: "a", title: "t", duration: 100, app: "Spotify")
    let paused = playing.with(state: .paused, position: 3)
    var plan = nowPlayingPollPlan(musicAppRunning: true, music: paused, browserAudioPlaying: false,
                                  browser: .nothing, browserIdleReads: 0, shown: paused,
                                  musicReadFailures: 1)
    expect(plan.musicResync == 8, "a failed read retries even while paused (u4-1)")
    plan = nowPlayingPollPlan(musicAppRunning: true, music: paused, browserAudioPlaying: false,
                              browser: .nothing, browserIdleReads: 0, shown: paused,
                              musicReadFailures: NowPlayingCadence.musicRetryLimit)
    expect(plan.musicResync == 32, "…up to the retry limit")
    plan = nowPlayingPollPlan(musicAppRunning: true, music: paused, browserAudioPlaying: false,
                              browser: .nothing, browserIdleReads: 0, shown: paused,
                              musicReadFailures: NowPlayingCadence.musicRetryLimit + 1)
    expect(plan.isIdle, "past the limit, a paused player that can't be read costs nothing")
    plan = nowPlayingPollPlan(musicAppRunning: true, music: playing, browserAudioPlaying: false,
                              browser: .nothing, browserIdleReads: 0, shown: playing,
                              musicReadFailures: 9)
    expect(plan.musicResync == 60, "while playing, failing reads keep retrying every 60 s")
    plan = nowPlayingPollPlan(musicAppRunning: false, music: playing, browserAudioPlaying: false,
                              browser: .nothing, browserIdleReads: 0, shown: .nothing,
                              musicReadFailures: 2)
    expect(plan.musicResync == nil, "no retry once the player quit")

    let video = NowPlaying(state: .playing, artist: "", title: "clip", duration: 20,
                           sourceSite: "YouTube", app: "Google Chrome")
    plan = nowPlayingPollPlan(musicAppRunning: true, music: playing, browserAudioPlaying: true,
                              browser: video, browserIdleReads: 0, shown: playing,
                              musicReadFailures: 1, userPresent: false)
    expect(plan.isIdle, "nobody looking (screens asleep, locked) -> no timer even while playing")
    plan = nowPlayingPollPlan(musicAppRunning: true, music: playing, browserAudioPlaying: true,
                              browser: video, browserIdleReads: 0, shown: playing, userPresent: true)
    expect(plan.musicResync == 8 && plan.browserPoll == 3 && plan.displayTick == 2,
           "back again -> the usual timers")
    expect(NowPlayingCadence.stoppedReadDelay >= 1 && NowPlayingCadence.audioRecheckDelay > 0,
           "a Stopped read waits for the quit to be reported")
}
