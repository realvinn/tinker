import Foundation

/// Where the logs are.
public struct AgentLogLocations: Sendable {
    public var claudeProjects: URL
    public var codexSessions: URL

    public init(claudeProjects: URL, codexSessions: URL) {
        self.claudeProjects = claudeProjects; self.codexSessions = codexSessions
    }

    /// The tools' default homes: `~/.claude/projects` and `~/.codex/sessions`.
    public static func standard(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> AgentLogLocations {
        AgentLogLocations(claudeProjects: home.appendingPathComponent(".claude/projects", isDirectory: true),
                          codexSessions: home.appendingPathComponent(".codex/sessions", isDirectory: true))
    }

    func root(for agent: AgentKind) -> URL {
        switch agent {
        case .claude: return claudeProjects
        case .codex: return codexSessions
        }
    }
}

/// What a refresh did, for the diagnostics line and the tests.
public struct AgentScanStats: Equatable, Sendable {
    public var filesSeen = 0
    public var filesRead = 0
    public var bytesRead: UInt64 = 0
    public var events = 0
    /// True when the totals were thrown away and rebuilt because a file shrank, was replaced or
    /// was deleted.
    public var rebuilt = false
    public var seconds: TimeInterval = 0
}

/// Reads the agents' logs into an `AgentUsageLedger`, incrementally.
///
/// The first `refresh` reads every log modified within the retention (about a week, a gigabyte
/// on a busy Mac) in parallel; later ones `stat` the files and read only the bytes added since,
/// stopping at the last complete line. Only lines that can hold usage are parsed as JSON.
///
/// Blocking. Call it off the main thread, and never from a timer nobody is watching: it is for a
/// menu that is open, a Settings page that is showing, a widget that is subscribed, or a button.
/// One refresh at a time (a lock serialises them). The only things it touches are the log
/// folders, read-only: no network, no credentials, nothing written.
public final class AgentUsageEngine: @unchecked Sendable {
    private let locations: AgentLogLocations
    private let lock = NSLock()
    private var ledger = AgentUsageLedger()
    private var cursors: [String: FileCursor] = [:]
    private var cancelled = false
    private var cancelLock = NSLock()
    public private(set) var lastStats = AgentScanStats()
    private var scannedAgents: Set<AgentKind> = []

    public init(locations: AgentLogLocations = .standard()) {
        self.locations = locations
    }

    /// Asks a refresh in progress to stop early. The engine is meant to be dropped after this: a
    /// refresh cut short leaves the totals partial.
    public func cancel() {
        cancelLock.lock(); cancelled = true; cancelLock.unlock()
    }

    private var isCancelled: Bool {
        cancelLock.lock(); defer { cancelLock.unlock() }
        return cancelled
    }

    /// The totals as a report. Cheap: no file access.
    public func report(now: Date = Date(), calendar: Calendar = .current, agents: [AgentKind]) -> AgentUsageReport {
        lock.lock(); defer { lock.unlock() }
        return ledger.report(now: now, calendar: calendar, agents: agents)
    }

    /// Brings the totals up to date for the given agents. Changing the set rebuilds from scratch.
    @discardableResult
    public func refresh(agents: [AgentKind] = AgentKind.allCases, now: Date = Date()) -> AgentScanStats {
        lock.lock(); defer { lock.unlock() }
        let started = Date()
        var stats = AgentScanStats()
        let cutoff = now.addingTimeInterval(-AgentUsageLedger.retention).timeIntervalSince1970

        // What is on disk now.
        var found: [(agent: AgentKind, path: String, stamp: FileStamp)] = []
        for agent in agents {
            for path in Self.logFiles(in: locations.root(for: agent), extension: "jsonl") {
                guard let stamp = Self.stamp(of: path), stamp.modified >= cutoff else { continue }
                found.append((agent, path, stamp))
            }
        }
        stats.filesSeen = found.count
        let present = Set(found.map(\.path))

        // Decide what each file needs. A restart (shrunk, replaced) or a vanished file that could
        // still hold counted usage means the totals cannot be trusted: start them all again.
        var plans: [FileReadPlan] = found.map { FileTracking.plan(cursor: cursors[$0.path], now: $0.stamp) }
        var rebuild = plans.contains(.restart)
        // Switching an agent on or off changes what the totals hold; starting over is simpler
        // than tracking which file added what.
        if !rebuild && scannedAgents != Set(agents) && !cursors.isEmpty { rebuild = true }
        if !rebuild {
            rebuild = cursors.contains { !present.contains($0.key) && $0.value.stamp.modified >= cutoff }
        }
        scannedAgents = Set(agents)
        if rebuild {
            ledger.removeAll()
            cursors = [:]
            plans = found.map { _ in .readAll }
            stats.rebuilt = true
        } else {
            // Files that aged out of the retention: nothing in them can reach a window now.
            cursors = cursors.filter { present.contains($0.key) }
        }

        let work = zip(found, plans).compactMap { file, plan -> (AgentKind, String, FileStamp, UInt64, FileCursor?)? in
            switch plan {
            case .unchanged:
                if var cursor = cursors[file.path] {   // keep the newest stamp so a touch is not re-examined
                    cursor.stamp = file.stamp
                    cursors[file.path] = cursor
                }
                return nil
            case .restart: return nil
            case .readAll: return (file.agent, file.path, file.stamp, 0, nil)
            case .read(let offset): return (file.agent, file.path, file.stamp, offset, cursors[file.path])
            }
        }

        // Read in parallel; each worker owns its slot.
        let results = ResultBox(count: work.count)
        DispatchQueue.concurrentPerform(iterations: work.count) { i in
            guard !isCancelled else { return }
            let item = work[i]
            results.set(i, Self.read(agent: item.0, path: item.1, stamp: item.2, from: item.3, cursor: item.4,
                                     isCancelled: { self.isCancelled }))
        }

        for (i, item) in work.enumerated() {
            guard let result = results.get(i) else { continue }
            stats.filesRead += 1
            stats.bytesRead += result.bytes
            stats.events += result.events.count
            for event in result.events { ledger.add(event, now: now) }
            if let limits = result.limits { ledger.record(limits: limits, for: item.0) }
            cursors[item.1] = result.cursor
        }
        ledger.prune(now: now)
        stats.seconds = Date().timeIntervalSince(started)
        lastStats = stats
        return stats
    }

    // MARK: Reading one file

    struct FileResult {
        var cursor: FileCursor
        var events: [UsageEvent]
        var limits: RateLimitSnapshot?
        var bytes: UInt64
    }

    static func read(agent: AgentKind, path: String, stamp: FileStamp, from offset: UInt64, cursor previous: FileCursor?,
                     isCancelled: () -> Bool = { false }) -> FileResult? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        do { try handle.seek(toOffset: offset) } catch { return nil }

        var codex = previous?.codex ?? CodexFileState()
        var events: [UsageEvent] = []
        var newest: RateLimitSnapshot?
        func consume(line: Data) {
            switch agent {
            case .claude:
                if let event = ClaudeLogParser.parse(line: line) { events.append(event) }
            case .codex:
                let result = CodexLogParser.parse(line: line, state: &codex)
                if let event = result.event { events.append(event) }
                if let limits = result.limits, newest.map({ limits.observedAt >= $0.observedAt }) ?? true { newest = limits }
            }
        }

        var assembler = LineAssembler()
        var bytes: UInt64 = 0
        while !isCancelled() {
            guard let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
            bytes += UInt64(chunk.count)
            assembler.feed(chunk, line: consume)
        }
        assembler.finish(line: consume)

        let cursor = FileCursor(stamp: stamp, offset: offset + assembler.consumed, codex: codex)
        return FileResult(cursor: cursor, events: events, limits: newest, bytes: bytes)
    }

    // MARK: Disk

    static func stamp(of path: String) -> FileStamp? {
        var info = stat()
        guard stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        let modified = TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9
        return FileStamp(size: UInt64(info.st_size), modified: modified, identity: UInt64(info.st_ino))
    }

    /// Every file with the extension below `root`, any depth. Nothing for a folder that is not there.
    static func logFiles(in root: URL, extension ext: String) -> [String] {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var paths: [String] = []
        for case let url as URL in walker where url.pathExtension == ext { paths.append(url.path) }
        return paths.sorted()
    }
}

/// A fixed array of results that parallel workers fill, one slot each.
private final class ResultBox: @unchecked Sendable {
    private var slots: [AgentUsageEngine.FileResult?]
    private let lock = NSLock()
    init(count: Int) { slots = Array(repeating: nil, count: count) }
    func set(_ index: Int, _ value: AgentUsageEngine.FileResult?) { lock.lock(); slots[index] = value; lock.unlock() }
    func get(_ index: Int) -> AgentUsageEngine.FileResult? { lock.lock(); defer { lock.unlock() }; return slots[index] }
}
