import Foundation

/// What a file looked like when it was last read: enough to tell, from one `stat`, whether it
/// has grown, shrunk or been replaced.
public struct FileStamp: Equatable, Sendable {
    public var size: UInt64
    /// Modification time, seconds since 1970 with the filesystem's fractional part.
    public var modified: TimeInterval
    /// The inode. A file replaced by a rename gets a new one even when its size matches.
    public var identity: UInt64

    public init(size: UInt64, modified: TimeInterval, identity: UInt64) {
        self.size = size; self.modified = modified; self.identity = identity
    }
}

/// Where reading a file stopped, and anything its parser has to carry to the next read.
public struct FileCursor: Equatable, Sendable {
    public var stamp: FileStamp
    /// The first byte not yet consumed: the end of the last complete line. A line still being
    /// written at the end of the file stays after it, to be read whole next time.
    public var offset: UInt64
    public var codex: CodexFileState

    public init(stamp: FileStamp, offset: UInt64, codex: CodexFileState = CodexFileState()) {
        self.stamp = stamp; self.offset = offset; self.codex = codex
    }
}

/// What a refresh does about one file.
public enum FileReadPlan: Equatable, Sendable {
    /// Never seen: read it all.
    case readAll
    /// Grown: read from this offset.
    case read(from: UInt64)
    /// Nothing new.
    case unchanged
    /// Shrunk or replaced. What it already added to the totals can no longer be told apart from
    /// the rest, so the caller starts every total over (`AgentUsageEngine` does).
    case restart
}

public enum FileTracking {
    public static func plan(cursor: FileCursor?, now: FileStamp) -> FileReadPlan {
        guard let cursor else { return .readAll }
        let before = cursor.stamp
        // A different inode, or less data than we had read or seen, means the file is not the one
        // we were following (a truncate, a rewrite, a rename over it).
        if now.identity != before.identity || now.size < cursor.offset || now.size < before.size { return .restart }
        if now.size == before.size && now.modified == before.modified { return .unchanged }
        // Beyond the offset: new bytes, or a line that was incomplete and may be whole now. Equal
        // to it with a new time is a touch, which adds nothing.
        return now.size > cursor.offset ? .read(from: cursor.offset) : .unchanged
    }
}

/// Splits a byte stream into lines as it arrives in chunks of any size, keeping a trailing
/// partial line until its newline comes. Tracks how many bytes belong to finished lines, which
/// is where the next read must start.
public struct LineAssembler {
    /// A line longer than this is skipped, not kept in memory. Real records are far smaller; a
    /// runaway one (a pasted binary) must not make a refresh balloon.
    public static let maxLineBytes = 32 * 1024 * 1024

    private var pending = Data()
    private var skippingOverlong = false
    /// Bytes fed so far that ended in a newline (or were skipped as overlong up to one).
    public private(set) var consumed: UInt64 = 0
    private var fed: UInt64 = 0

    public init() {}

    /// The bytes after the last newline.
    public var partial: Data { skippingOverlong ? Data() : pending }

    /// `line` gets each finished line without its newline. The `Data` it is handed may point
    /// straight into the chunk and is only good during the call: parse it, do not keep it.
    public mutating func feed(_ chunk: Data, line: (Data) -> Void) {
        let count = chunk.count
        guard count > 0 else { return }
        fed += UInt64(count)
        chunk.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            guard let base = buffer.baseAddress else { return }
            var start = 0
            while start < count {
                guard let hit = memchr(base + start, 0x0A, count - start) else {
                    absorb(Data(bytes: base + start, count: count - start))
                    return
                }
                let newline = base.distance(to: UnsafeRawPointer(hit))
                let length = newline - start
                if skippingOverlong {
                    skippingOverlong = false
                } else if pending.isEmpty {
                    if length > 0, length <= Self.maxLineBytes {
                        line(Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base + start), count: length,
                                  deallocator: .none))
                    }
                } else {
                    pending.append(Data(bytes: base + start, count: length))
                    if pending.count <= Self.maxLineBytes { line(pending) }
                    pending = Data()
                }
                start = newline + 1
                consumed = fed - UInt64(count - start)
            }
        }
    }

    private mutating func absorb(_ rest: Data) {
        if skippingOverlong { return }
        pending.append(rest)
        if pending.count > Self.maxLineBytes {
            pending = Data()
            skippingOverlong = true
        }
    }

    /// At the end of a file: a last line with no newline counts when it is a whole JSON object (a
    /// writer that does not end its file with one), and is left for next time when it is not.
    public mutating func finish(line: (Data) -> Void) {
        guard !skippingOverlong, !pending.isEmpty else { return }
        guard LineBytes.object(pending) != nil else { return }
        let whole = pending
        pending = Data()
        consumed = fed
        line(whole)
    }
}
