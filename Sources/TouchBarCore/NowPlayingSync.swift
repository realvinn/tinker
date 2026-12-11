import Foundation

// The decisions behind NowPlayingController's event-driven reads, apart from AppKit, AppleScript
// and Core Audio so they can be tested. The controller reads Spotify/Music and the browsers only
// when something tells it to: a player's distributed notification, an app launching or quitting,
// a browser starting or stopping audio, or a periodic re-read while something is actually playing.
// With nothing playing it runs no script at all.

/// A music player whose track Tinker reads over AppleScript.
public enum MusicPlayerApp: String, CaseIterable, Sendable {
    case spotify = "Spotify"
    case music = "Music"

    /// The AppleScript application name (also `NowPlaying.app`).
    public var appName: String { rawValue }

    public var bundleID: String {
        switch self {
        case .spotify: return "com.spotify.client"
        case .music: return "com.apple.Music"
        }
    }

    /// The distributed notification the player posts on every play, pause and track change.
    public var notificationName: String {
        switch self {
        case .spotify: return "com.spotify.client.PlaybackStateChanged"
        case .music: return "com.apple.Music.playerInfo"
        }
    }

    public init?(bundleID: String) {
        guard let app = Self.allCases.first(where: { $0.bundleID == bundleID }) else { return nil }
        self = app
    }

    public init?(appName: String) {
        self.init(rawValue: appName)
    }
}

/// A browser whose `<video>` Tinker reads by injecting JavaScript.
public enum MediaBrowser: String, CaseIterable, Sendable {
    case chrome = "Google Chrome"
    case safari = "Safari"

    /// The AppleScript application name (also `NowPlaying.app`).
    public var appName: String { rawValue }

    public var bundleID: String {
        switch self {
        case .chrome: return "com.google.Chrome"
        case .safari: return "com.apple.Safari"
        }
    }

    public var choice: BrowserChoice {
        switch self {
        case .chrome: return .chrome
        case .safari: return .safari
        }
    }

    public init?(bundleID: String) {
        guard let browser = Self.allCases.first(where: { $0.bundleID == bundleID }) else { return nil }
        self = browser
    }

    public init?(appName: String) {
        self.init(rawValue: appName)
    }
}

// MARK: - Player notifications

/// One `PlaybackStateChanged` / `playerInfo` notification, decoded.
///
/// Spotify's carries Name, Artist, Album, Track ID, Duration (ms), Playback Position (s) and Player
/// State while playing; its pause notification carries only Player State. Music's carries the
/// track and Total Time (ms) but never a position.
public struct PlayerEvent: Equatable, Sendable {
    public let app: MusicPlayerApp
    public let state: PlaybackState
    /// nil when the notification names no track (a state-only event).
    public let title: String?
    public let artist: String?
    public let album: String?
    /// Seconds.
    public let duration: Double?
    /// Seconds, as of the moment the notification was posted. Spotify only.
    public let position: Double?
    /// Spotify's `spotify:track:…` (AppleScript's `id of current track`). Spotify only.
    public let trackID: String?

    public init(app: MusicPlayerApp, state: PlaybackState, title: String? = nil,
                artist: String? = nil, album: String? = nil, duration: Double? = nil,
                position: Double? = nil, trackID: String? = nil) {
        self.app = app
        self.state = state
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.position = position
        self.trackID = trackID
    }

    /// The notification names a track (Spotify's pause notification doesn't).
    public var hasTrack: Bool { title != nil }
}

/// Decodes Spotify's `com.spotify.client.PlaybackStateChanged` user info. nil when it has no
/// recognisable Player State.
public func parseSpotifyPlaybackNotification(_ info: [AnyHashable: Any]) -> PlayerEvent? {
    guard let state = playerState(info["Player State"]) else { return nil }
    let duration = number(info["Duration"]).map { $0 / 1000 }.flatMap { $0 > 0 ? $0 : nil }
    return PlayerEvent(app: .spotify, state: state, title: text(info["Name"]),
                       artist: text(info["Artist"]), album: text(info["Album"]),
                       duration: duration,
                       position: number(info["Playback Position"]).map { seconds($0, duration: duration) },
                       trackID: text(info["Track ID"]).flatMap { $0.isEmpty ? nil : $0 })
}

/// Decodes Music's `com.apple.Music.playerInfo` user info. nil when it has no recognisable Player
/// State. Music never reports a position, so `position` is always nil.
public func parseMusicPlayerInfo(_ info: [AnyHashable: Any]) -> PlayerEvent? {
    guard let state = playerState(info["Player State"]) else { return nil }
    let duration = number(info["Total Time"]).map { $0 / 1000 }.flatMap { $0 > 0 ? $0 : nil }
    return PlayerEvent(app: .music, state: state, title: text(info["Name"]),
                       artist: text(info["Artist"]), album: text(info["Album"]),
                       duration: duration, position: nil)
}

/// Folds a player notification into the music source, `current` being the music snapshot with its
/// position already extrapolated to the moment the notification arrived.
///
/// The notification is applied at once so the bar reacts to a pause or a new track with no script
/// run. `needsRead` asks for one AppleScript read when the notification can't say everything:
/// Spotify's artwork URL only comes from AppleScript (so one read per new track), Music never sends
/// a position (so a Music resume or new track reads; a pause just freezes the clock), and a
/// state-only event can't name a track the bar doesn't already show.
///
/// A notification about the track already shown (the same Spotify track ID, or the same title and
/// artist) changes only the state and position: the text stays as the read gave it, so a pause or
/// resume can't reset the marquee or change the lyrics key even if Spotify's notification spells
/// the artist differently from its AppleScript.
///
/// Two players: a notification from the player that isn't shown only takes over when it starts
/// playing or when the shown one isn't playing, so pausing Spotify can't hide Music playing.
public func applyPlayerEvent(_ event: PlayerEvent, to current: NowPlaying)
    -> (music: NowPlaying, needsRead: Bool) {
    let appName = event.app.appName
    let showsThisApp = current.app == appName && current.state != .stopped

    if event.state == .stopped {
        // The other player may still hold a track: read to find out.
        guard showsThisApp || current.state == .stopped else { return (current, false) }
        return (.nothing, true)
    }
    if !showsThisApp, current.state == .playing, event.state != .playing {
        return (current, false)
    }
    guard event.hasTrack else {
        guard showsThisApp else { return (current, true) }
        return (current.with(state: event.state, position: event.position ?? current.position), false)
    }

    if showsThisApp, isSameTrack(event, current) {
        let music = NowPlaying(state: event.state, artist: current.artist, title: current.title,
                               artworkURL: current.artworkURL,
                               position: event.position ?? current.position,
                               duration: event.duration ?? current.duration,
                               album: current.album, app: appName,
                               trackID: current.trackID.isEmpty ? event.trackID ?? "" : current.trackID)
        return (music, event.position == nil && event.state == .playing)
    }
    // A new track from the same player keeps the old artwork URL until the read brings the new
    // one: the album-art widget keeps showing the old cover while it fetches a new URL, but an
    // empty URL would flash its placeholder disc in between.
    let music = NowPlaying(state: event.state, artist: event.artist ?? "", title: event.title ?? "",
                           artworkURL: showsThisApp ? current.artworkURL : "",
                           position: event.position ?? 0, duration: event.duration ?? 0,
                           album: event.album ?? "", app: appName, trackID: event.trackID ?? "")
    return (music, true)
}

/// The notification names the track `current` shows: the same track ID, or the same title and
/// artist. Either one agreeing is enough. That the notification's Track ID and AppleScript's `id`
/// are spelled alike isn't verified live, and a false "new track" on every resume costs a read, a
/// marquee reset and a lyrics key change each time. A false "same track" (a new track with the
/// same title and artist) only keeps the old cover until the 8–10 s re-read.
private func isSameTrack(_ event: PlayerEvent, _ current: NowPlaying) -> Bool {
    if let id = event.trackID, !id.isEmpty, id == current.trackID { return true }
    return (event.title ?? "") == current.title && (event.artist ?? "") == current.artist
}

private func playerState(_ value: Any?) -> PlaybackState? {
    guard let raw = value as? String else { return nil }
    switch raw.trimmingCharacters(in: .whitespaces).lowercased() {
    case "playing": return .playing
    case "paused": return .paused
    case "stopped": return .stopped
    default: return nil
    }
}

private func text(_ value: Any?) -> String? {
    guard let s = value as? String else { return nil }
    return s
}

/// Distributed notifications arrive as NSNumber; tests pass Swift numbers.
private func number(_ value: Any?) -> Double? {
    switch value {
    case let d as Double: return d.isFinite ? d : nil
    case let i as Int: return Double(i)
    case let n as NSNumber: return n.doubleValue.isFinite ? n.doubleValue : nil
    case let s as String: return Double(s)
    default: return nil
    }
}

/// Spotify's position is in seconds (Duration is in ms). If a build ever sends milliseconds, the
/// value lands far past the track's end; bring it back instead of pinning the playhead there.
private func seconds(_ position: Double, duration: Double?) -> Double {
    guard let duration, position > duration + 5, position / 1000 <= duration + 5 else { return position }
    return position / 1000
}

// MARK: - Playhead

/// Where a track's playhead is, from one sample: the position at `sampledAt`, moving at `rate`
/// while playing. Between real reads the bar (and the lyrics) run on this, so a read every few
/// seconds is enough.
public struct PlayheadClock: Equatable {
    /// Seconds into the track at `sampledAt`.
    public var position: Double
    /// When `position` was true, on the caller's clock (CFAbsoluteTime in the app).
    public var sampledAt: Double
    public var isPlaying: Bool
    public var rate: Double
    /// Track length in seconds; 0 when unknown (then there is no upper clamp).
    public var duration: Double

    public init(position: Double, sampledAt: Double, isPlaying: Bool, rate: Double = 1,
                duration: Double = 0) {
        self.position = position
        self.sampledAt = sampledAt
        self.isPlaying = isPlaying
        self.rate = rate
        self.duration = duration
    }

    public init(_ nowPlaying: NowPlaying, sampledAt: Double) {
        self.init(position: nowPlaying.position, sampledAt: sampledAt,
                  isPlaying: nowPlaying.isPlaying, rate: nowPlaying.rate,
                  duration: nowPlaying.duration)
    }

    /// The playhead at `now`: frozen while paused, advancing at `rate` while playing, clamped to
    /// the track. A `now` before the sample doesn't run it backward.
    public func position(at now: Double) -> Double {
        var p = position
        if isPlaying { p += max(0, now - sampledAt) * (playbackRate(rate) ?? 1) }
        p = max(0, p)
        if duration > 0 { p = min(p, duration) }
        return p
    }
}

extension NowPlaying {
    /// This snapshot, sampled at `sampledAt`, with its position carried forward to `now`. A paused
    /// or stopped snapshot comes back unchanged, so it still compares equal to itself.
    public func advanced(from sampledAt: Double, to now: Double) -> NowPlaying {
        guard isPlaying else { return self }
        return with(state: state, position: PlayheadClock(self, sampledAt: sampledAt).position(at: now))
    }
}

// MARK: - Read bookkeeping

/// One source's reads: at most one in flight; requests made meanwhile fold into a single follow-up
/// read; and newer truth (a notification, a command) marks the in-flight read stale so its result,
/// sampled before that truth, is dropped instead of overwriting it.
public struct ReadGate: Equatable {
    public private(set) var inFlight = false
    /// Run one more read after the current one lands.
    public private(set) var again = false
    /// The in-flight read predates newer truth: drop its result.
    public private(set) var stale = false

    public init() {}

    /// Returns true when the caller should start a read now.
    public mutating func request() -> Bool {
        if inFlight {
            again = true
            return false
        }
        inFlight = true
        return true
    }

    /// Something newer than the in-flight read is now known. Its result is dropped and, unless
    /// `readAgain` is false, one more read follows. No effect when nothing is in flight.
    public mutating func invalidate(readAgain: Bool = true) {
        guard inFlight else { return }
        stale = true
        if readAgain { again = true }
    }

    /// Call when a read lands. `apply`: use its result. `readAgain`: start the follow-up read now
    /// (the gate stays in flight for it).
    public mutating func land() -> (apply: Bool, readAgain: Bool) {
        let result = (apply: !stale, readAgain: again)
        stale = false
        again = false
        inFlight = result.readAgain
        return result
    }

    public mutating func reset() {
        self = ReadGate()
    }
}

// MARK: - Who is playing audio

/// A process with running output audio: its own bundle ID, and the bundle ID of the app
/// responsible for it (a WebKit GPU process → the app hosting it; nil when unknown).
public struct AudioProcessIdentity: Equatable {
    public let bundleID: String?
    public let responsibleBundleID: String?

    public init(bundleID: String?, responsibleBundleID: String? = nil) {
        self.bundleID = bundleID
        self.responsibleBundleID = responsibleBundleID
    }
}

/// The browsers producing audio. Chrome plays through its `com.google.Chrome.helper` audio
/// service; Safari through a `com.apple.WebKit.GPU` process, which every WebKit app has its own
/// of, so it counts only when Safari is responsible for it, or when the host is unknown (then a
/// stray read of Safari is the worst case).
public func browsersPlayingAudio(_ processes: [AudioProcessIdentity]) -> Set<MediaBrowser> {
    var browsers: Set<MediaBrowser> = []
    for process in processes {
        let own = process.bundleID ?? ""
        let host = process.responsibleBundleID
        if belongs(own, to: MediaBrowser.chrome.bundleID)
            || host.map({ belongs($0, to: MediaBrowser.chrome.bundleID) }) == true {
            browsers.insert(.chrome)
        } else if belongs(own, to: MediaBrowser.safari.bundleID) || host == MediaBrowser.safari.bundleID {
            browsers.insert(.safari)
        } else if own.hasPrefix("com.apple.WebKit."), host == nil {
            browsers.insert(.safari)
        }
    }
    return browsers
}

/// The music players producing audio.
public func musicAppsPlayingAudio(_ processes: [AudioProcessIdentity]) -> Set<MusicPlayerApp> {
    var apps: Set<MusicPlayerApp> = []
    for process in processes {
        for app in MusicPlayerApp.allCases {
            if belongs(process.bundleID ?? "", to: app.bundleID)
                || process.responsibleBundleID.map({ belongs($0, to: app.bundleID) }) == true {
                apps.insert(app)
            }
        }
    }
    return apps
}

/// `id` is `base` or one of its helpers (`base.helper`), but not a different app that merely
/// shares the prefix (`com.apple.MusicRecognition`).
private func belongs(_ id: String, to base: String) -> Bool {
    id == base || id.hasPrefix(base + ".")
}

// MARK: - Browser reads

/// Folds a browser read into the browser source. `read` is the best result from the browsers in
/// `readApps` (the first playing video, else the first paused one, else nothing); only those were
/// asked, so a video another browser is playing survives a read that didn't include it.
/// `tookRead` tells the caller to re-stamp the sample time; otherwise `previous` is kept as is.
public func mergeBrowserRead(_ read: NowPlaying, into previous: NowPlaying,
                             readApps: Set<String>) -> (browser: NowPlaying, tookRead: Bool) {
    let previousWasRead = previous.state == .stopped || previous.app.isEmpty
        || readApps.contains(previous.app)
    if read.state == .playing || previousWasRead {
        return (carryForwardBrowserTitle(read, previous: previous), true)
    }
    // `previous` came from a browser that wasn't read. Keep it while it plays; a paused one gives
    // way to the newer paused read.
    if previous.state == .playing || read.state == .stopped { return (previous, false) }
    return (carryForwardBrowserTitle(read, previous: previous), true)
}

// MARK: - Cadence

/// How often the controller does anything. Every interval is for work that happens only while
/// something plays; with nothing playing no timer runs.
public enum NowPlayingCadence {
    /// Real position re-read while a music track plays. The clock extrapolates in between, and
    /// Spotify/Music notifications cover play, pause and track changes the moment they happen.
    public static let musicResync: Double = 8
    /// Browser re-read while a browser produces audio and the last read found a playing video.
    public static let browserPoll: Double = 3
    /// The longest gap between browser reads while its audio keeps running with no video playing
    /// (a call in a tab, a paused video holding its audio stream open).
    public static let browserPollMax: Double = 30
    /// Republish interval while something plays, so the progress bar moves with no read.
    public static let displayTick: Double = 2
    /// The longest gap between retries of a failing music read (see `musicRetry`).
    public static let musicRetryMax: Double = 60
    /// While nothing plays, retries of a failing music read stop after this many failures in a
    /// row; the next notification or launch reads again. (Automation for Music denied fails every
    /// read, and must not cost a script every minute while Music sits paused.)
    public static let musicRetryLimit = 3
    /// A player posts Stopped as it quits, before NSWorkspace reports the quit. The read that
    /// follows waits this long, so its script no longer names the quitting app (`tell application`
    /// would relaunch it, or block on it while it tears down).
    public static let stoppedReadDelay: Double = 1.5
    /// A read that says nothing plays while a player's audio runs (Spotify can report "paused" for
    /// a moment at a track change) is checked once more after this.
    public static let audioRecheckDelay: Double = 2

    /// Timer tolerance: a quarter of the interval (the plan asks for ≥10%), so the system can
    /// batch Tinker's wakeups with others. A 2 s tick gets 0.5 s, the 8 s re-read 2 s (so it lands
    /// every 8–10 s).
    public static func tolerance(for interval: Double) -> Double { interval * 0.25 }

    /// The next music read after `failures` failed in a row (osascript timed out, or the shown
    /// player errored): 8, 16, 32, then 60 s. A failed read keeps what the bar shows instead of
    /// blanking it, so this is what corrects it.
    public static func musicRetry(failures: Int) -> Double {
        let doublings = min(max(failures - 1, 0), 10)
        return min(musicRetryMax, musicResync * pow(2, Double(doublings)))
    }

    /// Browser poll interval after `idleReads` consecutive reads found nothing playing: 3, 6, 12,
    /// 24, then 30 s.
    public static func browserPoll(idleReads: Int) -> Double {
        let doublings = min(max(idleReads, 0), 10)
        return min(browserPollMax, browserPoll * pow(2, Double(doublings)))
    }
}

/// Which timers the controller runs. nil means that timer is off.
public struct NowPlayingPollPlan: Equatable {
    public var musicResync: Double?
    public var browserPoll: Double?
    public var displayTick: Double?

    public init(musicResync: Double? = nil, browserPoll: Double? = nil, displayTick: Double? = nil) {
        self.musicResync = musicResync
        self.browserPoll = browserPoll
        self.displayTick = displayTick
    }

    /// No timer at all: the controller waits for events.
    public var isIdle: Bool { musicResync == nil && browserPoll == nil && displayTick == nil }
}

/// The timers for the current state. A paused or closed music player and a browser with no audio
/// cost nothing: no timer, no read.
///
/// The browser is also re-read while its last read says a video is playing, even with no audio:
/// a muted video (feed autoplay) sends no audio edge, so without this it could show as playing
/// forever. The caller counts such reads as idle, so that settles at one read per 30 s.
///
/// `musicReadFailures` failed music reads in a row switch the music timer to `musicRetry`, also
/// while nothing plays, up to `musicRetryLimit` tries. With no user present (screens asleep,
/// locked, another session) nothing is looking at the bar: no timer at all. Notifications and
/// audio edges still apply, and the caller catches up with one read when the user is back.
public func nowPlayingPollPlan(musicAppRunning: Bool, music: NowPlaying,
                               browserAudioPlaying: Bool, browser: NowPlaying,
                               browserIdleReads: Int, shown: NowPlaying,
                               musicReadFailures: Int = 0, userPresent: Bool = true) -> NowPlayingPollPlan {
    guard userPresent else { return NowPlayingPollPlan() }
    let musicResync: Double?
    if !musicAppRunning {
        musicResync = nil
    } else if musicReadFailures > 0 {
        musicResync = music.isPlaying || musicReadFailures <= NowPlayingCadence.musicRetryLimit
            ? NowPlayingCadence.musicRetry(failures: musicReadFailures) : nil
    } else {
        musicResync = music.isPlaying ? NowPlayingCadence.musicResync : nil
    }
    let browserActive = browserAudioPlaying || browser.isPlaying
    return NowPlayingPollPlan(
        musicResync: musicResync,
        browserPoll: browserActive ? NowPlayingCadence.browserPoll(idleReads: browserIdleReads) : nil,
        displayTick: shown.isPlaying ? NowPlayingCadence.displayTick : nil)
}
