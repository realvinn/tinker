import Foundation

/// Usage for one period: the tokens and what they would have cost at API prices.
public struct PeriodUsage: Equatable, Sendable {
    public var usage: TokenUsage
    /// Dollars at the built-in prices, for the models that have one; nil when none did.
    public var cost: Double?
    /// Fresh tokens of models without a price, which the dollar figure leaves out.
    public var unpricedTokens: Int

    public static let empty = PeriodUsage(usage: .zero, cost: nil, unpricedTokens: 0)
}

/// One model's usage in the three periods.
public struct ModelUsage: Equatable, Sendable {
    public let model: String
    public let today: PeriodUsage
    public let window: PeriodUsage
    public let week: PeriodUsage
}

/// The current 5-hour window and where its edges came from.
public struct UsageWindow: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        /// Worked out from the activity in the logs (see `AgentUsageLedger.estimatedWindow`).
        case estimated
        /// Named by the agent's own rate-limit record.
        case reported
    }
    public let start: Date
    public let end: Date
    public let source: Source
}

/// A rate-limit window as Settings and the menu show it.
public struct LimitReading: Equatable, Sendable {
    public let window: RateLimitWindow
    /// True once `resetsAt` has passed: the percentage described a window that has ended, so it
    /// is no longer shown as current.
    public let isReset: Bool
    /// 0...100.
    public var percent: Double { min(100, max(0, window.usedPercent)) }
}

/// One calendar day's usage, for the panel's seven-day chart.
public struct DayUsage: Equatable, Sendable {
    /// Local midnight that starts the day.
    public let start: Date
    public let period: PeriodUsage
}

public struct AgentReport: Equatable, Sendable {
    public let agent: AgentKind
    public let today: PeriodUsage
    /// Nil when there is no current window (idle for five hours or more).
    public let window: PeriodUsage?
    public let windowSpan: UsageWindow?
    public let week: PeriodUsage
    /// Per model over the last seven days, biggest first.
    public let models: [ModelUsage]
    /// Rate-limit windows from the log, shortest first. Empty for an agent that records none.
    public let limits: [LimitReading]
    /// When the limit reading was logged.
    public let limitsObservedAt: Date?
    /// The last seven calendar days, oldest first, today last: every day is there, an idle one
    /// with nothing in it.
    public var days: [DayUsage] = []

    /// Anything to show: seven days of usage, or a limit reading.
    public var hasData: Bool { !week.usage.isEmpty || !limits.isEmpty }

    /// The limit window to lead with: the shortest one that has not reset.
    public var liveLimit: LimitReading? { limits.first { !$0.isReset } }
}

public struct AgentUsageReport: Equatable, Sendable {
    public let generatedAt: Date
    public let agents: [AgentReport]

    public func report(for agent: AgentKind) -> AgentReport? { agents.first { $0.agent == agent } }
    public var withData: [AgentReport] { agents.filter(\.hasData) }
}

/// The running totals: every request found in the logs, summed into five-minute buckets per
/// agent and model, for as long as the longest window needs them and no longer. A refresh adds
/// only new lines to it, so its cost is proportional to what changed.
///
/// Pure data; reading files is `AgentUsageEngine`'s.
///
/// Windows (all over `now`):
/// - Today: from local midnight (`Calendar.startOfDay`, so a day with a clock change is 23 or 25
///   hours long, as it is on the wall).
/// - Last 7 days: the 168 hours up to now.
/// - 5-hour window: the agents bill in 5-hour blocks that start with the first request after the
///   previous block ended. The logs do not say where Anthropic puts the edge, so it is estimated
///   the way community tools do: a block starts at the first activity after the last block ended,
///   rounded down to the hour (UTC, which is also local for a whole-hour zone), and lasts five
///   hours; "current" means now is inside it. Walking the retained history from the oldest
///   bucket, a gap of five hours or more makes the chain independent of where it started. Where
///   Codex logs a reset time for its 5-hour limit that has not passed, that wins (`.reported`).
///
/// Buckets are five minutes wide, so a window edge can include up to five minutes more than the
/// exact second. Midnight, the hour and every common zone offset fall on a bucket edge, so today
/// and the 5-hour window are exact.
public struct AgentUsageLedger {
    public static let bucketSeconds = 300
    /// How long buckets are kept: a week for the longest window, and a day of margin for the walk
    /// that finds where the 5-hour window starts.
    public static let retention: TimeInterval = 8 * 86_400

    private struct BucketKey: Hashable {
        let agent: AgentKind
        let model: String
        let index: Int
    }

    private struct Seen {
        let bucket: BucketKey
        var usage: TokenUsage
    }

    private var buckets: [BucketKey: TokenUsage] = [:]
    private var seen: [String: Seen] = [:]
    private var limitSnapshots: [AgentKind: RateLimitSnapshot] = [:]

    public init() {}

    public var bucketCount: Int { buckets.count }
    public var isEmpty: Bool { buckets.isEmpty && limitSnapshots.isEmpty }

    static func index(of time: Date) -> Int { Int((time.timeIntervalSince1970 / Double(bucketSeconds)).rounded(.down)) }
    private static func date(ofIndex index: Int) -> Date { Date(timeIntervalSince1970: Double(index * bucketSeconds)) }

    // MARK: Adding

    /// Counts a request. A request already counted (same `key`) only adds what it has more of
    /// than the earlier record, in the earlier record's bucket. Requests older than the retention
    /// are dropped: they could never reach a window.
    public mutating func add(_ event: UsageEvent, now: Date) {
        guard event.time.timeIntervalSince(now) > -Self.retention else { return }
        let key = BucketKey(agent: event.agent, model: event.model, index: Self.index(of: event.time))
        guard let id = event.key else {
            buckets[key, default: .zero] += event.usage
            return
        }
        let scoped = "\(event.agent.rawValue)|\(id)"
        if var earlier = seen[scoped] {
            let merged = earlier.usage.merged(with: event.usage)
            let extra = merged - earlier.usage
            guard !extra.isEmpty else { return }
            buckets[earlier.bucket, default: .zero] += extra
            earlier.usage = merged
            seen[scoped] = earlier
        } else {
            buckets[key, default: .zero] += event.usage
            seen[scoped] = Seen(bucket: key, usage: event.usage)
        }
    }

    /// Keeps the newest reading per agent.
    public mutating func record(limits snapshot: RateLimitSnapshot, for agent: AgentKind) {
        if let current = limitSnapshots[agent], current.observedAt >= snapshot.observedAt { return }
        limitSnapshots[agent] = snapshot
    }

    /// Forgets what is too old to matter.
    public mutating func prune(now: Date) {
        let oldest = Self.index(of: now.addingTimeInterval(-Self.retention))
        buckets = buckets.filter { $0.key.index >= oldest }
        seen = seen.filter { $0.value.bucket.index >= oldest }
    }

    public mutating func removeAll() {
        buckets = [:]
        seen = [:]
        limitSnapshots = [:]
    }

    // MARK: Windows

    /// The 5-hour block that `now` falls in, from activity alone, or nil if it is not inside one.
    public static func estimatedWindow(activeIndices: [Int], now: Date) -> UsageWindow? {
        let hour = 3600
        let length = 5 * hour
        var start: Int?
        var end = 0
        for index in activeIndices.sorted() {
            let t = index * bucketSeconds
            if start == nil || t >= end {
                start = t - ((t % hour) + hour) % hour
                end = start! + length
            }
        }
        guard let start else { return nil }
        let nowSeconds = now.timeIntervalSince1970
        guard nowSeconds >= Double(start), nowSeconds < Double(end) else { return nil }
        return UsageWindow(start: Date(timeIntervalSince1970: Double(start)),
                           end: Date(timeIntervalSince1970: Double(end)), source: .estimated)
    }

    // MARK: Reporting

    public func report(now: Date, calendar: Calendar = .current, agents: [AgentKind] = AgentKind.allCases,
                       prices: [String: ModelPrice] = PriceTable.table) -> AgentUsageReport {
        AgentUsageReport(generatedAt: now, agents: agents.map { report(for: $0, now: now, calendar: calendar, prices: prices) })
    }

    private func report(for agent: AgentKind, now: Date, calendar: Calendar, prices: [String: ModelPrice]) -> AgentReport {
        let todayFrom = Self.index(of: calendar.startOfDay(for: now))
        let weekFrom = Self.index(of: now.addingTimeInterval(-7 * 86_400))

        let readings = limitSnapshots[agent].map { Self.readings($0, now: now) } ?? []
        var span: UsageWindow?
        if let reported = readings.first(where: { $0.window.windowMinutes == 300 && !$0.isReset }) {
            let end = reported.window.resetsAt
            span = UsageWindow(start: end.addingTimeInterval(-300 * 60), end: end, source: .reported)
        } else {
            let active = Set(buckets.keys.filter { $0.agent == agent }.map(\.index))
            span = Self.estimatedWindow(activeIndices: Array(active), now: now)
        }
        let windowFrom = span.map { Self.index(of: $0.start) }
        let windowTo = span.map { Self.index(of: $0.end) }

        var perModel: [String: (today: TokenUsage, window: TokenUsage, week: TokenUsage)] = [:]
        for (key, usage) in buckets where key.agent == agent && key.index >= weekFrom {
            var entry = perModel[key.model] ?? (.zero, .zero, .zero)
            entry.week += usage
            if key.index >= todayFrom { entry.today += usage }
            if let from = windowFrom, let to = windowTo, key.index >= from, key.index < to { entry.window += usage }
            perModel[key.model] = entry
        }

        func period(_ pick: ((today: TokenUsage, window: TokenUsage, week: TokenUsage)) -> TokenUsage) -> PeriodUsage {
            var total = TokenUsage.zero
            var cost: Double?
            var unpriced = 0
            for (model, entry) in perModel {
                let usage = pick(entry)
                total += usage
                if let price = PriceTable.price(for: model, in: prices) {
                    cost = (cost ?? 0) + price.cost(of: usage)
                } else {
                    unpriced += usage.fresh
                }
            }
            return PeriodUsage(usage: total, cost: cost, unpricedTokens: unpriced)
        }

        func modelPeriod(_ model: String, _ usage: TokenUsage) -> PeriodUsage {
            if let price = PriceTable.price(for: model, in: prices) {
                return PeriodUsage(usage: usage, cost: price.cost(of: usage), unpricedTokens: 0)
            }
            return PeriodUsage(usage: usage, cost: nil, unpricedTokens: usage.fresh)
        }

        let models = perModel
            .map { model, entry in
                ModelUsage(model: model, today: modelPeriod(model, entry.today),
                           window: modelPeriod(model, entry.window), week: modelPeriod(model, entry.week))
            }
            .filter { !$0.week.usage.isEmpty }
            .sorted { ($0.week.usage.total, $1.model) > ($1.week.usage.total, $0.model) }

        var report = AgentReport(agent: agent, today: period { $0.today },
                                 window: span == nil ? nil : period { $0.window }, windowSpan: span,
                                 week: period { $0.week }, models: models, limits: readings,
                                 limitsObservedAt: limitSnapshots[agent]?.observedAt)
        report.days = days(for: agent, now: now, calendar: calendar, prices: prices)
        return report
    }

    /// Seven calendar days up to and including today, oldest first. A day's edges are local
    /// midnights (`Calendar`), so a day with a clock change is 23 or 25 hours long.
    private func days(for agent: AgentKind, now: Date, calendar: Calendar,
                      prices: [String: ModelPrice]) -> [DayUsage] {
        let today = calendar.startOfDay(for: now)
        let starts: [Date] = (0..<7).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
        guard let first = starts.first else { return [] }
        let edges = starts.map { Self.index(of: $0) }
        let from = Self.index(of: first)
        var perDay = [[String: TokenUsage]](repeating: [:], count: starts.count)
        for (key, usage) in buckets where key.agent == agent && key.index >= from {
            // The last edge at or before the bucket: the day it falls in.
            guard let day = edges.lastIndex(where: { $0 <= key.index }) else { continue }
            perDay[day][key.model, default: .zero] += usage
        }
        return zip(starts, perDay).map { start, models in
            var total = TokenUsage.zero
            var cost: Double?
            var unpriced = 0
            for (model, usage) in models {
                total += usage
                if let price = PriceTable.price(for: model, in: prices) {
                    cost = (cost ?? 0) + price.cost(of: usage)
                } else {
                    unpriced += usage.fresh
                }
            }
            return DayUsage(start: start, period: PeriodUsage(usage: total, cost: cost, unpricedTokens: unpriced))
        }
    }

    private static func readings(_ snapshot: RateLimitSnapshot, now: Date) -> [LimitReading] {
        snapshot.windows
            .map { LimitReading(window: $0, isReset: $0.resetsAt <= now) }
            .sorted { $0.window.windowMinutes < $1.window.windowMinutes }
    }
}
