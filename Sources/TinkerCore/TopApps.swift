import Foundation

/// One app's CPU use over a short window, as a share of ONE core (Activity Monitor's %CPU: an app
/// busy on three cores reads 300).
public struct AppCPUUsage: Equatable, Sendable {
    /// The pid of the app that owns the busy processes (a helper's work is its app's).
    public let ownerPID: Int32
    public let percent: Double

    public init(ownerPID: Int32, percent: Double) { self.ownerPID = ownerPID; self.percent = percent }

    /// "7%", "142%"; "<1%" for a trace.
    public var text: String { TopApps.percentText(percent) }
}

/// The top apps by CPU, from two readings of every process's cumulative CPU time. Gathered only
/// when the menu's detail opens, never on a timer: the collector reads once, waits a fraction of a
/// second, reads again, and this does the sums.
public enum TopApps {
    /// How many rows the detail shows.
    public static let defaultLimit = 5
    /// Under this share of a core an app is not worth a row.
    public static let floorPercent = 0.5

    /// - Parameters:
    ///   - before, after: pid to cumulative CPU nanoseconds (user plus system), read
    ///     `wallNanoseconds` apart.
    ///   - ownerOf: the app a process belongs to (`OwningAppResolver.owner(of:)` in the app).
    public static func usage(before: [Int32: UInt64], after: [Int32: UInt64], wallNanoseconds: UInt64,
                             ownerOf: (Int32) -> Int32, limit: Int = defaultLimit) -> [AppCPUUsage] {
        guard wallNanoseconds > 0, limit > 0 else { return [] }
        var byOwner: [Int32: UInt64] = [:]
        for (pid, now) in after {
            // A process that started inside the window has no baseline; a counter that went down
            // belongs to a pid that was reused. Neither says anything about this window, and one
            // that did no work needs no owner lookup (most of them: a few hundred processes, a
            // handful busy).
            guard let was = before[pid], now > was else { continue }
            byOwner[ownerOf(pid), default: 0] += now - was
        }
        return byOwner
            .map { AppCPUUsage(ownerPID: $0.key, percent: Double($0.value) / Double(wallNanoseconds) * 100) }
            .filter { $0.percent >= floorPercent }
            .sorted { ($1.percent, $0.ownerPID) < ($0.percent, $1.ownerPID) }
            .prefix(limit)
            .map { $0 }
    }

    public static func percentText(_ percent: Double) -> String {
        guard percent.isFinite else { return "0%" }
        return percent < 1 ? "<1%" : "\(Int(percent.rounded()))%"
    }
}
