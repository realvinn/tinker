import Foundation

/// The coding agents Agent Usage reads. Each is read from its own local session logs only.
public enum AgentKind: String, CaseIterable, Sendable, Hashable {
    case claude, codex

    /// What the menu and Settings call it.
    public var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        }
    }

    /// The tool itself, for Settings copy.
    public var toolName: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        }
    }
}

/// Token counts for one stretch of usage, split the way the price lists split them.
///
/// `input` is input that was neither read from nor written to a prompt cache. Codex reports its
/// cached input as part of `input_tokens`; the parser subtracts it, so the four kinds here never
/// overlap and `total` is the real sum.
public struct TokenUsage: Equatable, Hashable, Sendable {
    public var input: Int
    public var output: Int
    /// Tokens written to the prompt cache (both lifetimes).
    public var cacheWrite: Int
    /// The part of `cacheWrite` that used the one-hour lifetime, which is priced higher.
    public var cacheWrite1h: Int
    public var cacheRead: Int

    public init(input: Int = 0, output: Int = 0, cacheWrite: Int = 0, cacheWrite1h: Int = 0, cacheRead: Int = 0) {
        self.input = max(0, input)
        self.output = max(0, output)
        self.cacheWrite = max(0, cacheWrite)
        self.cacheWrite1h = min(max(0, cacheWrite1h), max(0, cacheWrite))
        self.cacheRead = max(0, cacheRead)
    }

    public static let zero = TokenUsage()

    public var isEmpty: Bool { input == 0 && output == 0 && cacheWrite == 0 && cacheRead == 0 }

    /// The headline "tokens" figure: what was newly sent, written to a cache or generated.
    /// Cache reads are left out because they are the same context re-read on every turn: counted
    /// in, they make a long session look a hundred times bigger than the work it did. They have
    /// their own line, and the estimated cost still prices them.
    public var fresh: Int { input + output + cacheWrite }

    /// Everything, cache reads included.
    public var total: Int { fresh + cacheRead }

    public static func + (a: TokenUsage, b: TokenUsage) -> TokenUsage {
        TokenUsage(input: a.input + b.input, output: a.output + b.output,
                   cacheWrite: a.cacheWrite + b.cacheWrite, cacheWrite1h: a.cacheWrite1h + b.cacheWrite1h,
                   cacheRead: a.cacheRead + b.cacheRead)
    }

    public static func += (a: inout TokenUsage, b: TokenUsage) { a = a + b }

    /// `a - b` per field, never below zero.
    public static func - (a: TokenUsage, b: TokenUsage) -> TokenUsage {
        TokenUsage(input: a.input - b.input, output: a.output - b.output,
                   cacheWrite: a.cacheWrite - b.cacheWrite, cacheWrite1h: a.cacheWrite1h - b.cacheWrite1h,
                   cacheRead: a.cacheRead - b.cacheRead)
    }

    /// The larger of each field. A message that streams is logged more than once with a growing
    /// output count, and the last record is the whole message.
    public func merged(with other: TokenUsage) -> TokenUsage {
        TokenUsage(input: max(input, other.input), output: max(output, other.output),
                   cacheWrite: max(cacheWrite, other.cacheWrite), cacheWrite1h: max(cacheWrite1h, other.cacheWrite1h),
                   cacheRead: max(cacheRead, other.cacheRead))
    }
}

/// One billed request found in a log: who, which model, when, how much.
public struct UsageEvent: Equatable, Sendable {
    public let agent: AgentKind
    public let model: String
    public let time: Date
    public let usage: TokenUsage
    /// Identifies the request, so repeats of it in the same or another file count once. Nil for a
    /// source that de-duplicates by other means (Codex's running totals).
    public let key: String?

    public init(agent: AgentKind, model: String, time: Date, usage: TokenUsage, key: String? = nil) {
        self.agent = agent; self.model = model; self.time = time; self.usage = usage; self.key = key
    }
}

/// One usage limit window as Codex logs it: how much of it is used and when it resets.
public struct RateLimitWindow: Equatable, Sendable {
    /// 0...100 (a log may exceed 100 briefly; callers clamp for display).
    public let usedPercent: Double
    public let windowMinutes: Int
    public let resetsAt: Date

    public init(usedPercent: Double, windowMinutes: Int, resetsAt: Date) {
        self.usedPercent = usedPercent; self.windowMinutes = windowMinutes; self.resetsAt = resetsAt
    }

    /// "5-hour", "7-day", "90-minute": the window's length as a phrase.
    public var lengthLabel: String {
        if windowMinutes > 0, windowMinutes % 1440 == 0 { return "\(windowMinutes / 1440)-day" }
        if windowMinutes > 0, windowMinutes % 60 == 0 { return "\(windowMinutes / 60)-hour" }
        return "\(windowMinutes)-minute"
    }
}

/// A rate-limit reading from a log line: both windows as they stood at `observedAt`.
public struct RateLimitSnapshot: Equatable, Sendable {
    public let observedAt: Date
    public let primary: RateLimitWindow?
    public let secondary: RateLimitWindow?

    public init(observedAt: Date, primary: RateLimitWindow?, secondary: RateLimitWindow?) {
        self.observedAt = observedAt; self.primary = primary; self.secondary = secondary
    }

    public var windows: [RateLimitWindow] { [primary, secondary].compactMap { $0 } }
}

/// Timestamps as the logs write them. Both tools use ISO 8601 with a `Z` and fractional seconds
/// (`2026-10-21T00:55:42.906Z`); a hand parser for that shape is several times faster than a
/// formatter, which matters over tens of thousands of lines, and anything else falls back to one.
public enum LogTime {
    public static func parse(_ text: String) -> Date? {
        if let fast = parseFast(text) { return fast }
        return fallback(text)
    }

    /// `YYYY-MM-DDTHH:MM:SS[.fraction]Z`, UTC.
    private static func parseFast(_ text: String) -> Date? {
        var utf8 = text.utf8.makeIterator()
        func digits(_ count: Int) -> Int? {
            var value = 0
            for _ in 0..<count {
                guard let c = utf8.next(), c >= 48, c <= 57 else { return nil }
                value = value * 10 + Int(c - 48)
            }
            return value
        }
        func expect(_ byte: UInt8) -> Bool { utf8.next() == byte }
        guard let year = digits(4), expect(45), let month = digits(2), expect(45), let day = digits(2),
              expect(84), let hour = digits(2), expect(58), let minute = digits(2), expect(58),
              let second = digits(2) else { return nil }
        var fraction = 0.0
        var next = utf8.next()
        if next == 46 {
            var scale = 0.1
            next = utf8.next()
            while let c = next, c >= 48, c <= 57 {
                fraction += Double(c - 48) * scale
                scale /= 10
                next = utf8.next()
            }
        }
        guard next == 90, utf8.next() == nil else { return nil }
        guard (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second < 61 else { return nil }
        let days = daysFromCivil(year: year, month: month, day: day)
        return Date(timeIntervalSince1970: Double(days * 86_400 + hour * 3600 + minute * 60 + second) + fraction)
    }

    /// Days since 1970-01-01 of a proleptic Gregorian date (Howard Hinnant's algorithm).
    static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    private static func fallback(_ text: String) -> Date? {
        // The formatter ignores trailing junk, so insist the text ends the way a timestamp does.
        guard text.hasSuffix("Z") || text.range(of: #"[+-]\d{2}:?\d{2}$"#, options: .regularExpression) != nil else { return nil }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }
}
