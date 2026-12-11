import Foundation

/// One timed lyric line: when it should appear (seconds into the track) and its text.
public struct LyricLine: Equatable {
    public init(time: Double, text: String) { self.time = time; self.text = text }
    public let time: Double
    public let text: String
}

/// Fetches synced lyrics for the current track from LRCLIB (https://lrclib.net) — a free,
/// keyless, open lyrics database. Spotify's AppleScript dictionary exposes no lyrics at all,
/// and Genius has no official lyrics API, so LRCLIB is the practical source: matched by
/// artist + title (+ duration as a tiebreaker), it returns standard LRC (`[mm:ss.xx]line`)
/// which we parse into `LyricLine`s.
///
/// Requests are coalesced per track key and results cached in-memory (LRCLIB asks clients to
/// be considerate; the 2 s now-playing tick must not mean a request every tick). A track that
/// comes back with no lyrics is remembered too, so we don't re-query it every poll.
public final class LyricsService {
    public static let shared = LyricsService()

    /// A fetched lyric sheet, or `.none` for "queried and none exists" (negative cache).
    private var cache: [String: [LyricLine]?] = [:]
    private static let cacheLimit = 200
    /// The track key a fetch is currently in flight for, so the poll loop can't stack requests.
    private var inFlight: Set<String> = []

    /// Result of a lookup for the widget: either lines, "no lyrics exist", or "still loading".
    public enum Availability { case loaded([LyricLine]), unavailable, pending }

    /// Lyrics for a track. Returns instantly from cache when present; otherwise kicks off a
    /// background fetch (whose completion re-delivers via the caller's own next poll/requery)
    /// and reports `.pending`. `duration` disambiguates covers/live versions when > 0.
    public func lyrics(artist: String, title: String, duration: Double,
                completion: @escaping ([LyricLine]?) -> Void) -> Availability {
        let key = cacheKey(artist: artist, title: title, duration: duration)
        guard !artist.isEmpty, !title.isEmpty else { return .unavailable }
        if let cached = cache[key] {
            if let lines = cached { return .loaded(lines) }
            return .unavailable
        }
        if inFlight.contains(key) { return .pending }
        inFlight.insert(key)

        var components = URLComponents(string: "https://lrclib.net/api/search")!
        components.queryItems = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist),
        ]
        var request = URLRequest(url: components.url!)
        // LRCLIB's implementation requirement: identify your client with a User-Agent.
        request.setValue("Tinker/1.0 (personal Touch Bar app)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 10

        URLSession.shared.dataTask(with: request) { [weak self] data, response, _ in
            guard let self else { return }
            let parsed: [LyricLine]?
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200,
               let data,
               let entries = try? JSONDecoder().decode([LRCLIBEntry].self, from: data),
               let best = Self.pickBest(entries: entries, duration: duration),
               let lrc = best.syncedLyrics {
                let lines = Self.parse(lrc: lrc)
                parsed = lines.isEmpty ? nil : lines
            } else {
                parsed = nil
            }
            DispatchQueue.main.async {
                // All cache/inFlight mutation happens on the main queue — including this
                // removal. It previously ran via `defer` on URLSession's internal queue,
                // racing the caller's insert/contains on the main thread (unsynchronised
                // Set mutation → possible crash/corruption).
                self.inFlight.remove(key)
                // A 200 with no usable entry is a real "no lyrics exist" → cache it.
                // Any other status (5xx, rate limit, HTML error page) must NOT poison the
                // negative cache — leave the key uncached so the next lookup retries, while
                // still completing so the widget never hangs in `.pending`.
                if status == 200 {
                    // Only the track on air and its replay can ever hit, so a crude bound is
                    // enough: a process that runs for weeks must not keep every song it met.
                    if self.cache.count >= Self.cacheLimit { self.cache.removeAll() }
                    self.cache[key] = parsed   // negative result cached too
                }
                completion(parsed)
            }
        }.resume()
        return .pending
    }

    private func cacheKey(artist: String, title: String, duration: Double) -> String {
        // Duration bucketed to whole seconds — Spotify reports ms-derived doubles that drift
        // slightly between plays of the same track; exact equality would split the cache.
        "\(artist.lowercased())|\(title.lowercased())|\(Int(duration))"
    }

    /// Prefers an entry whose duration matches within 2s (covers/live cuts differ); falls back
    /// to the first entry that HAS synced lyrics, then any entry at all.
    private static func pickBest(entries: [LRCLIBEntry], duration: Double) -> LRCLIBEntry? {
        if duration > 0, let exact = entries.first(where: { abs($0.duration - duration) < 2 }) {
            return exact
        }
        return entries.first { $0.syncedLyrics?.isEmpty == false } ?? entries.first
    }

    /// `[mm:ss]` / `[mm:ss.xx]` / `[mm:ss.xxx]` — digits only, so metadata tags like `[ti:Yellow]` or
    /// `[offset:+500]` never match. Compiled once: matching is thread-safe and `parse` runs per fetch.
    private static let timeTag = try! NSRegularExpression(pattern: #"^\[(\d{1,3}):(\d{1,2})(?:\.(\d{1,3}))?\]"#)

    /// Parses standard LRC text: `[mm:ss.xx]` (and `[mm:ss]`) prefixes, one or more per line.
    public static func parse(lrc: String) -> [LyricLine] {
        var lines: [LyricLine] = []
        let timeTag = Self.timeTag
        for raw in lrc.split(separator: "\n", omittingEmptySubsequences: true) {
            var rest = String(raw)
            var times: [Double] = []
            // Strip EVERY leading timestamp tag (repeated-chorus lines have several).
            while let match = timeTag.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)) {
                func group(_ i: Int) -> String { match.range(at: i).location == NSNotFound ? "" : String(rest[Range(match.range(at: i), in: rest)!]) }
                let minutes = Double(group(1)) ?? 0
                let seconds = Double(group(2)) ?? 0
                var fraction = 0.0
                let digits = group(3)
                if !digits.isEmpty { fraction = (Double(digits) ?? 0) / pow(10, Double(digits.count)) }
                times.append(minutes * 60 + seconds + fraction)
                rest = String(rest[Range(match.range, in: rest)!.upperBound...])
            }
            let text = rest.trimmingCharacters(in: .whitespaces)
            guard !times.isEmpty, !text.isEmpty else { continue }
            for t in times { lines.append(LyricLine(time: t, text: text)) }
        }
        return lines.sorted { $0.time < $1.time }
    }

    /// The line active at `position` seconds — the last line whose time has arrived.
    public static func currentLine(in lines: [LyricLine], at position: Double) -> LyricLine? {
        var current: LyricLine?
        for line in lines where line.time <= position { current = line }
        return current
    }

    /// Index of the active line (same rule as `currentLine`), so callers can show its
    /// neighbours — nil when the playhead is before the first line or the sheet is empty.
    public static func lineIndex(in lines: [LyricLine], at position: Double) -> Int? {
        guard !lines.isEmpty, position >= lines[0].time else { return nil }
        // Binary search: last index whose time <= position.
        var low = 0, high = lines.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lines[mid].time <= position { low = mid } else { high = mid - 1 }
        }
        return low
    }

    private struct LRCLIBEntry: Decodable {
        let duration: Double
        let instrumental: Bool?
        let syncedLyrics: String?
    }
}
