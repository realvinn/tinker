import Foundation
import Testing
@testable import TinkerCore

// MARK: Lines across chunks

private func lines(of data: Data, chunk: Int) -> (lines: [String], consumed: UInt64, partial: String) {
    var assembler = LineAssembler()
    var out: [String] = []
    var start = 0
    while start < data.count {
        let end = min(start + chunk, data.count)
        assembler.feed(data.subdata(in: start..<end)) { out.append(String(decoding: $0, as: UTF8.self)) }
        start = end
    }
    return (out, assembler.consumed, String(decoding: assembler.partial, as: UTF8.self))
}

@Test func linesComeOutWholeWhateverTheChunkSize() {
    let text = "alpha\nbravo charlie\n\nδelta\nlast-without-newline"
    let data = Data(text.utf8)
    for chunk in [1, 2, 3, 5, 7, 11, 64, 4096] {
        let result = lines(of: data, chunk: chunk)
        #expect(result.lines == ["alpha", "bravo charlie", "δelta"], "chunk \(chunk)")   // the empty line is skipped
        #expect(result.consumed == UInt64("alpha\nbravo charlie\n\nδelta\n".utf8.count), "chunk \(chunk)")
        #expect(result.partial == "last-without-newline", "chunk \(chunk)")
    }
}

@Test func aFileEndingInANewlineLeavesNothingPending() {
    let result = lines(of: Data("one\ntwo\n".utf8), chunk: 3)
    #expect(result.lines == ["one", "two"])
    #expect(result.consumed == 8)
    #expect(result.partial.isEmpty)
}

@Test func anUnfinishedFinalLineIsNotConsumed() {
    var assembler = LineAssembler()
    var out: [String] = []
    assembler.feed(Data("{\"a\":1}\n{\"b\":".utf8)) { out.append(String(decoding: $0, as: UTF8.self)) }
    assembler.finish { out.append(String(decoding: $0, as: UTF8.self)) }   // not valid JSON yet
    #expect(out == ["{\"a\":1}"])
    #expect(assembler.consumed == 8)
}

@Test func aFinalLineThatIsWholeJSONCountsEvenWithoutANewline() {
    var assembler = LineAssembler()
    var out: [String] = []
    let text = "{\"a\":1}\n{\"b\":2}"
    assembler.feed(Data(text.utf8)) { out.append(String(decoding: $0, as: UTF8.self)) }
    assembler.finish { out.append(String(decoding: $0, as: UTF8.self)) }
    #expect(out == ["{\"a\":1}", "{\"b\":2}"])
    #expect(assembler.consumed == UInt64(text.utf8.count))
}

@Test func anOverlongLineIsSkippedWithoutBreakingTheOnesAround() {
    var assembler = LineAssembler()
    var out: [Int] = []
    let huge = Data(repeating: 0x61, count: LineAssembler.maxLineBytes + 10)
    assembler.feed(Data("before\n".utf8)) { out.append($0.count) }
    assembler.feed(huge) { out.append($0.count) }                       // no newline yet: held, then given up on
    assembler.feed(Data("\nafter\n".utf8)) { out.append($0.count) }
    #expect(out == [6, 5])
    #expect(assembler.consumed == UInt64(7 + huge.count + 1 + 6))
}

// MARK: Plans

private func stamp(size: UInt64 = 100, modified: TimeInterval = 1000, identity: UInt64 = 7) -> FileStamp {
    FileStamp(size: size, modified: modified, identity: identity)
}

@Test func fileTrackingPlans() {
    // Never seen.
    #expect(FileTracking.plan(cursor: nil, now: stamp()) == .readAll)
    let cursor = FileCursor(stamp: stamp(size: 100, modified: 1000), offset: 100)
    // Nothing changed.
    #expect(FileTracking.plan(cursor: cursor, now: stamp(size: 100, modified: 1000)) == .unchanged)
    // Grown.
    #expect(FileTracking.plan(cursor: cursor, now: stamp(size: 180, modified: 1001)) == .read(from: 100))
    // Touched, same size: nothing to read.
    #expect(FileTracking.plan(cursor: cursor, now: stamp(size: 100, modified: 2000)) == .unchanged)
    // Shrunk, or replaced by a different file.
    #expect(FileTracking.plan(cursor: cursor, now: stamp(size: 40, modified: 1001)) == .restart)
    #expect(FileTracking.plan(cursor: cursor, now: stamp(size: 100, modified: 1001, identity: 8)) == .restart)
    #expect(FileTracking.plan(cursor: cursor, now: stamp(size: 500, modified: 1001, identity: 8)) == .restart)
}

@Test func aFileWithAnUnfinishedLastLineIsReadFromTheLineStartWhenItGrows() {
    // 100 bytes seen, but only 80 consumed: the last 20 are a line still being written.
    let cursor = FileCursor(stamp: stamp(size: 100, modified: 1000), offset: 80)
    #expect(FileTracking.plan(cursor: cursor, now: stamp(size: 100, modified: 1000)) == .unchanged)   // nothing new yet
    #expect(FileTracking.plan(cursor: cursor, now: stamp(size: 130, modified: 1001)) == .read(from: 80))
    // Rewritten in place to something smaller than what was seen, though not smaller than the offset.
    #expect(FileTracking.plan(cursor: cursor, now: stamp(size: 90, modified: 1001)) == .restart)
}

// MARK: The engine, on real files

/// A scratch folder pair standing in for ~/.claude/projects and ~/.codex/sessions.
private final class Scratch {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("tinker-agent-usage-\(UUID().uuidString)")
    var claude: URL { root.appendingPathComponent("claude/project-a") }
    var codex: URL { root.appendingPathComponent("codex/2026/11/13") }
    var locations: AgentLogLocations {
        AgentLogLocations(claudeProjects: root.appendingPathComponent("claude"), codexSessions: root.appendingPathComponent("codex"))
    }

    init() {
        try! FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        try! FileManager.default.createDirectory(at: codex, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func write(_ name: String, in folder: URL, _ lines: [Data], newline: Bool = true) {
        var data = Data()
        for line in lines { data.append(line); data.append(0x0A) }
        if !newline { data.removeLast() }
        try! data.write(to: folder.appendingPathComponent(name))
    }

    func append(_ name: String, in folder: URL, _ data: Data) {
        let handle = try! FileHandle(forWritingTo: folder.appendingPathComponent(name))
        try! handle.seekToEnd()
        try! handle.write(contentsOf: data)
        try! handle.close()
    }
}

private let engineCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()

/// An ISO timestamp this long before `now`, so a test's data is always inside the windows.
private func ago(_ seconds: TimeInterval, from now: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: now.addingTimeInterval(-seconds))
}

private func claudeAt(_ now: Date, secondsAgo: TimeInterval, id: String, output: Int, input: Int = 0) -> Data {
    claudeRecord(id: id, request: "req_\(id)", time: ago(secondsAgo, from: now), input: input, output: output, write: 0, read: 0)
}

private func week(_ engine: AgentUsageEngine, _ agent: AgentKind, now: Date) -> TokenUsage {
    engine.report(now: now, calendar: engineCalendar, agents: AgentKind.allCases).report(for: agent)!.week.usage
}

@Test func theFirstRefreshReadsEverythingAndALaterOneReadsOnlyWhatWasAdded() {
    let scratch = Scratch()
    let now = Date()
    scratch.write("s1.jsonl", in: scratch.claude, [
        claudeAt(now, secondsAgo: 600, id: "a", output: 10),
        claudeAt(now, secondsAgo: 500, id: "b", output: 20),
    ])
    let engine = AgentUsageEngine(locations: scratch.locations)
    let first = engine.refresh(now: now)
    #expect(first.filesRead == 1)
    #expect(first.events == 2)
    #expect(week(engine, .claude, now: now).output == 30)

    // Nothing changed: no file is read.
    let idle = engine.refresh(now: now)
    #expect(idle.filesRead == 0)
    #expect(idle.bytesRead == 0)

    // Lines are added: only they are read.
    let added = claudeAt(now, secondsAgo: 100, id: "c", output: 5) + Data("\n".utf8)
    scratch.append("s1.jsonl", in: scratch.claude, added)
    let next = engine.refresh(now: now)
    #expect(next.filesRead == 1)
    #expect(next.bytesRead == UInt64(added.count))
    #expect(next.events == 1)
    #expect(week(engine, .claude, now: now).output == 35)
}

@Test func aLineStillBeingWrittenIsReadOnceItIsComplete() {
    let scratch = Scratch()
    let now = Date()
    let whole = claudeAt(now, secondsAgo: 60, id: "slow", output: 40)
    let cut = whole.count / 2
    var firstHalf = claudeAt(now, secondsAgo: 120, id: "done", output: 1) + Data("\n".utf8)
    firstHalf.append(whole.prefix(cut))
    try! firstHalf.write(to: scratch.claude.appendingPathComponent("s.jsonl"))

    let engine = AgentUsageEngine(locations: scratch.locations)
    engine.refresh(now: now)
    #expect(week(engine, .claude, now: now).output == 1)          // the half line counts for nothing yet

    scratch.append("s.jsonl", in: scratch.claude, whole.suffix(from: cut))   // the rest of the line, no newline yet
    engine.refresh(now: now)
    #expect(week(engine, .claude, now: now).output == 41)         // it is whole JSON, so it counts

    scratch.append("s.jsonl", in: scratch.claude, Data("\n".utf8))            // its newline arrives
    engine.refresh(now: now)
    #expect(week(engine, .claude, now: now).output == 41)         // and is not counted a second time
}

@Test func aHalfLineThatCompletesWithItsNewlineIsCountedOnce() {
    let scratch = Scratch()
    let now = Date()
    let whole = claudeAt(now, secondsAgo: 60, id: "x", output: 9) + Data("\n".utf8)
    let cut = 20
    try! whole.prefix(cut).write(to: scratch.claude.appendingPathComponent("s.jsonl"))
    let engine = AgentUsageEngine(locations: scratch.locations)
    engine.refresh(now: now)
    #expect(week(engine, .claude, now: now).output == 0)
    scratch.append("s.jsonl", in: scratch.claude, whole.suffix(from: cut))
    engine.refresh(now: now)
    #expect(week(engine, .claude, now: now).output == 9)
}

@Test func badLinesAreSkippedAndTheRestStillCount() {
    let scratch = Scratch()
    let now = Date()
    scratch.write("s.jsonl", in: scratch.claude, [
        Data("{ this is not json".utf8), claudeAt(now, secondsAgo: 50, id: "a", output: 3), Data([0xFF, 0xFE]),
        Data("{\"type\":\"assistant\"}".utf8), Data("[]".utf8), claudeAt(now, secondsAgo: 40, id: "b", output: 4),
    ])
    let engine = AgentUsageEngine(locations: scratch.locations)
    engine.refresh(now: now)
    #expect(week(engine, .claude, now: now).output == 7)
}

@Test func aFileThatShrinksIsReadAgainFromTheStartWithoutDoubleCounting() throws {
    let scratch = Scratch()
    let now = Date()
    scratch.write("s.jsonl", in: scratch.claude, [
        claudeAt(now, secondsAgo: 300, id: "a", output: 10), claudeAt(now, secondsAgo: 200, id: "b", output: 20),
    ])
    let engine = AgentUsageEngine(locations: scratch.locations)
    engine.refresh(now: now)
    #expect(week(engine, .claude, now: now).output == 30)

    // The same file, truncated in place and rewritten shorter.
    let handle = try FileHandle(forWritingTo: scratch.claude.appendingPathComponent("s.jsonl"))
    try handle.truncate(atOffset: 0)
    try handle.write(contentsOf: claudeAt(now, secondsAgo: 100, id: "z", output: 7) + Data("\n".utf8))
    try handle.close()

    let stats = engine.refresh(now: now)
    #expect(stats.rebuilt)
    #expect(week(engine, .claude, now: now).output == 7)          // the old totals are gone, not added to
}

@Test func aReplacedFileIsReadAgainFromTheStart() throws {
    let scratch = Scratch()
    let now = Date()
    scratch.write("s.jsonl", in: scratch.claude, [claudeAt(now, secondsAgo: 300, id: "a", output: 10)])
    let engine = AgentUsageEngine(locations: scratch.locations)
    engine.refresh(now: now)

    // A longer file renamed over it: a different inode, so it cannot be mistaken for growth.
    let replacement = scratch.claude.appendingPathComponent("tmp")
    var data = Data()
    for (i, output) in [100, 200, 300].enumerated() {
        data.append(claudeAt(now, secondsAgo: 100 - Double(i), id: "n\(i)", output: output)); data.append(0x0A)
    }
    try data.write(to: replacement)
    _ = try FileManager.default.replaceItemAt(scratch.claude.appendingPathComponent("s.jsonl"), withItemAt: replacement)

    let stats = engine.refresh(now: now)
    #expect(stats.rebuilt)
    #expect(week(engine, .claude, now: now).output == 600)
}

@Test func aDeletedFileLeavesTheTotals() throws {
    let scratch = Scratch()
    let now = Date()
    scratch.write("keep.jsonl", in: scratch.claude, [claudeAt(now, secondsAgo: 300, id: "a", output: 10)])
    scratch.write("gone.jsonl", in: scratch.claude, [claudeAt(now, secondsAgo: 200, id: "b", output: 20)])
    let engine = AgentUsageEngine(locations: scratch.locations)
    engine.refresh(now: now)
    #expect(week(engine, .claude, now: now).output == 30)
    try FileManager.default.removeItem(at: scratch.claude.appendingPathComponent("gone.jsonl"))
    let stats = engine.refresh(now: now)
    #expect(stats.rebuilt)
    #expect(week(engine, .claude, now: now).output == 10)
}

@Test func theSameRequestInTwoFilesCountsOnce() {
    let scratch = Scratch()
    let now = Date()
    let shared = claudeAt(now, secondsAgo: 100, id: "shared", output: 50)
    scratch.write("main.jsonl", in: scratch.claude, [shared, claudeAt(now, secondsAgo: 90, id: "own", output: 5)])
    scratch.write("resumed.jsonl", in: scratch.claude, [shared])      // a resumed session replaying it
    let engine = AgentUsageEngine(locations: scratch.locations)
    engine.refresh(now: now)
    #expect(week(engine, .claude, now: now).output == 55)
}

@Test func filesBelowFoldersAreFoundAndOldFilesAreNotRead() throws {
    let scratch = Scratch()
    let now = Date()
    let nested = scratch.claude.appendingPathComponent("session/subagents/workflows/wf_1")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    scratch.write("agent-1.jsonl", in: nested, [claudeAt(now, secondsAgo: 100, id: "sub", output: 8)])
    scratch.write("ancient.jsonl", in: scratch.claude, [claudeAt(now, secondsAgo: 60, id: "old", output: 99)])
    let ancient = now.addingTimeInterval(-30 * 86_400)
    try FileManager.default.setAttributes([.modificationDate: ancient], ofItemAtPath: scratch.claude.appendingPathComponent("ancient.jsonl").path)
    scratch.write("notes.txt", in: scratch.claude, [Data("ignored".utf8)])

    let engine = AgentUsageEngine(locations: scratch.locations)
    let stats = engine.refresh(now: now)
    #expect(stats.filesSeen == 1)
    #expect(week(engine, .claude, now: now).output == 8)
}

@Test func aMissingFolderIsJustEmpty() {
    let engine = AgentUsageEngine(locations: AgentLogLocations(
        claudeProjects: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"),
        codexSessions: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")))
    let stats = engine.refresh()
    #expect(stats.filesSeen == 0)
    #expect(engine.report(agents: AgentKind.allCases).withData.isEmpty)
}

@Test func codexSessionsGrowAcrossRefreshesWithoutRecounting() {
    let scratch = Scratch()
    let now = Date()
    func tokenLine(secondsAgo: Double, input: Int, output: Int) -> Data {
        codexTokenCount(time: ago(secondsAgo, from: now), total: ["input_tokens": input, "cached_input_tokens": 0, "cache_write_input_tokens": 0,
                                                                  "output_tokens": output, "total_tokens": input + output])
    }
    scratch.write("rollout-a.jsonl", in: scratch.codex, [
        codexContext(model: "gpt-synth"),
        tokenLine(secondsAgo: 300, input: 1000, output: 100),
        tokenLine(secondsAgo: 300, input: 1000, output: 100),          // the repeat
    ])
    let engine = AgentUsageEngine(locations: scratch.locations)
    engine.refresh(now: now)
    #expect(week(engine, .codex, now: now) == TokenUsage(input: 1000, output: 100))

    // The model is carried across refreshes: the new line has no context line of its own.
    scratch.append("rollout-a.jsonl", in: scratch.codex, tokenLine(secondsAgo: 100, input: 2500, output: 160) + Data("\n".utf8))
    engine.refresh(now: now)
    #expect(week(engine, .codex, now: now) == TokenUsage(input: 2500, output: 160))
    let report = engine.report(now: now, calendar: engineCalendar, agents: [.codex]).report(for: .codex)!
    #expect(report.models.map(\.model) == ["gpt-synth"])
}

@Test func switchingAnAgentOffAndOnReadsItAgainWithoutDoubleCounting() {
    let scratch = Scratch()
    let now = Date()
    scratch.write("s.jsonl", in: scratch.claude, [claudeAt(now, secondsAgo: 100, id: "a", output: 10)])
    let engine = AgentUsageEngine(locations: scratch.locations)
    engine.refresh(agents: [.claude, .codex], now: now)
    #expect(week(engine, .claude, now: now).output == 10)
    engine.refresh(agents: [.codex], now: now)
    #expect(week(engine, .claude, now: now).output == 0)              // not read while it is off
    engine.refresh(agents: [.claude, .codex], now: now)
    #expect(week(engine, .claude, now: now).output == 10)             // back, and counted once
}

@Test func aCancelledRefreshReadsNothingFurther() {
    let scratch = Scratch()
    let now = Date()
    scratch.write("s.jsonl", in: scratch.claude, [claudeAt(now, secondsAgo: 100, id: "a", output: 10)])
    let engine = AgentUsageEngine(locations: scratch.locations)
    engine.cancel()
    let stats = engine.refresh(now: now)
    #expect(stats.events == 0)
}
