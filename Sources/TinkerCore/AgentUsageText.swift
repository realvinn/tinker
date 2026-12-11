import Foundation

/// The words and numbers Agent Usage shows, built from a report. Nothing here reads a clock or
/// a locale: times come through `time`, so the menu, Settings and the tests agree.
public enum AgentUsageText {
    /// "842", "9.8k", "123k", "1.2M", "3.4B": three or four characters, so a menu row stays short.
    public static func tokens(_ count: Int) -> String {
        let n = max(0, count)
        guard n >= 1000 else { return String(n) }
        let units: [(Double, String)] = [(1e3, "k"), (1e6, "M"), (1e9, "B")]
        var index = 0
        for (i, unit) in units.enumerated() where Double(n) >= unit.0 { index = i }
        while true {
            let value = Double(n) / units[index].0
            let rounded = value < 10 ? (value * 10).rounded() / 10 : value.rounded()
            if rounded >= 1000, index + 1 < units.count { index += 1; continue }
            let text = value < 10 && rounded < 10
                ? String(format: "%.1f", rounded).replacingOccurrences(of: ".0", with: "")
                : String(format: "%.0f", rounded)
            return text + units[index].1
        }
    }

    /// "$4.10", "$128", "<$0.01".
    public static func dollars(_ value: Double) -> String {
        if value < 0.005 { return "<$0.01" }
        if value < 100 { return String(format: "$%.2f", value) }
        let whole = Int(value.rounded())
        let digits = String(whole)
        var grouped = ""
        for (offset, character) in digits.reversed().enumerated() {
            if offset > 0, offset % 3 == 0 { grouped.append(",") }
            grouped.append(character)
        }
        return "$" + String(grouped.reversed())
    }

    /// "≈ $4.10", with a "+" when some tokens had no price and are not in it. Nil when nothing
    /// could be priced, or when the period is empty (a model used earlier in the week is priced
    /// at zero for a quiet day, and "≈ <$0.01" beside "0 tokens" reads as if something was spent).
    public static func estimate(_ period: PeriodUsage) -> String? {
        guard let cost = period.cost, !period.usage.isEmpty else { return nil }
        return "≈ \(dollars(cost))" + (period.unpricedTokens > 0 ? "+" : "")
    }

    public static func percent(_ value: Double) -> String { "\(Int(min(100, max(0, value)).rounded()))%" }

    /// "5-hour limit".
    public static func limitName(_ window: RateLimitWindow) -> String { "\(window.lengthLabel) limit" }

    // MARK: Menu

    /// The one compact row for an agent, or nil when it has nothing to show.
    /// "Claude · 1.2M tokens today · ≈ $4.10", "Codex · 62% of 5-hour limit · resets 15:40".
    public static func menuTitle(_ report: AgentReport, time: (Date) -> String) -> String? {
        guard report.hasData else { return nil }
        let name = report.agent.displayName
        if let limit = report.liveLimit {
            return "\(name) · \(percent(limit.percent)) of \(limitName(limit.window)) · resets \(time(limit.window.resetsAt))"
        }
        var parts = ["\(name) · \(tokens(report.today.usage.fresh)) tokens today"]
        if let estimate = estimate(report.today) { parts.append(estimate) }
        return parts.joined(separator: " · ")
    }

    /// The one greyed row the Tinker menu shows while no agent has a row of its own, so a
    /// switched-on Agent Usage is never invisible there (it used to show nothing at all until
    /// there was something to count, which read as a toy that had not started): the logs have not
    /// been read yet, every agent is switched off in Settings, or the ones that are on have
    /// nothing in the last seven days. Nil when at least one agent has a row.
    public static func menuPlaceholder(_ report: AgentUsageReport?, settings: AgentUsageSettings) -> String? {
        guard let report else { return "Agent Usage · reading logs…" }
        guard !settings.agents.isEmpty else { return "Agent Usage · no agents switched on" }
        let shown = report.agents.filter { settings.isShown($0.agent) }
        guard !shown.contains(where: \.hasData) else { return nil }
        return "Agent Usage · nothing in the last 7 days"
    }

    /// One period as a line: "1.2M tokens · ≈ $4.10".
    public static func periodLine(_ period: PeriodUsage) -> String {
        var line = "\(tokens(period.usage.fresh)) tokens"
        if let estimate = estimate(period) { line += " · \(estimate)" }
        return line
    }

    /// The submenu's rows, in order. `.separator` marks a divider; a row with no `title` content
    /// never appears.
    public enum DetailRow: Equatable {
        case info(String)
        case heading(String)
        case separator
    }

    public static func details(_ report: AgentReport, now: Date, time: (Date) -> String) -> [DetailRow] {
        var rows: [DetailRow] = []
        rows.append(.info("Today: \(periodLine(report.today))"))
        if let window = report.window, let span = report.windowSpan {
            let source = span.source == .reported ? "resets \(time(span.end))" : "ends about \(time(span.end))"
            rows.append(.info("5-hour window: \(periodLine(window)) (\(source))"))
        } else {
            rows.append(.info("5-hour window: none open"))
        }
        rows.append(.info("Last 7 days: \(periodLine(report.week))"))

        let week = report.week.usage
        if !week.isEmpty {
            rows.append(.separator)
            rows.append(.heading("Last 7 days, by kind"))
            rows.append(.info("Input: \(tokens(week.input))"))
            rows.append(.info("Output: \(tokens(week.output))"))
            rows.append(.info("Cache writes: \(tokens(week.cacheWrite))"))
            rows.append(.info("Cache reads: \(tokens(week.cacheRead)) (not in the token counts above)"))
        }

        if !report.models.isEmpty {
            rows.append(.separator)
            rows.append(.heading("Last 7 days, by model"))
            for model in report.models.prefix(8) {
                var line = "\(model.model): \(tokens(model.week.usage.fresh)) tokens"
                if let estimate = estimate(model.week) { line += " · \(estimate)" } else { line += " · not priced" }
                rows.append(.info(line))
            }
        }

        if !report.limits.isEmpty {
            rows.append(.separator)
            rows.append(.heading("Limits"))
            for limit in report.limits {
                if limit.isReset {
                    rows.append(.info("\(limit.window.lengthLabel.capitalizedFirst) limit: reset at \(time(limit.window.resetsAt))"))
                } else {
                    rows.append(.info("\(limit.window.lengthLabel.capitalizedFirst) limit: \(percent(limit.percent)) used · resets \(time(limit.window.resetsAt))"))
                }
            }
        }
        return rows
    }

    // MARK: Touch Bar glance

    /// What a Touch Bar widget needs for one agent: short strings and, where the agent records a
    /// limit, a 0...1 level.
    public struct Glance: Equatable, Sendable {
        public let agent: AgentKind
        /// "Claude".
        public let name: String
        /// "1.2M today": fits a small button.
        public let short: String
        /// "1.2M tokens today · ≈ $4.10", or the limit line.
        public let long: String
        /// "≈ $4.10", when it could be priced.
        public let estimate: String?
        /// 0...1 of the shortest live limit window; nil when the agent records none.
        public let level: Double?
        /// "5-hour limit", naming what `level` measures.
        public let levelCaption: String?
        /// "resets 15:40".
        public let resetText: String?
    }

    public static func glance(_ report: AgentReport, time: (Date) -> String) -> Glance? {
        guard let title = menuTitle(report, time: time) else { return nil }
        let limit = report.liveLimit
        return Glance(agent: report.agent, name: report.agent.displayName,
                      short: "\(tokens(report.today.usage.fresh)) today",
                      long: String(title.dropFirst(report.agent.displayName.count + 3)),
                      estimate: estimate(report.today),
                      level: limit.map { $0.percent / 100 }, levelCaption: limit.map { limitName($0.window) },
                      resetText: limit.map { "resets \(time($0.window.resetsAt))" })
    }

    public static func glances(_ report: AgentUsageReport, time: (Date) -> String) -> [Glance] {
        report.agents.compactMap { glance($0, time: time) }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
