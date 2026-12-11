import Foundation

/// A lyric sheet with its timing worked out once, when the lines arrive, instead of on every
/// frame: the karaoke carousel redraws up to 30 times a second and used to re-read the user's
/// extra delay from UserDefaults for every line on every frame.
///
/// Each line takes over at its *effective* time: its LRCLIB stamp plus a takeover delay of 0.1 s
/// per second of the gap it follows, clamped to 0.1–0.6 s (slow songs have longer lines whose
/// stamps sit further ahead of the vocal), plus the user's extra delay (0–2 s). The first line
/// follows no gap and always takes over 0.1 s after its stamp.
public struct LyricSheet: Equatable {
    public let lines: [LyricLine]
    /// The user's extra delay, clamped to 0…2 s.
    public let extraDelay: Double
    /// `lines[i].time` + takeover delay, per line.
    public let effectiveTimes: [Double]
    /// Song-pace proxy for the dancer's speed: ≈1 at a 3 s median gap between lines, clamped
    /// 0.7–1.4. No BPM is available, so line density stands in for tempo.
    public let tempoScale: Double

    public init(lines: [LyricLine], extraDelay: Double = 0) {
        self.lines = lines
        let extra = extraDelay.isFinite ? max(0, min(2, extraDelay)) : 0
        self.extraDelay = extra
        effectiveTimes = lines.indices.map { index in
            lines[index].time + Self.takeoverDelay(lines, index, extra: extra)
        }
        tempoScale = Self.tempoScale(lines)
    }

    public static let empty = LyricSheet(lines: [])

    public var isEmpty: Bool { lines.isEmpty }

    /// The current line: the last one whose effective time has passed, or nil before the first.
    /// A scan, not a binary search: effective times needn't be sorted when stamps sit closer
    /// together than the delay spread, and the rule is "the last one that has started".
    public func lineIndex(at position: Double) -> Int? {
        var index: Int?
        for (i, time) in effectiveTimes.enumerated() where position >= time { index = i }
        return index
    }

    /// A gap longer than this to the next line is an instrumental break, where a dancer shows.
    public static let breakGapThreshold: Double = 12
    /// The glide to the next line takes the last this-many seconds of a line's span.
    public static let glideDuration: Double = 1.2

    /// Where line `index` sits on the effective timeline: when it takes over, when its span ends
    /// (the next takeover, at most 20 s on, or 12 s for the last line) and when its glide toward
    /// the next line begins, the last ~1.2 s of the span. Time-anchored, not a fraction of the
    /// span, so a line sits fully centred while it is sung. Spans under 1.2 s glide across all of it.
    public func timeline(of index: Int) -> (start: Double, end: Double, glideStart: Double) {
        let start = effectiveTimes[index]
        let end = index + 1 < lines.count ? min(effectiveTimes[index + 1], start + 20) : start + 12
        let span = max(0.5, end - start)
        return (start, end, start + max(0, span - Self.glideDuration))
    }

    /// Whether the line at `index` is in an instrumental break at `position`.
    public func isInBreak(line index: Int, at position: Double) -> Bool {
        index + 1 < lines.count && (effectiveTimes[index + 1] - position) > Self.breakGapThreshold
    }

    /// True only when a frame drawn at `a` and one at `b` are provably identical, so the carousel
    /// may skip the second: both positions are on the same line, before its glide begins (every
    /// row is at rest) and outside a break (no dancer moving). Anything else, including the
    /// pre-song dancer, a seek across lines, the glide itself and a break, is not still.
    public func isStill(from a: Double, to b: Double) -> Bool {
        guard let index = lineIndex(at: a), lineIndex(at: b) == index else { return false }
        let glideStart = timeline(of: index).glideStart
        guard a <= glideStart, b <= glideStart else { return false }
        return !isInBreak(line: index, at: a) && !isInBreak(line: index, at: b)
    }

    private static func takeoverDelay(_ lines: [LyricLine], _ index: Int, extra: Double) -> Double {
        guard index > 0 else { return 0.1 }
        let gap = lines[index].time - lines[index - 1].time
        return min(0.6, max(0.1, 0.1 * gap)) + extra
    }

    private static func tempoScale(_ lines: [LyricLine]) -> Double {
        guard lines.count > 2 else { return 1 }
        var gaps: [Double] = []
        for i in 1..<lines.count {
            let gap = lines[i].time - lines[i - 1].time
            if gap > 0.2, gap < 20 { gaps.append(gap) }   // skip intros and breaks
        }
        guard !gaps.isEmpty else { return 1 }
        gaps.sort()
        let median = gaps[gaps.count / 2]
        return min(1.4, max(0.7, 3.0 / median))
    }
}
