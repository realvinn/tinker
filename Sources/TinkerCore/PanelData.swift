import Foundation

/// The last few minutes of System Monitor's cheap readings (CPU, memory, network), for the panel's
/// and the Dashboard's graphs.
///
/// Kept by time, not by count: System Monitor records every 5 s in the background (while the toy
/// is on, the setting allows it, and someone is at the Mac), and every second while the panel or
/// the Dashboard is open, so a count would let a minute with the panel open push out the background
/// history. A gap longer than `staleAfter` (the Mac slept, the screen was locked) starts afresh,
/// since a line joining a sample from an hour ago to now would draw a trend that never happened.
public struct SystemHistory: Equatable, Sendable {
    public struct Sample: Equatable, Sendable {
        /// Uptime of the reading (`SystemSnapshot.at`).
        public let at: TimeInterval
        /// 0...1, nil until CPU has its second sample.
        public let cpu: Double?
        /// 0...1 of physical memory.
        public let memory: Double?
        public let down: Double?
        public let up: Double?

        public init(at: TimeInterval, cpu: Double?, memory: Double?, down: Double?, up: Double?) {
            self.at = at; self.cpu = cpu; self.memory = memory; self.down = down; self.up = up
        }
    }

    /// How far back the history reaches.
    public static let defaultWindow: TimeInterval = 300
    /// A hard cap whatever the rate, so a stuck fast subscriber can't grow it without bound.
    public static let maxSamples = 600
    /// A gap longer than this between two points (or between the newest point and now) starts the
    /// graphs afresh.
    public static let staleAfter: TimeInterval = 120

    public let window: TimeInterval
    public private(set) var samples: [Sample] = []

    public init(window: TimeInterval = SystemHistory.defaultWindow) { self.window = max(10, window) }

    /// Adds a snapshot that has at least one of the graphed readings. A snapshot no newer than the
    /// last one is ignored: two subscribers are handed the same sampler pass.
    public mutating func append(_ snapshot: SystemSnapshot) {
        guard snapshot.cpu != nil || snapshot.memory != nil || snapshot.network != nil else { return }
        if let last = samples.last {
            guard snapshot.at > last.at else { return }
            if snapshot.at - last.at > Self.staleAfter { samples = [] }
        }
        samples.append(Sample(at: snapshot.at, cpu: snapshot.cpu?.total, memory: snapshot.memory?.usedFraction,
                              down: snapshot.network?.downBytesPerSecond, up: snapshot.network?.upBytesPerSecond))
        let oldest = snapshot.at - window
        if let keep = samples.firstIndex(where: { $0.at >= oldest }), keep > 0 { samples.removeFirst(keep) }
        if samples.count > Self.maxSamples { samples.removeFirst(samples.count - Self.maxSamples) }
    }

    /// Drops everything when the newest point is older than `staleAfter` at `now` (uptime).
    public mutating func dropStale(now: TimeInterval) {
        guard let last = samples.last, now - last.at > Self.staleAfter else { return }
        samples = []
    }

    /// The points within the last `span` seconds of the newest one.
    public func recent(_ span: TimeInterval) -> [Sample] {
        guard let last = samples.last else { return [] }
        let from = last.at - span
        guard let start = samples.firstIndex(where: { $0.at >= from }) else { return [] }
        return Array(samples[start...])
    }

    /// The largest network rate among `samples`, either way, so both lines share one scale. At
    /// least 64 KB/s, so an idle link draws as a flat line near the floor instead of noise blown
    /// up to full height.
    public static func networkPeak(_ samples: [Sample]) -> Double {
        let peak = samples.reduce(0) { max($0, $1.down ?? 0, $1.up ?? 0) }
        return max(64 * 1024, peak)
    }
}

/// Text for the panel that has to fit a tile or a pill.
public enum PanelText {
    /// A status row's title ("Microphones muted — click to unmute") as the pill's text and its
    /// button ("Microphones muted", "Unmute"). A title with no "— click to …" part keeps its text
    /// and gets "Stop".
    public static func status(_ title: String) -> (text: String, action: String) {
        let separators = [" — click to ", " - click to "]
        for separator in separators {
            if let range = title.range(of: separator) {
                let text = String(title[..<range.lowerBound])
                let verb = String(title[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                guard !verb.isEmpty else { return (text, "Stop") }
                return (text, verb.prefix(1).uppercased() + verb.dropFirst())
            }
        }
        return (title, "Stop")
    }

    /// A bar's label under the seven-day chart: the weekday as the calendar names it, one letter
    /// ("M") or, `long`, the short name ("Mon").
    public static func dayLetter(_ date: Date, long: Bool = false, calendar: Calendar = .current) -> String {
        let symbols = long ? calendar.shortWeekdaySymbols : calendar.veryShortWeekdaySymbols
        let weekday = calendar.component(.weekday, from: date)
        return symbols.indices.contains(weekday - 1) ? symbols[weekday - 1] : ""
    }

    /// "62%" for a 0...1 fraction, rounded, clamped.
    public static func percent(_ fraction: Double) -> String {
        "\(Int((min(1, max(0, fraction)) * 100).rounded()))%"
    }

    /// The speaker symbol for an output level, as the menu bar's own volume icon steps through
    /// them: slashed while muted, a bare speaker at zero, then one, two and three waves.
    public static func volumeSymbol(level: Double, muted: Bool) -> String {
        if muted { return "speaker.slash.fill" }
        if level <= 0.001 { return "speaker.fill" }
        if level < 0.34 { return "speaker.wave.1.fill" }
        if level < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    /// What the volume reads next to its slider: "—" when the device has no level of its own,
    /// "Muted", or the percent.
    public static func volumeText(level: Float?, muted: Bool) -> String {
        guard let level else { return "—" }
        return muted ? "Muted" : percent(Double(level))
    }
}
