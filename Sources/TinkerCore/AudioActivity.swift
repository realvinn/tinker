import Foundation

/// A process other than Tinker whose output IO is running.
public struct AudioPlayer: Hashable {
    public let pid: Int32
    /// Core Audio's bundle ID for this process itself. Helpers keep their own
    /// (`com.google.Chrome.helper`, `com.apple.WebKit.GPU`), and command-line tools such as
    /// afplay have none (nil).
    public let bundleID: String?
    /// The HAL process object (an `AudioObjectID`), e.g. for a tap on just the playing processes.
    public let processObject: UInt32

    public init(pid: Int32, bundleID: String?, processObject: UInt32) {
        self.pid = pid; self.bundleID = bundleID; self.processObject = processObject
    }
}

/// Who is producing output audio right now, Tinker excluded. TinkerApp's `AudioActivityMonitor`
/// publishes it.
///
/// "Playing" means output IO is running (`kAudioProcessPropertyIsRunningOutput`), not that the
/// samples are loud: an app that keeps its stream open while paused, or plays silence, counts.
/// Pair it with a level check where silence matters (the visualizer).
public struct AudioActivity: Equatable {
    /// Sorted by pid.
    public var players: [AudioPlayer]

    public init(players: [AudioPlayer]) { self.players = players }

    public static let silent = AudioActivity(players: [])

    public var isOtherAudioPlaying: Bool { !players.isEmpty }
    public var pids: Set<Int32> { Set(players.map(\.pid)) }
    public var bundleIDs: Set<String> { Set(players.compactMap(\.bundleID)) }

    /// Whether any player's bundle ID starts with `prefix`: `"com.google.Chrome"` matches the
    /// Chrome helpers.
    public func isPlaying(bundleIDPrefix prefix: String) -> Bool {
        players.contains { $0.bundleID?.hasPrefix(prefix) == true }
    }
}

/// The decisions inside `AudioActivityMonitor`'s scanner, apart from Core Audio so they can be
/// tested. Process objects are `AudioObjectID`s.
public enum AudioActivityScan {
    /// What the scanner knows about one tracked process object.
    public struct Process: Equatable {
        public let pid: Int32
        public let bundleID: String?
        public var runningOutput: Bool

        public init(pid: Int32, bundleID: String?, runningOutput: Bool) {
            self.pid = pid; self.bundleID = bundleID; self.runningOutput = runningOutput
        }
    }

    /// Diff the HAL's process list against the tracked objects. `removed` are gone (drop their
    /// listeners), sorted; `added` are new (start tracking them), in list order, each once.
    public static func diff<Known: Collection>(known: Known, current: [UInt32])
        -> (removed: [UInt32], added: [UInt32]) where Known.Element == UInt32 {
        let currentSet = Set(current)
        let knownSet = Set(known)
        let removed = knownSet.subtracting(currentSet).sorted()
        var seen = knownSet
        let added = current.filter { seen.insert($0).inserted }
        return (removed, added)
    }

    /// The players among the tracked processes: output running and not `ownPID` (Tinker), sorted
    /// by pid, then process object.
    public static func players(_ processes: [UInt32: Process], excluding ownPID: Int32) -> [AudioPlayer] {
        processes
            .filter { $0.value.runningOutput && $0.value.pid != ownPID }
            .map { AudioPlayer(pid: $0.value.pid, bundleID: $0.value.bundleID, processObject: $0.key) }
            .sorted { ($0.pid, $0.processObject) < ($1.pid, $1.processObject) }
    }
}
