import Foundation

public enum PlaybackState: String, Equatable, Sendable {
    case playing
    case paused
    case stopped
}

/// Where the current track is coming from, so control commands (play/pause, skip, seek) can be
/// routed to the right player. `music` covers Spotify and Apple Music (both driven by the same
/// AppleScript); `browser` is a `<video>` in Chrome/Safari (Netflix, YouTube, …).
public enum MediaSource: String, Equatable, Sendable {
    case none
    case music
    case browser
}

public struct NowPlaying: Equatable, Sendable {
    public let state: PlaybackState
    public let artist: String
    public let title: String
    /// Album-cover URL (Spotify exposes one; Apple Music does not). Empty when unknown.
    public let artworkURL: String
    /// Playback position and track length in seconds (0 when unknown).
    public let position: Double
    public let duration: Double
    /// Album name. Not playlist — Spotify's AppleScript dictionary doesn't expose the current
    /// playlist, only Apple Music does (inconsistently), so album is the one field reliably
    /// available from both players.
    public let album: String
    /// The browser site this came from (e.g. "Netflix"/"YouTube"), used to pick an album-art
    /// brand icon when there is no artwork URL. Empty for the music players.
    public let sourceSite: String
    /// Which player this came from — used to route control commands. Defaults to `.none`
    /// (parseNowPlaying leaves it unset; the controller stamps it after choosing a source).
    public let source: MediaSource
    /// Playback speed while playing: 1 for the music players, the `<video>`'s `playbackRate` for a
    /// browser (a YouTube clip at 1.5×). The playhead extrapolates at this rate (`PlayheadClock`).
    public let rate: Double
    /// The app the read came from ("Spotify", "Music", "Google Chrome", "Safari"; empty when
    /// unknown), so a command goes to the player that is shown rather than the first one running,
    /// and a notification from one player can't overwrite what another one is playing.
    public let app: String
    /// The player's own ID for the track (Spotify's `spotify:track:…`), so a notification can tell
    /// the shown track from a new one even if its Name/Artist are spelled differently from what
    /// AppleScript reports. Empty when unknown (Music, the browsers).
    public let trackID: String

    public init(state: PlaybackState, artist: String, title: String, artworkURL: String = "",
                position: Double = 0, duration: Double = 0, album: String = "",
                sourceSite: String = "", source: MediaSource = .none, rate: Double = 1,
                app: String = "", trackID: String = "") {
        self.state = state
        self.artist = artist
        self.title = title
        self.artworkURL = artworkURL
        self.position = position
        self.duration = duration
        self.album = album
        self.sourceSite = sourceSite
        self.source = source
        self.rate = rate
        self.app = app
        self.trackID = trackID
    }

    /// A copy tagged with the given source (parse results start as `.none`).
    public func with(source: MediaSource) -> NowPlaying {
        NowPlaying(state: state, artist: artist, title: title, artworkURL: artworkURL,
                   position: position, duration: duration, album: album,
                   sourceSite: sourceSite, source: source, rate: rate, app: app, trackID: trackID)
    }

    /// A copy with a new state and position, everything else kept.
    public func with(state: PlaybackState, position: Double) -> NowPlaying {
        NowPlaying(state: state, artist: artist, title: title, artworkURL: artworkURL,
                   position: position, duration: duration, album: album,
                   sourceSite: sourceSite, source: source, rate: rate, app: app, trackID: trackID)
    }

    /// How far through the track we are, 0…1 (0 when the length is unknown).
    public var progress: Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, position / duration))
    }

    public var isPlaying: Bool { state == .playing }

    public static let nothing = NowPlaying(state: .stopped, artist: "", title: "")

    /// The label shown on the bar, truncated to `maxLength` characters with an ellipsis.
    /// Stopped or empty → an em dash so the widget still occupies its slot.
    public func label(maxLength: Int = 30) -> String {
        guard state != .stopped else { return "—" }
        let text: String
        if artist.isEmpty && title.isEmpty {
            return "—"
        } else if artist.isEmpty {
            text = title
        } else if title.isEmpty {
            text = artist
        } else {
            text = "\(artist) — \(title)"
        }
        return truncate(text, to: maxLength)
    }
}

/// The field delimiter our AppleScript uses. ASCII Unit Separator (0x1F) is designed for
/// exactly this and cannot occur in a track name or artist, so a title like "Intro | Outro"
/// parses intact (a plain "|" delimiter would mis-split it).
public let nowPlayingDelimiter = "\u{1F}"

/// Parses the delimited output our AppleScript emits:
/// `state␟artist␟title[␟artworkURL␟position␟duration␟album[␟sourceSite[␟rate[␟app[␟trackID]]]]]`.
/// Trailing fields (album, sourceSite, rate, app, trackID) are appended at the end (rather than inserted
/// earlier) so the existing field positions — and older raw strings without them — stay valid.
/// A single field `stopped` (or anything without two delimiters) means nothing is playing.
/// Never throws — an unreadable player yields `.nothing`.
public func parseNowPlaying(_ raw: String) -> NowPlaying {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return .nothing }

    // Split into at most 3 fields so a delimiter inside the title (there shouldn't be one)
    // still keeps the title whole.
    let parts = trimmed.components(separatedBy: nowPlayingDelimiter)

    let state: PlaybackState
    switch parts[0].trimmingCharacters(in: .whitespaces).lowercased() {
    case "playing": state = .playing
    case "paused": state = .paused
    default: state = .stopped
    }
    guard state != .stopped, parts.count >= 3 else {
        return NowPlaying(state: state, artist: "", title: "")
    }
    // Fields: state␟artist␟title[␟artworkURL␟position␟duration␟album␟sourceSite]. When the
    // extra fields are present the title is exactly field 2; without them a stray delimiter
    // folds into it.
    let hasExtras = parts.count >= 4
    let title = hasExtras ? parts[2] : parts[2...].joined(separator: nowPlayingDelimiter)
    let artworkURL = hasExtras ? parts[3] : ""
    let position = parts.count >= 5 ? Double(parts[4]) ?? 0 : 0
    let duration = parts.count >= 6 ? Double(parts[5]) ?? 0 : 0
    let album = parts.count >= 7 ? parts[6] : ""
    let sourceSite = parts.count >= 8 ? parts[7] : ""
    let rate = parts.count >= 9 ? Double(parts[8]).flatMap(playbackRate) ?? 1 : 1
    let app = parts.count >= 10 ? parts[9].trimmingCharacters(in: .whitespaces) : ""
    let trackID = parts.count >= 11 ? parts[10].trimmingCharacters(in: .whitespaces) : ""
    return NowPlaying(state: state, artist: lastNonEmptyLine(parts[1]), title: lastNonEmptyLine(title),
                      artworkURL: artworkURL, position: position, duration: duration,
                      album: album, sourceSite: sourceSite, rate: rate, app: app, trackID: trackID)
}

/// A usable playback rate, or nil: finite and within 0…16 (a `<video>` can report 0 while
/// stalled, never anything wild).
func playbackRate(_ value: Double) -> Double? {
    value.isFinite && value >= 0 && value <= 16 ? value : nil
}

/// Extensions like SponsorBlock inject a chapter/segment label as a leading line inside a site's
/// title element, so a scraped title can arrive as "Segment Label\nReal Title" (the leading label
/// then showed on the bar instead of the video). Keep only the last non-empty line — the real
/// title — trimming surrounding whitespace. A normal single-line value passes through unchanged.
private func lastNonEmptyLine(_ s: String) -> String {
    let lines = s.split(whereSeparator: { $0.isNewline })
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
    return lines.last ?? s.trimmingCharacters(in: .whitespaces)
}

/// Picks which source the widget shows, given the parsed music and browser reads.
///
/// `preferred` is the last-interacted source: when it is playing it wins outright, so with both
/// Spotify and Netflix playing the one you touched most recently is the default (and the other
/// stays hidden until you reveal it). With no preference the fallback order is a playing browser
/// video first (opening Netflix swaps the widget over from Spotify), then a playing music track,
/// then the preferred paused source, then any paused source. The result is stamped with its
/// `source` so control commands route to the right player.
public func chooseNowPlaying(music: NowPlaying, browser: NowPlaying,
                             preferred: MediaSource? = nil) -> NowPlaying {
    func np(_ s: MediaSource) -> NowPlaying { s == .browser ? browser : music }

    // Last-interacted source wins while it's playing.
    if let p = preferred, p != .none, np(p).state == .playing { return np(p).with(source: p) }

    if browser.state == .playing { return browser.with(source: .browser) }
    if music.state == .playing { return music.with(source: .music) }

    // Nothing is playing — prefer the last-interacted source if it's at least paused.
    if let p = preferred, p != .none, np(p).state != .stopped { return np(p).with(source: p) }

    if music.state != .stopped { return music.with(source: .music) }
    if browser.state != .stopped { return browser.with(source: .browser) }
    return .nothing
}

/// What the title label shows when there is nothing to display.
public let nowPlayingPlaceholder = "—"

/// Whether the bar should keep the text it is already showing rather than repaint it.
///
/// Netflix removes its `[data-uia=video-title]` overlay from the DOM once the on-screen controls
/// auto-hide, so a *playing* Netflix tab reports a blank show/episode while position and duration
/// stay correct. Holding the previous text stops the episode name blinking to the placeholder.
///
/// The hold applies **only within one source**. A blank-titled read from a source the bar isn't
/// already showing is a source swap, and a swap must always repaint — otherwise Netflix takes over
/// the album art and scrubber while the labels keep showing the previous source's track (the
/// "Spotify's title on the Netflix bar" bug), and a manual swap looks like it did nothing.
public func shouldHoldPreviousText(newTitle: String, newSource: MediaSource, isPlaying: Bool,
                                   sourceSite: String, previousTitle: String,
                                   previousSource: MediaSource) -> Bool {
    guard newTitle == nowPlayingPlaceholder, isPlaying, !sourceSite.isEmpty else { return false }
    guard newSource == previousSource else { return false }   // a swap always repaints
    return !previousTitle.isEmpty && previousTitle != nowPlayingPlaceholder
}

/// Refills a blank browser title from the previous read of the same site, so the episode name
/// survives Netflix's title overlay being unmounted mid-episode.
///
/// Only the *text* is carried over — position and duration always come from the live read, so the
/// scrubber keeps tracking. Titles are never borrowed across sites, and a `.stopped` read stays
/// blank so a video that ended can't keep its name on the bar. When Netflix auto-plays the next
/// episode the carried title is briefly stale; it corrects itself the moment the controls reappear
/// and the overlay is back in the DOM.
public func carryForwardBrowserTitle(_ current: NowPlaying, previous: NowPlaying) -> NowPlaying {
    guard current.state != .stopped,
          current.title.isEmpty,
          !current.sourceSite.isEmpty,
          current.sourceSite == previous.sourceSite,
          !previous.title.isEmpty
    else { return current }
    return NowPlaying(state: current.state, artist: previous.artist, title: previous.title,
                      artworkURL: current.artworkURL, position: current.position,
                      duration: current.duration, album: previous.album,
                      sourceSite: current.sourceSite, source: current.source,
                      rate: current.rate, app: current.app, trackID: current.trackID)
}

/// How a manual source pick behaves against the auto-selection. See resolveNowPlaying.
public enum SourcePinMode: String, Equatable { case nudge, sticky }

/// How the album art swaps sources. `.tap` = tap swaps (title = play/pause); `.swipe` = a
/// horizontal swipe on the album swaps (album tap = play/pause).
public enum SwapGesture: String, Equatable { case tap, swipe }

/// Decides which NowPlaying the bar shows this poll and what override to carry to the next poll.
///
/// - `override`: the source the user last pinned (nil = pure auto).
/// - `newlyPlaying`: sources that transitioned into `.playing` since the last poll.
/// - `.nudge`: a pin holds until a source *newly* starts playing (then auto wins) or the pinned
///   source becomes unavailable. `.sticky`: a pin holds until its source becomes unavailable,
///   ignoring other sources starting.
public func resolveNowPlaying(
    music: NowPlaying, browser: NowPlaying,
    override: MediaSource?, newlyPlaying: Set<MediaSource>,
    pinMode: SourcePinMode, preferred: MediaSource? = nil
) -> (shown: NowPlaying, keepOverride: MediaSource?) {
    func np(_ s: MediaSource) -> NowPlaying { s == .browser ? browser : music }
    func available(_ s: MediaSource) -> Bool { s != .none && np(s).state != .stopped }

    if let o = override, available(o) {
        let holds = pinMode == .sticky || newlyPlaying.isEmpty
        if holds { return (np(o).with(source: o), o) }
    }
    return (chooseNowPlaying(music: music, browser: browser, preferred: preferred), nil)
}

/// The next source to pin after `current`, cycling through the currently-available sources in a
/// fixed order (music, browser). Returns nil (no-op) when there's nothing else to switch to.
public func nextSource(current: MediaSource, available: Set<MediaSource>) -> MediaSource? {
    let ordered: [MediaSource] = [.music, .browser].filter { available.contains($0) }
    guard !ordered.isEmpty else { return nil }
    if ordered.count == 1 { return ordered[0] == current ? nil : ordered[0] }
    if let idx = ordered.firstIndex(of: current) { return ordered[(idx + 1) % ordered.count] }
    return ordered[0]
}

private func truncate(_ text: String, to maxLength: Int) -> String {
    guard maxLength > 0, text.count > maxLength else { return text }
    guard maxLength > 1 else { return String(text.prefix(maxLength)) }
    return text.prefix(maxLength - 1) + "…"
}
