import Foundation
import Testing
@testable import TinkerCore

// Every fixture here is synthetic: invented ids, invented numbers, no text from any real session.

func jsonLine(_ object: [String: Any]) -> Data {
    try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
}

func claudeRecord(id: String? = "msg_a", request: String? = "req_a", model: String? = "claude-opus-5-5",
                  time: String? = "2026-11-13T10:00:00.250Z", type: String = "assistant",
                  input: Int = 10, output: Int = 20, write: Int = 30, read: Int = 40, write1h: Int? = nil) -> Data {
    var usage: [String: Any] = ["input_tokens": input, "output_tokens": output,
                                "cache_creation_input_tokens": write, "cache_read_input_tokens": read]
    if let write1h { usage["cache_creation"] = ["ephemeral_1h_input_tokens": write1h, "ephemeral_5m_input_tokens": write - write1h] }
    var message: [String: Any] = ["usage": usage, "role": "assistant", "content": [["type": "text", "text": "synthetic"]]]
    if let id { message["id"] = id }
    if let model { message["model"] = model }
    var object: [String: Any] = ["type": type, "message": message, "uuid": "u-1"]
    if let request { object["requestId"] = request }
    if let time { object["timestamp"] = time }
    return jsonLine(object)
}

// MARK: Timestamps

@Test func logTimeParsesTheLogsFormat() {
    // 2026-11-13T00:00:00Z is 1_794_528_000 (20_770 days after the epoch).
    #expect(LogTime.parse("2026-11-13T00:00:00Z")?.timeIntervalSince1970 == 1_794_528_000)
    #expect(LogTime.parse("2026-11-13T00:00:01.500Z")?.timeIntervalSince1970 == 1_794_528_001.5)
    #expect(LogTime.parse("1970-01-01T00:00:00.000Z")?.timeIntervalSince1970 == 0)
    // Leap day, and the day after it.
    #expect(LogTime.parse("2028-02-29T12:00:00Z")?.timeIntervalSince1970 == 1_835_438_400)
    #expect(LogTime.parse("2028-03-01T00:00:00Z")?.timeIntervalSince1970 == 1_835_481_600)
}

@Test func logTimeFallsBackForOffsetsAndRejectsJunk() {
    #expect(LogTime.parse("2026-11-13T02:00:00+02:00")?.timeIntervalSince1970 == 1_794_528_000)
    #expect(LogTime.parse("2026-11-13 00:00:00") == nil)
    #expect(LogTime.parse("") == nil)
    #expect(LogTime.parse("not a time") == nil)
    #expect(LogTime.parse("2026-13-40T99:00:00Z") == nil)
    #expect(LogTime.parse("2026-11-13T00:00:00Zjunk") == nil)
}

// MARK: Claude lines

@Test func claudeLineYieldsItsUsage() throws {
    let event = try #require(ClaudeLogParser.parse(line: claudeRecord()))
    #expect(event.agent == .claude)
    #expect(event.model == "claude-opus-5-5")
    #expect(event.usage == TokenUsage(input: 10, output: 20, cacheWrite: 30, cacheRead: 40))
    #expect(event.key == "msg_a|req_a")
    #expect(event.time == LogTime.parse("2026-11-13T10:00:00.250Z"))
}

@Test func claudeLineSplitsOneHourCacheWrites() throws {
    let event = try #require(ClaudeLogParser.parse(line: claudeRecord(write: 100, write1h: 60)))
    #expect(event.usage.cacheWrite == 100)
    #expect(event.usage.cacheWrite1h == 60)
}

@Test func claudeLineWithoutTheTotalCacheWriteFieldSumsTheBreakdown() throws {
    let object: [String: Any] = [
        "type": "assistant", "timestamp": "2026-11-13T10:00:00Z",
        "message": ["id": "m", "model": "claude-sonnet-5", "usage": [
            "input_tokens": 1, "output_tokens": 2,
            "cache_creation": ["ephemeral_5m_input_tokens": 5, "ephemeral_1h_input_tokens": 7]]],
    ]
    let event = try #require(ClaudeLogParser.parse(line: jsonLine(object)))
    #expect(event.usage.cacheWrite == 12)
    #expect(event.usage.cacheWrite1h == 7)
}

@Test func claudeLineSkipsWhatIsNotUsage() {
    #expect(ClaudeLogParser.parse(line: claudeRecord(type: "user")) == nil)
    #expect(ClaudeLogParser.parse(line: claudeRecord(model: "<synthetic>")) == nil)
    #expect(ClaudeLogParser.parse(line: claudeRecord(model: nil)) == nil)
    #expect(ClaudeLogParser.parse(line: claudeRecord(model: "")) == nil)
    #expect(ClaudeLogParser.parse(line: claudeRecord(time: nil)) == nil)
    #expect(ClaudeLogParser.parse(line: claudeRecord(time: "yesterday")) == nil)
    #expect(ClaudeLogParser.parse(line: claudeRecord(input: 0, output: 0, write: 0, read: 0)) == nil)
}

@Test func claudeLineToleratesMissingAndOddFields() throws {
    // No ids at all: counted, but with no key to de-duplicate on.
    let anonymous = try #require(ClaudeLogParser.parse(line: claudeRecord(id: nil, request: nil)))
    #expect(anonymous.key == nil)
    // Only one id.
    #expect(try #require(ClaudeLogParser.parse(line: claudeRecord(id: "m", request: nil))).key == "m|")
    // Unknown extra fields, a missing cache field and a string where a number belongs.
    let odd: [String: Any] = [
        "type": "assistant", "timestamp": "2026-11-13T10:00:00Z", "future": ["a": [1, 2, 3]],
        "message": ["id": "m", "model": "claude-opus-5-5", "novel": true,
                    "usage": ["input_tokens": 5, "output_tokens": "many", "cache_read_input_tokens": 2.0, "new_counter": 9]],
    ]
    let event = try #require(ClaudeLogParser.parse(line: jsonLine(odd)))
    #expect(event.usage == TokenUsage(input: 5, output: 0, cacheWrite: 0, cacheRead: 2))
}

@Test func claudeLineRejectsBooleansNegativesAndHugeNumbers() throws {
    let object: [String: Any] = [
        "type": "assistant", "timestamp": "2026-11-13T10:00:00Z",
        "message": ["model": "claude-opus-5-5", "usage": [
            "input_tokens": true, "output_tokens": -5, "cache_read_input_tokens": 1e300, "cache_creation_input_tokens": 3]],
    ]
    let event = try #require(ClaudeLogParser.parse(line: jsonLine(object)))
    #expect(event.usage.input == 0)       // a boolean is not a count
    #expect(event.usage.output == 0)      // nor is a negative one
    #expect(event.usage.cacheRead < Int.max / 100)   // clamped, so a sum can never overflow
    #expect(event.usage.cacheWrite == 3)
}

@Test func malformedLinesAreSkippedNotFatal() {
    let bad: [Data] = [
        Data(), Data("{".utf8), Data("not json at all \"usage\" assistant".utf8),
        Data("{\"type\":\"assistant\",\"message\":{\"usage\":".utf8),      // cut off mid-line
        Data("[1,2,3]".utf8), Data("{\"type\":\"assistant\",\"usage\":\"assistant\"}".utf8),
        Data([0xFF, 0xFE, 0x00, 0x22]),
    ]
    for line in bad {
        #expect(ClaudeLogParser.parse(line: line) == nil)
        var state = CodexFileState()
        #expect(CodexLogParser.parse(line: line, state: &state) == CodexLineResult())
    }
}

// MARK: Codex lines

private func totals(_ input: Int, cached: Int = 0, output: Int, write: Int = 0) -> [String: Any] {
    ["input_tokens": input, "cached_input_tokens": cached, "cache_write_input_tokens": write,
     "output_tokens": output, "reasoning_output_tokens": 0, "total_tokens": input + output]
}

func codexTokenCount(time: String = "2026-11-13T10:00:00.000Z", total: [String: Any]?, last: [String: Any]? = nil,
                     limits: [String: Any]? = nil, infoNull: Bool = false) -> Data {
    var payload: [String: Any] = ["type": "token_count"]
    if infoNull {
        payload["info"] = NSNull()
    } else if let total {
        var info: [String: Any] = ["total_token_usage": total, "model_context_window": 258_400]
        if let last { info["last_token_usage"] = last }
        payload["info"] = info
    }
    if let limits { payload["rate_limits"] = limits }
    return jsonLine(["timestamp": time, "ordinal": 1, "type": "event_msg", "payload": payload])
}

func codexContext(model: String?, nestedModel: String? = nil) -> Data {
    var payload: [String: Any] = ["turn_id": "t1", "cwd": "/synthetic"]
    if let model { payload["model"] = model }
    if let nestedModel { payload["collaboration_mode"] = ["mode": "default", "settings": ["model": nestedModel]] }
    return jsonLine(["timestamp": "2026-11-13T09:59:00.000Z", "type": "turn_context", "payload": payload])
}

private func limits(id: String = "codex", used5h: Double = 62, reset5h: Double = 1_794_540_000,
                    used7d: Double = 19, reset7d: Double = 1_794_900_000) -> [String: Any] {
    ["limit_id": id,
     "primary": ["used_percent": used5h, "window_minutes": 300, "resets_at": reset5h],
     "secondary": ["used_percent": used7d, "window_minutes": 10_080, "resets_at": reset7d]]
}

@Test func codexUsageIsTheGrowthOfTheRunningTotal() throws {
    var state = CodexFileState()
    _ = CodexLogParser.parse(line: codexContext(model: "gpt-synth-1"), state: &state)
    #expect(state.model == "gpt-synth-1")

    // First reading: the log's own "last request" (here equal to the total).
    let first = CodexLogParser.parse(line: codexTokenCount(total: totals(1000, cached: 400, output: 50),
                                                           last: totals(1000, cached: 400, output: 50)), state: &state)
    let a = try #require(first.event)
    #expect(a.usage == TokenUsage(input: 600, output: 50, cacheWrite: 0, cacheRead: 400))   // input excludes the cached part
    #expect(a.model == "gpt-synth-1")
    #expect(a.key == nil)

    // The next request: the total grew by this much.
    let second = CodexLogParser.parse(line: codexTokenCount(total: totals(3000, cached: 1900, output: 120),
                                                            last: totals(2000, cached: 1500, output: 70)), state: &state)
    let b = try #require(second.event)
    #expect(b.usage == TokenUsage(input: 500, output: 70, cacheWrite: 0, cacheRead: 1500))
}

@Test func codexRepeatedTotalsCountOnce() {
    var state = CodexFileState()
    let line = codexTokenCount(total: totals(100, output: 10), last: totals(100, output: 10))
    #expect(CodexLogParser.parse(line: line, state: &state).event != nil)
    #expect(CodexLogParser.parse(line: line, state: &state).event == nil)   // logged again under another limit id
    #expect(CodexLogParser.parse(line: line, state: &state).event == nil)
}

@Test func codexTotalsThatRestartCountTheLatestRequest() throws {
    var state = CodexFileState()
    _ = CodexLogParser.parse(line: codexTokenCount(total: totals(5000, output: 500)), state: &state)
    // A total that went backwards (a new session in the same file, a compaction): the latest request alone.
    let after = CodexLogParser.parse(line: codexTokenCount(total: totals(300, output: 30), last: totals(300, output: 30)),
                                     state: &state)
    #expect(try #require(after.event).usage == TokenUsage(input: 300, output: 30))
    // And counting carries on from the new baseline.
    let next = CodexLogParser.parse(line: codexTokenCount(total: totals(700, output: 80)), state: &state)
    #expect(try #require(next.event).usage == TokenUsage(input: 400, output: 50))
}

@Test func codexFirstReadingOfAResumedSessionCountsOnlyTheLatestRequest() throws {
    var state = CodexFileState()
    let line = codexTokenCount(total: totals(900_000, cached: 800_000, output: 4000), last: totals(30_000, cached: 25_000, output: 200))
    let event = try #require(CodexLogParser.parse(line: line, state: &state).event)
    #expect(event.usage == TokenUsage(input: 5000, output: 200, cacheRead: 25_000))
}

@Test func codexModelFollowsTheLatestContextAndFallsBack() throws {
    var state = CodexFileState()
    let unnamed = try #require(CodexLogParser.parse(line: codexTokenCount(total: totals(10, output: 1)), state: &state).event)
    #expect(unnamed.model == "unknown")
    _ = CodexLogParser.parse(line: codexContext(model: nil, nestedModel: "gpt-nested"), state: &state)
    #expect(state.model == "gpt-nested")
    _ = CodexLogParser.parse(line: codexContext(model: "gpt-direct", nestedModel: "gpt-nested"), state: &state)
    #expect(state.model == "gpt-direct")
}

@Test func codexContextLineMentioningTokenCountStillSetsTheModel() {
    var state = CodexFileState()
    let object: [String: Any] = ["timestamp": "2026-11-13T09:59:00.000Z", "type": "turn_context",
                                 "payload": ["model": "gpt-x", "developer_instructions": "mentions token_count in passing"]]
    _ = CodexLogParser.parse(line: jsonLine(object), state: &state)
    #expect(state.model == "gpt-x")
}

@Test func codexRateLimitsAreReadFromTheCodexLimitOnly() throws {
    var state = CodexFileState()
    let line = codexTokenCount(total: totals(10, output: 1), limits: limits())
    let snapshot = try #require(CodexLogParser.parse(line: line, state: &state).limits)
    #expect(snapshot.primary == RateLimitWindow(usedPercent: 62, windowMinutes: 300, resetsAt: Date(timeIntervalSince1970: 1_794_540_000)))
    #expect(snapshot.secondary?.windowMinutes == 10_080)
    #expect(snapshot.secondary?.usedPercent == 19)
    #expect(snapshot.observedAt == LogTime.parse("2026-11-13T10:00:00.000Z"))

    // Another limit id, null windows, or garbage: nothing.
    #expect(CodexLogParser.parse(line: codexTokenCount(total: totals(20, output: 2), limits: limits(id: "premium")), state: &state).limits == nil)
    let nulls: [String: Any] = ["limit_id": "codex", "primary": NSNull(), "secondary": NSNull()]
    #expect(CodexLogParser.parse(line: codexTokenCount(total: totals(30, output: 3), limits: nulls), state: &state).limits == nil)
    let bad: [String: Any] = ["limit_id": "codex", "primary": ["used_percent": "lots", "window_minutes": 300, "resets_at": 1]]
    #expect(CodexLogParser.parse(line: codexTokenCount(total: totals(40, output: 4), limits: bad), state: &state).limits == nil)
}

@Test func codexLimitsAreReadEvenWhenThereIsNoUsageInfo() throws {
    var state = CodexFileState()
    let line = codexTokenCount(total: nil, limits: limits(), infoNull: true)
    let result = CodexLogParser.parse(line: line, state: &state)
    #expect(result.event == nil)
    #expect(result.limits?.primary?.usedPercent == 62)
}

@Test func codexCacheWritesAreSeparateFromFreshInput() throws {
    var state = CodexFileState()
    let line = codexTokenCount(total: totals(1000, cached: 300, output: 10, write: 200))
    let event = try #require(CodexLogParser.parse(line: line, state: &state).event)
    #expect(event.usage == TokenUsage(input: 500, output: 10, cacheWrite: 200, cacheRead: 300))
    #expect(event.usage.total == 1010)
}

@Test func rateLimitWindowLengthLabels() {
    func label(_ minutes: Int) -> String { RateLimitWindow(usedPercent: 0, windowMinutes: minutes, resetsAt: .distantFuture).lengthLabel }
    #expect(label(300) == "5-hour")
    #expect(label(10_080) == "7-day")
    #expect(label(1440) == "1-day")
    #expect(label(90) == "90-minute")
}

// MARK: Token usage

@Test func tokenUsageArithmetic() {
    let a = TokenUsage(input: 5, output: 6, cacheWrite: 7, cacheWrite1h: 3, cacheRead: 8)
    #expect(a.fresh == 18)
    #expect(a.total == 26)
    #expect((a + a).cacheWrite1h == 6)
    #expect((a - a).isEmpty)
    #expect((TokenUsage(input: 1) - TokenUsage(input: 9)).input == 0)   // never negative
    #expect(a.merged(with: TokenUsage(input: 9, output: 1)) == TokenUsage(input: 9, output: 6, cacheWrite: 7, cacheWrite1h: 3, cacheRead: 8))
    // The one-hour part can never exceed the whole.
    #expect(TokenUsage(cacheWrite: 5, cacheWrite1h: 50).cacheWrite1h == 5)
}
