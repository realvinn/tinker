import Foundation
import Testing
@testable import TinkerCore

private func snapshot(at: TimeInterval, cpu: Double? = nil, down: Double? = nil, up: Double? = nil) -> SystemSnapshot {
    var s = SystemSnapshot(at: at)
    if let cpu { s.cpu = CPULoad(total: cpu, user: cpu, system: 0, perCore: [], clusters: []) }
    if down != nil || up != nil { s.network = NetworkRate(downBytesPerSecond: down ?? 0, upBytesPerSecond: up ?? 0) }
    return s
}

@Test func historyKeepsTheLastWindowOfTime() {
    var history = SystemHistory(window: 30)
    for t in stride(from: 0, through: 100, by: 5) { history.append(snapshot(at: TimeInterval(t), cpu: 0.1)) }
    #expect(history.samples.first?.at == 70)
    #expect(history.samples.last?.at == 100)
}

@Test func aFastMinuteDoesNotPushOutTheSlowHistory() {
    var history = SystemHistory(window: 300)
    for t in stride(from: 0, through: 240, by: 5) { history.append(snapshot(at: TimeInterval(t), cpu: 0.1)) }
    for t in 241...300 { history.append(snapshot(at: TimeInterval(t), cpu: 0.5)) }   // the panel at 1 s
    #expect(history.samples.first?.at == 0)
    #expect(history.recent(60).count == 61)
}

@Test func historyIgnoresARepeatedOrOlderSnapshot() {
    var history = SystemHistory()
    history.append(snapshot(at: 10, cpu: 0.2))
    history.append(snapshot(at: 10, cpu: 0.9))   // two subscribers handed the same pass
    history.append(snapshot(at: 9, cpu: 0.9))
    history.append(SystemSnapshot(at: 11))         // nothing graphed in it
    #expect(history.samples.count == 1)
    #expect(history.samples[0].cpu == 0.2)
}

@Test func historyStartsAfreshAfterALongGap() {
    var history = SystemHistory()
    history.append(snapshot(at: 100, cpu: 0.2))
    history.dropStale(now: 100 + SystemHistory.staleAfter)
    #expect(history.samples.count == 1)   // exactly the limit: kept
    history.dropStale(now: 101 + SystemHistory.staleAfter)
    #expect(history.samples.isEmpty)
    history.append(snapshot(at: 200, cpu: 0.2))
    history.append(snapshot(at: 201 + SystemHistory.staleAfter, cpu: 0.3))   // the Mac slept in between
    #expect(history.samples.count == 1)
}

@Test func networkPeakSharesOneScaleWithAFloor() {
    var history = SystemHistory()
    history.append(snapshot(at: 1, down: 10, up: 20))
    #expect(SystemHistory.networkPeak(history.samples) == 64 * 1024)
    history.append(snapshot(at: 2, down: 5_000_000, up: 100))
    history.append(snapshot(at: 3, down: 100, up: 7_000_000))
    #expect(SystemHistory.networkPeak(history.samples) == 7_000_000)
}

@Test func aStatusTitleSplitsIntoTextAndButton() {
    #expect(PanelText.status("Microphones muted — click to unmute") == ("Microphones muted", "Unmute"))
    #expect(PanelText.status("Auto Clicker running — click to stop") == ("Auto Clicker running", "Stop"))
    #expect(PanelText.status("Dictating — click to finish") == ("Dictating", "Finish"))
    #expect(PanelText.status("Awake until 15:40") == ("Awake until 15:40", "Stop"))
    #expect(PanelText.status("Paused — click to ") == ("Paused", "Stop"))
}

@Test func percentIsRoundedAndClamped() {
    #expect(PanelText.percent(0.624) == "62%")
    #expect(PanelText.percent(1.4) == "100%")
    #expect(PanelText.percent(-1) == "0%")
}

@Test func theSpeakerSymbolFollowsTheLevel() {
    #expect(PanelText.volumeSymbol(level: 0.8, muted: true) == "speaker.slash.fill")
    #expect(PanelText.volumeSymbol(level: 0, muted: false) == "speaker.fill")
    #expect(PanelText.volumeSymbol(level: 0.01, muted: false) == "speaker.wave.1.fill")
    #expect(PanelText.volumeSymbol(level: 0.33, muted: false) == "speaker.wave.1.fill")
    #expect(PanelText.volumeSymbol(level: 0.34, muted: false) == "speaker.wave.2.fill")
    #expect(PanelText.volumeSymbol(level: 0.66, muted: false) == "speaker.wave.2.fill")
    #expect(PanelText.volumeSymbol(level: 0.67, muted: false) == "speaker.wave.3.fill")
    #expect(PanelText.volumeSymbol(level: 1, muted: false) == "speaker.wave.3.fill")
}

@Test func theVolumeReadsAsAPercentMutedOrNothing() {
    #expect(PanelText.volumeText(level: 0.38, muted: false) == "38%")
    #expect(PanelText.volumeText(level: 0.38, muted: true) == "Muted")
    #expect(PanelText.volumeText(level: 0, muted: false) == "0%")
    // An output with no volume of its own (some HDMI and DisplayPort ones) has nothing to read.
    #expect(PanelText.volumeText(level: nil, muted: false) == "—")
    #expect(PanelText.volumeText(level: nil, muted: true) == "—")
}

// MARK: Seven days of agent usage

private var utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()

private func day(_ day: Int, _ hour: Int) -> Date {
    utc.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour))!
}

@Test func theReportCarriesSevenCalendarDaysOldestFirst() {
    var ledger = AgentUsageLedger()
    let now = day(13, 12)
    ledger.add(UsageEvent(agent: .claude, model: "claude-opus-5-5", time: day(13, 1),
                          usage: TokenUsage(input: 1_000_000), key: nil), now: now)
    ledger.add(UsageEvent(agent: .claude, model: "claude-opus-5-5", time: day(12, 23),
                          usage: TokenUsage(output: 1_000_000), key: nil), now: now)
    ledger.add(UsageEvent(agent: .claude, model: "claude-opus-5-5", time: day(6, 23),
                          usage: TokenUsage(input: 5), key: nil), now: now)          // before the seventh day back
    ledger.add(UsageEvent(agent: .claude, model: "mystery-model", time: day(7, 0),
                          usage: TokenUsage(input: 7), key: nil), now: now)
    let days = ledger.report(now: now, calendar: utc, agents: [.claude]).agents[0].days
    #expect(days.count == 7)
    #expect(days.first?.start == day(7, 0))   // today and the six days before it
    #expect(days.last?.start == day(13, 0))
    #expect(days[6].period.usage == TokenUsage(input: 1_000_000))
    #expect(days[6].period.cost == 4)
    #expect(days[5].period.usage == TokenUsage(output: 1_000_000))
    #expect(days[0].period.usage == TokenUsage(input: 7))
    #expect(days[0].period.cost == nil)
    #expect(days[0].period.unpricedTokens == 7)
    #expect(days[1].period.usage.isEmpty)
}
