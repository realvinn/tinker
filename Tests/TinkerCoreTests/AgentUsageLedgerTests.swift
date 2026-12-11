import Foundation
import Testing
@testable import TinkerCore

private func calendar(_ zone: String) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: zone)!
    return calendar
}

private let utc = calendar("UTC")

/// A UTC moment on 13 Nov 2026.
private func at(_ hour: Int, _ minute: Int = 0, _ second: Int = 0, day: Int = 13, month: Int = 11) -> Date {
    utc.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute, second: second))!
}

private func event(_ time: Date, agent: AgentKind = .claude, model: String = "claude-opus-5-5",
                   key: String? = nil, input: Int = 0, output: Int = 0, write: Int = 0, read: Int = 0) -> UsageEvent {
    UsageEvent(agent: agent, model: model, time: time,
               usage: TokenUsage(input: input, output: output, cacheWrite: write, cacheRead: read), key: key)
}

// MARK: Pricing

@Test func priceTableCostsEachKindSeparately() throws {
    let opus = try #require(PriceTable.price(for: "claude-opus-5-5"))
    #expect(opus.cost(of: TokenUsage(input: 1_000_000)) == 4)
    #expect(opus.cost(of: TokenUsage(output: 1_000_000)) == 20)
    #expect(opus.cost(of: TokenUsage(cacheRead: 1_000_000)) == 0.2)
    #expect(opus.cost(of: TokenUsage(cacheWrite: 1_000_000)) == 5)                       // 1.25x input
    #expect(opus.cost(of: TokenUsage(cacheWrite: 1_000_000, cacheWrite1h: 1_000_000)) == 8)   // 2x input
    #expect(abs(opus.cost(of: TokenUsage(cacheWrite: 1_000_000, cacheWrite1h: 400_000)) - (0.6 * 5 + 0.4 * 8)) < 1e-9)
}

@Test func priceLookupIgnoresDatesAndContextSuffixesButNothingElse() {
    #expect(PriceTable.price(for: "claude-haiku-4-5-20251001") == PriceTable.table["claude-haiku-4-5"])
    #expect(PriceTable.price(for: "claude-opus-5-5[1m]") == PriceTable.table["claude-opus-5-5"])
    #expect(PriceTable.price(for: "CLAUDE-SONNET-5-5") == PriceTable.table["claude-sonnet-5-5"])
    // Close is not the same: an unlisted version is not priced as its neighbour.
    #expect(PriceTable.price(for: "claude-opus-5-6") == nil)
    #expect(PriceTable.price(for: "claude-opus-5-5-fast") == nil)
    #expect(PriceTable.price(for: "gpt-6.1-terra") == nil)
    #expect(PriceTable.price(for: "unknown") == nil)
    #expect(PriceTable.price(for: "") == nil)
}

// MARK: De-duplication

@Test func repeatsOfOneRequestCountOnce() {
    var ledger = AgentUsageLedger()
    let now = at(12)
    // Logged once per content block: same key, same numbers.
    for _ in 0..<4 { ledger.add(event(at(10), key: "m1|r1", input: 100, output: 50), now: now) }
    let report = ledger.report(now: now, calendar: utc, agents: [.claude])
    #expect(report.agents[0].today.usage == TokenUsage(input: 100, output: 50))
}

@Test func aStreamedRequestKeepsTheLargestOfEachField() {
    var ledger = AgentUsageLedger()
    let now = at(12)
    ledger.add(event(at(10), key: "m1|r1", input: 100, output: 5), now: now)
    ledger.add(event(at(10, 0, 3), key: "m1|r1", input: 100, output: 700, write: 20), now: now)
    ledger.add(event(at(10, 0, 4), key: "m1|r1", input: 100, output: 300), now: now)   // an earlier, smaller copy arriving late
    let usage = ledger.report(now: now, calendar: utc, agents: [.claude]).agents[0].today.usage
    #expect(usage == TokenUsage(input: 100, output: 700, cacheWrite: 20))
}

@Test func aRepeatInAnotherFileOrLaterBucketStaysInTheFirstBucket() {
    var ledger = AgentUsageLedger()
    let now = at(12)
    ledger.add(event(at(9, 58), key: "k", output: 10), now: now)
    ledger.add(event(at(10, 2), key: "k", output: 10), now: now)    // a resumed session replaying it
    // One request, counted once, in the bucket of its first record.
    #expect(ledger.report(now: now, calendar: utc, agents: [.claude]).agents[0].today.usage.output == 10)
    #expect(ledger.bucketCount == 1)
}

@Test func theSameKeyOnDifferentAgentsIsNotAClash() {
    var ledger = AgentUsageLedger()
    let now = at(12)
    ledger.add(event(at(10), agent: .claude, key: "same", output: 10), now: now)
    ledger.add(event(at(10), agent: .codex, model: "gpt-x", key: "same", output: 7), now: now)
    let report = ledger.report(now: now, calendar: utc)
    #expect(report.report(for: .claude)?.today.usage.output == 10)
    #expect(report.report(for: .codex)?.today.usage.output == 7)
}

@Test func requestsWithNoKeyAreAllCounted() {
    var ledger = AgentUsageLedger()
    let now = at(12)
    ledger.add(event(at(10), output: 1), now: now)
    ledger.add(event(at(10), output: 1), now: now)
    #expect(ledger.report(now: now, calendar: utc, agents: [.claude]).agents[0].today.usage.output == 2)
}

// MARK: Periods

@Test func todayRunsFromLocalMidnight() {
    var ledger = AgentUsageLedger()
    let zone = calendar("America/Los_Angeles")   // UTC-8 in November: local midnight is 08:00Z
    let now = at(20)                              // 12:00 local
    ledger.add(event(at(7, 59, 59), output: 1), now: now)   // 23:59:59 the day before, local
    ledger.add(event(at(8, 0, 0), output: 10), now: now)    // local midnight
    ledger.add(event(at(19, 0, 0), output: 100), now: now)
    let agent = ledger.report(now: now, calendar: zone, agents: [.claude]).agents[0]
    #expect(agent.today.usage.output == 110)
    #expect(agent.week.usage.output == 111)
}

@Test func aHalfHourZonesMidnightIsOnABucketEdge() {
    var ledger = AgentUsageLedger()
    let zone = calendar("Asia/Kolkata")   // UTC+5:30: midnight is 18:30Z
    let now = at(23, 0)                    // 04:30 local on the 14th
    ledger.add(event(at(18, 29, 59), output: 1), now: now)
    ledger.add(event(at(18, 30, 0), output: 10), now: now)
    #expect(ledger.report(now: now, calendar: zone, agents: [.claude]).agents[0].today.usage.output == 10)
}

@Test func aDayWithAClockChangeIsItsRealLength() {
    var ledger = AgentUsageLedger()
    let zone = calendar("Australia/Sydney")   // clocks go forward at 02:00 on 4 Oct 2026: that day is 23 hours
    let now = utc.date(from: DateComponents(year: 2026, month: 10, day: 4, hour: 2, minute: 0))!   // 13:00 local
    ledger.add(event(utc.date(from: DateComponents(year: 2026, month: 10, day: 3, hour: 13, minute: 59))!, output: 1), now: now)
    ledger.add(event(utc.date(from: DateComponents(year: 2026, month: 10, day: 3, hour: 14, minute: 0))!, output: 10), now: now)   // local midnight
    #expect(ledger.report(now: now, calendar: zone, agents: [.claude]).agents[0].today.usage.output == 10)
}

@Test func theWeekIsTheSevenDaysUpToNow() {
    var ledger = AgentUsageLedger()
    let now = at(12)
    ledger.add(event(now.addingTimeInterval(-7 * 86_400 - 600), output: 1), now: now)   // just outside
    ledger.add(event(now.addingTimeInterval(-7 * 86_400 + 600), output: 10), now: now)  // just inside
    ledger.add(event(now.addingTimeInterval(-3600), output: 100), now: now)
    let agent = ledger.report(now: now, calendar: utc, agents: [.claude]).agents[0]
    #expect(agent.week.usage.output == 110)
}

@Test func eventsFromTheFutureStillCountAsToday() {
    // A clock that ran ahead when the log was written must not make usage vanish.
    var ledger = AgentUsageLedger()
    let now = at(12)
    ledger.add(event(at(12, 30), output: 5), now: now)
    #expect(ledger.report(now: now, calendar: utc, agents: [.claude]).agents[0].today.usage.output == 5)
}

@Test func eventsOlderThanTheRetentionAreDroppedAndPruned() {
    var ledger = AgentUsageLedger()
    let now = at(12)
    ledger.add(event(now.addingTimeInterval(-9 * 86_400), key: "old", output: 1), now: now)
    #expect(ledger.bucketCount == 0)
    ledger.add(event(now.addingTimeInterval(-7.5 * 86_400), key: "aging", output: 1), now: now)
    #expect(ledger.bucketCount == 1)
    ledger.prune(now: now.addingTimeInterval(2 * 86_400))
    #expect(ledger.bucketCount == 0)
}

// MARK: The 5-hour window

private func indices(_ times: [Date]) -> [Int] { times.map { AgentUsageLedger.index(of: $0) } }

@Test func theWindowStartsAtTheFirstActivityRoundedDownToTheHour() throws {
    let window = try #require(AgentUsageLedger.estimatedWindow(activeIndices: indices([at(1, 20), at(3, 10)]), now: at(4)))
    #expect(window.start == at(1))
    #expect(window.end == at(6))
    #expect(window.source == .estimated)
}

@Test func activityAfterTheWindowEndedStartsANewOne() throws {
    let active = indices([at(0, 30), at(2, 0), at(5, 40)])   // the first window ends 05:00, so 05:40 opens another
    let window = try #require(AgentUsageLedger.estimatedWindow(activeIndices: active, now: at(6)))
    #expect(window.start == at(5))
    #expect(window.end == at(10))
}

@Test func noWindowIsOpenOnceItHasEnded() {
    #expect(AgentUsageLedger.estimatedWindow(activeIndices: indices([at(1, 20)]), now: at(6, 0)) == nil)   // exactly the end
    #expect(AgentUsageLedger.estimatedWindow(activeIndices: indices([at(1, 20)]), now: at(5, 59, 59)) != nil)
    #expect(AgentUsageLedger.estimatedWindow(activeIndices: [], now: at(6)) == nil)
}

@Test func theWindowChainDoesNotDependOnWhereTheHistoryStarts() throws {
    // Steady activity every 2 hours: windows 00-05, 06-11, 12-17 … The answer for 13:00 is 12-17
    // whether the history begins at 00:00 or at 08:00 after a long gap… as long as it includes a gap.
    let long = indices([at(0), at(2), at(4), at(6), at(8), at(10), at(12)])
    let window = try #require(AgentUsageLedger.estimatedWindow(activeIndices: long, now: at(13)))
    #expect(window.start == at(12))
    let short = indices([at(12)])
    #expect(try #require(AgentUsageLedger.estimatedWindow(activeIndices: short, now: at(13))).start == at(12))
}

@Test func theWindowSumsOnlyItsOwnSpan() throws {
    var ledger = AgentUsageLedger()
    let now = at(7, 30)
    ledger.add(event(at(1, 10), output: 1_000), now: now)    // an earlier window (01:00-06:00)
    ledger.add(event(at(6, 20), output: 10), now: now)       // opens 06:00-11:00
    ledger.add(event(at(7, 0), output: 5), now: now)
    let agent = ledger.report(now: now, calendar: utc, agents: [.claude]).agents[0]
    #expect(agent.windowSpan?.start == at(6))
    #expect(agent.window?.usage.output == 15)
    #expect(agent.today.usage.output == 1_015)
}

@Test func anIdleAgentHasNoWindow() {
    var ledger = AgentUsageLedger()
    let now = at(20)
    ledger.add(event(at(8, 0), output: 1), now: now)
    let agent = ledger.report(now: now, calendar: utc, agents: [.claude]).agents[0]
    #expect(agent.window == nil)
    #expect(agent.windowSpan == nil)
    #expect(agent.today.usage.output == 1)
}

@Test func aReportedCodexWindowOverridesTheEstimate() throws {
    var ledger = AgentUsageLedger()
    let now = at(11, 0)
    // Limit resets at 14:20; so the window began 09:20.
    let reset = at(14, 20)
    ledger.record(limits: RateLimitSnapshot(
        observedAt: at(10, 50), primary: RateLimitWindow(usedPercent: 62, windowMinutes: 300, resetsAt: reset), secondary: nil), for: .codex)
    ledger.add(event(at(9, 0), agent: .codex, model: "gpt-x", output: 1_000), now: now)     // before the window began
    ledger.add(event(at(9, 30), agent: .codex, model: "gpt-x", output: 10), now: now)
    ledger.add(event(at(10, 45), agent: .codex, model: "gpt-x", output: 5), now: now)
    let agent = ledger.report(now: now, calendar: utc, agents: [.codex]).agents[0]
    let span = try #require(agent.windowSpan)
    #expect(span.source == .reported)
    #expect(span.start == at(9, 20))
    #expect(span.end == reset)
    #expect(agent.window?.usage.output == 15)
}

@Test func aResetLimitFallsBackToTheEstimateAndIsMarkedReset() throws {
    var ledger = AgentUsageLedger()
    let now = at(16, 0)
    ledger.record(limits: RateLimitSnapshot(
        observedAt: at(10, 50), primary: RateLimitWindow(usedPercent: 99, windowMinutes: 300, resetsAt: at(14, 20)),
        secondary: RateLimitWindow(usedPercent: 19, windowMinutes: 10_080, resetsAt: at(23, 0, 0, day: 18))), for: .codex)
    ledger.add(event(at(15, 30), agent: .codex, model: "gpt-x", output: 5), now: now)
    let agent = ledger.report(now: now, calendar: utc, agents: [.codex]).agents[0]
    #expect(agent.limits.map(\.isReset) == [true, false])
    #expect(agent.liveLimit?.window.windowMinutes == 10_080)   // the 5-hour reading has ended and is not shown as current
    #expect(agent.windowSpan?.source == .estimated)
    #expect(agent.windowSpan?.start == at(15))
}

@Test func theNewestLimitReadingWins() {
    var ledger = AgentUsageLedger()
    let window = { (used: Double) in RateLimitWindow(usedPercent: used, windowMinutes: 300, resetsAt: at(20)) }
    ledger.record(limits: RateLimitSnapshot(observedAt: at(10), primary: window(40), secondary: nil), for: .codex)
    ledger.record(limits: RateLimitSnapshot(observedAt: at(9), primary: window(10), secondary: nil), for: .codex)   // older: ignored
    ledger.record(limits: RateLimitSnapshot(observedAt: at(11), primary: window(70), secondary: nil), for: .codex)
    let agent = ledger.report(now: at(12), calendar: utc, agents: [.codex]).agents[0]
    #expect(agent.limits.first?.window.usedPercent == 70)
    #expect(agent.hasData)   // a limit reading alone is something to show
}

@Test func percentIsClampedForDisplay() {
    let over = LimitReading(window: RateLimitWindow(usedPercent: 130, windowMinutes: 300, resetsAt: .distantFuture), isReset: false)
    let under = LimitReading(window: RateLimitWindow(usedPercent: -4, windowMinutes: 300, resetsAt: .distantFuture), isReset: false)
    #expect(over.percent == 100)
    #expect(under.percent == 0)
}

// MARK: Models and cost

@Test func theReportBreaksUsageDownByModelAndPricesIt() throws {
    var ledger = AgentUsageLedger()
    let now = at(12)
    ledger.add(event(at(10), model: "claude-opus-5-5", input: 1_000_000, output: 100_000), now: now)       // $4 + $2
    ledger.add(event(at(10, 30), model: "claude-sonnet-5-5", output: 1_000_000), now: now)                 // $10
    ledger.add(event(at(1), model: "claude-opus-5-5", output: 100_000), now: now.addingTimeInterval(0))    // earlier today: $2
    let agent = ledger.report(now: now, calendar: utc, agents: [.claude]).agents[0]
    #expect(agent.models.map(\.model) == ["claude-opus-5-5", "claude-sonnet-5-5"])   // biggest first: 1.2M tokens, then 1M
    let opus = try #require(agent.models.first { $0.model == "claude-opus-5-5" })
    #expect(abs(try #require(opus.week.cost) - 8) < 1e-9)
    #expect(abs(try #require(agent.today.cost) - 18) < 1e-9)
    #expect(agent.today.unpricedTokens == 0)
    // The window (opened at 10:00 by the 10:00 request) holds the first two but not the 01:00 one.
    #expect(abs(try #require(agent.window?.cost) - 16) < 1e-9)
}

@Test func anUnpricedModelCountsAsTokensOnly() throws {
    var ledger = AgentUsageLedger()
    let now = at(12)
    ledger.add(event(at(10), model: "claude-opus-5-5", output: 1_000_000), now: now)    // $20
    ledger.add(event(at(10), model: "claude-future-9", input: 300, output: 700, read: 5_000), now: now)
    let agent = ledger.report(now: now, calendar: utc, agents: [.claude]).agents[0]
    #expect(abs(try #require(agent.today.cost) - 20) < 1e-9)       // the unknown model adds nothing
    #expect(agent.today.unpricedTokens == 1_000)                    // its fresh tokens, cache reads aside
    #expect(agent.today.usage.output == 1_000_700)                  // but its tokens are all counted
    let unknown = try #require(agent.models.first { $0.model == "claude-future-9" })
    #expect(unknown.week.cost == nil)
}

@Test func anAgentWithOnlyUnpricedModelsHasNoDollarFigure() {
    var ledger = AgentUsageLedger()
    let now = at(12)
    ledger.add(event(at(10), agent: .codex, model: "gpt-6.1-terra", input: 100, output: 50), now: now)
    let agent = ledger.report(now: now, calendar: utc, agents: [.codex]).agents[0]
    #expect(agent.today.cost == nil)
    #expect(AgentUsageText.estimate(agent.today) == nil)
}

@Test func anAgentWithNoUsageHasNoData() {
    let ledger = AgentUsageLedger()
    let report = ledger.report(now: at(12), calendar: utc)
    #expect(report.withData.isEmpty)
    #expect(report.agents.count == 2)
}

@Test func removeAllForgetsEverything() {
    var ledger = AgentUsageLedger()
    ledger.add(event(at(10), key: "k", output: 1), now: at(12))
    ledger.record(limits: RateLimitSnapshot(observedAt: at(10), primary: nil, secondary: nil), for: .codex)
    ledger.removeAll()
    #expect(ledger.isEmpty)
    // And the key is forgotten too: the same request counts again from scratch.
    ledger.add(event(at(10), key: "k", output: 1), now: at(12))
    #expect(ledger.report(now: at(12), calendar: utc, agents: [.claude]).agents[0].today.usage.output == 1)
}

// MARK: Words

@Test func tokenCountsAreShort() {
    #expect(AgentUsageText.tokens(0) == "0")
    #expect(AgentUsageText.tokens(842) == "842")
    #expect(AgentUsageText.tokens(999) == "999")
    #expect(AgentUsageText.tokens(1_000) == "1k")
    #expect(AgentUsageText.tokens(1_234) == "1.2k")
    #expect(AgentUsageText.tokens(9_960) == "10k")
    #expect(AgentUsageText.tokens(12_345) == "12k")
    #expect(AgentUsageText.tokens(999_499) == "999k")
    #expect(AgentUsageText.tokens(999_950) == "1M")          // rounds up into the next unit, never "1000k"
    #expect(AgentUsageText.tokens(1_200_000) == "1.2M")
    #expect(AgentUsageText.tokens(63_113_564) == "63M")
    #expect(AgentUsageText.tokens(3_400_000_000) == "3.4B")
    #expect(AgentUsageText.tokens(-5) == "0")
}

@Test func dollarsAreReadable() {
    #expect(AgentUsageText.dollars(0) == "<$0.01")
    #expect(AgentUsageText.dollars(0.004) == "<$0.01")
    #expect(AgentUsageText.dollars(0.01) == "$0.01")
    #expect(AgentUsageText.dollars(4.1) == "$4.10")
    #expect(AgentUsageText.dollars(99.994) == "$99.99")
    #expect(AgentUsageText.dollars(128.4) == "$128")
    #expect(AgentUsageText.dollars(1_234.5) == "$1,235")
    #expect(AgentUsageText.dollars(1_234_567) == "$1,234,567")
}

private func clock(_ date: Date) -> String {
    let c = utc.dateComponents([.hour, .minute], from: date)
    return String(format: "%02d:%02d", c.hour!, c.minute!)
}

@Test func theMenuRowNamesTokensAndEstimate() {
    var ledger = AgentUsageLedger()
    let now = at(12)
    ledger.add(event(at(10), input: 1_000_000, output: 200_000), now: now)
    let report = ledger.report(now: now, calendar: utc, agents: [.claude]).agents[0]
    #expect(AgentUsageText.menuTitle(report, time: clock) == "Claude · 1.2M tokens today · ≈ $8.00")
}

@Test func theMenuRowMarksPartlyPricedEstimates() {
    var ledger = AgentUsageLedger()
    let now = at(12)
    ledger.add(event(at(10), model: "claude-opus-5-5", output: 100_000), now: now)
    ledger.add(event(at(10), model: "claude-future-9", output: 100_000), now: now)
    let report = ledger.report(now: now, calendar: utc, agents: [.claude]).agents[0]
    #expect(AgentUsageText.menuTitle(report, time: clock) == "Claude · 200k tokens today · ≈ $2.00+")
}

@Test func theCodexRowLeadsWithItsLimitWhileOneIsLive() {
    var ledger = AgentUsageLedger()
    let now = at(12)
    ledger.add(event(at(11), agent: .codex, model: "gpt-x", input: 5_000, output: 100), now: now)
    ledger.record(limits: RateLimitSnapshot(
        observedAt: at(11, 30), primary: RateLimitWindow(usedPercent: 61.6, windowMinutes: 300, resetsAt: at(15, 40)),
        secondary: RateLimitWindow(usedPercent: 19, windowMinutes: 10_080, resetsAt: at(23, 0, 0, day: 18))), for: .codex)
    let report = ledger.report(now: now, calendar: utc, agents: [.codex]).agents[0]
    #expect(AgentUsageText.menuTitle(report, time: clock) == "Codex · 62% of 5-hour limit · resets 15:40")
}

@Test func theCodexRowFallsBackToTokensOnceItsLimitsHaveReset() {
    var ledger = AgentUsageLedger()
    let now = at(16)
    ledger.add(event(at(15, 30), agent: .codex, model: "gpt-x", input: 5_000, output: 100), now: now)
    ledger.record(limits: RateLimitSnapshot(
        observedAt: at(11, 30), primary: RateLimitWindow(usedPercent: 99, windowMinutes: 300, resetsAt: at(15, 40)), secondary: nil), for: .codex)
    let report = ledger.report(now: now, calendar: utc, agents: [.codex]).agents[0]
    #expect(AgentUsageText.menuTitle(report, time: clock) == "Codex · 5.1k tokens today")
}

@Test func anAgentWithNothingHasNoRow() {
    let report = AgentUsageLedger().report(now: at(12), calendar: utc, agents: [.claude]).agents[0]
    #expect(AgentUsageText.menuTitle(report, time: clock) == nil)
    #expect(AgentUsageText.glance(report, time: clock) == nil)
}

@Test func theMenuAlwaysHasARowForAToyThatIsOn() {
    let everyone = AgentUsageSettings()
    // Before the first read.
    #expect(AgentUsageText.menuPlaceholder(nil, settings: everyone) == "Agent Usage · reading logs…")
    // Read, and there is nothing: one quiet row instead of no row at all.
    let empty = AgentUsageLedger().report(now: at(12), calendar: utc, agents: AgentKind.allCases)
    #expect(empty.agents.allSatisfy { AgentUsageText.menuTitle($0, time: clock) == nil })
    #expect(AgentUsageText.menuPlaceholder(empty, settings: everyone) == "Agent Usage · nothing in the last 7 days")
    // Every agent switched off in Settings says that instead.
    #expect(AgentUsageText.menuPlaceholder(empty, settings: AgentUsageSettings(shown: []))
            == "Agent Usage · no agents switched on")
    // As soon as one shown agent has a row, no placeholder.
    var ledger = AgentUsageLedger()
    ledger.add(event(at(10), input: 1_000, output: 200), now: at(12))
    let used = ledger.report(now: at(12), calendar: utc, agents: AgentKind.allCases)
    #expect(AgentUsageText.menuPlaceholder(used, settings: everyone) == nil)
    // ...unless the only agent with data is one Settings has since hidden.
    #expect(AgentUsageText.menuPlaceholder(used, settings: AgentUsageSettings(shown: [.codex]))
            == "Agent Usage · nothing in the last 7 days")
}

@Test func theDetailSubmenuListsPeriodsKindsModelsAndLimits() {
    var ledger = AgentUsageLedger()
    let now = at(12)
    ledger.add(event(at(10), model: "claude-opus-5-5", input: 1_000, output: 2_000, write: 3_000, read: 4_000), now: now)
    let report = ledger.report(now: now, calendar: utc, agents: [.claude]).agents[0]
    let rows = AgentUsageText.details(report, now: now, time: clock)
    let text = rows.compactMap { row -> String? in
        switch row { case .info(let t), .heading(let t): return t; case .separator: return nil }
    }
    #expect(text.contains { $0.hasPrefix("Today: 6k tokens") })
    #expect(text.contains { $0.hasPrefix("5-hour window: 6k tokens") && $0.contains("ends about 15:00") })
    #expect(text.contains("Cache reads: 4k (not in the token counts above)"))
    #expect(text.contains { $0.hasPrefix("claude-opus-5-5: 6k tokens · ≈ $") })
    #expect(rows.contains(.separator))
}

@Test func theGlanceIsShortAndCarriesTheLevel() throws {
    var ledger = AgentUsageLedger()
    let now = at(12)
    ledger.add(event(at(11), agent: .codex, model: "gpt-x", input: 1_200_000), now: now)
    ledger.record(limits: RateLimitSnapshot(
        observedAt: at(11, 30), primary: RateLimitWindow(usedPercent: 25, windowMinutes: 300, resetsAt: at(15, 40)), secondary: nil), for: .codex)
    let report = ledger.report(now: now, calendar: utc, agents: [.codex]).agents[0]
    let glance = try #require(AgentUsageText.glance(report, time: clock))
    #expect(glance.name == "Codex")
    #expect(glance.short == "1.2M today")
    #expect(glance.level == 0.25)
    #expect(glance.levelCaption == "5-hour limit")
    #expect(glance.resetText == "resets 15:40")
    #expect(glance.long == "25% of 5-hour limit · resets 15:40")
}

@Test func aGlanceWithoutALimitHasNoLevel() throws {
    var ledger = AgentUsageLedger()
    let now = at(12)
    ledger.add(event(at(11), output: 500_000), now: now)
    let report = ledger.report(now: now, calendar: utc, agents: [.claude]).agents[0]
    let glance = try #require(AgentUsageText.glance(report, time: clock))
    #expect(glance.level == nil)
    #expect(glance.levelCaption == nil)
    #expect(glance.estimate == "≈ $10.00")
    #expect(glance.long == "500k tokens today · ≈ $10.00")
}

// MARK: Settings

@Test func settingsDefaultToEveryAgentShownAndPersist() {
    let store = InMemoryStore()
    let settings = AgentUsageSettingsStore(store: store)
    #expect(settings.load().agents == [.claude, .codex])
    var changed = settings.load()
    changed.set(.codex, shown: false)
    settings.save(changed)
    #expect(AgentUsageSettingsStore(store: store).load().agents == [.claude])
    #expect(store.bools["agent-usage.shows.codex"] == false)
    changed.set(.codex, shown: true)
    changed.set(.claude, shown: false)
    settings.save(changed)
    #expect(settings.load().agents == [.codex])
}

@Test func aQuietPeriodHasNoEstimateEvenWhenItsModelIsPriced() {
    // A priced model used earlier in the week reports a zero cost for a day it did nothing; the
    // row must not say "≈ <$0.01" next to "0 tokens".
    let quiet = PeriodUsage(usage: .zero, cost: 0, unpricedTokens: 0)
    #expect(AgentUsageText.estimate(quiet) == nil)
    let used = PeriodUsage(usage: TokenUsage(input: 10), cost: 0.001, unpricedTokens: 0)
    #expect(AgentUsageText.estimate(used) == "≈ <$0.01")
}
