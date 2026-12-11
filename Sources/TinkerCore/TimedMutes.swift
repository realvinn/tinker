import Foundation

// The mixer's timed mutes ("Mute for 15 Minutes", "for 1 Hour", "Until It Quits"), the pure part:
// which mutes are pending, how they are saved so they survive a relaunch, and which have ended.
// The app keeps the mute itself in `AudioMixerModel` like any other, arms one timer for the soonest
// deadline and one exit watch per process, and unmutes what this says has ended.

/// When a timed mute ends and the app is unmuted again.
public enum TimedMuteEnd: Equatable, Sendable {
    /// At this moment on the clock: a wall-clock deadline, so it passes while the Mac sleeps too.
    case at(Date)
    /// When this process exits: the app's own process (the owning app, for an app whose sound
    /// comes from helpers). `started` is when it started (seconds since 1970), so a later process
    /// that happens to reuse the pid (Tinker quit, the app quit and something else started) isn't
    /// taken for it; nil when unknown.
    case quits(pid: Int32, started: TimeInterval?)

    /// The row's line: "Muted until 3:45 PM", or with the day when it isn't today; "Muted until it
    /// quits". Names the end rather than counting down, so it never goes stale on screen.
    public func text(now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        switch self {
        case .quits:
            return "Muted until it quits"
        case .at(let date):
            let sameDay = calendar.isDate(date, inSameDayAs: now)
            let style = Date.FormatStyle(date: sameDay ? nil : .abbreviated, time: .shortened,
                                         locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            return "Muted until \(date.formatted(style))"
        }
    }
}

/// The row menu's choices.
public enum TimedMuteChoice: CaseIterable, Sendable {
    case fifteenMinutes, oneHour, untilQuit

    public var title: String {
        switch self {
        case .fifteenMinutes: return "Mute for 15 Minutes"
        case .oneHour: return "Mute for 1 Hour"
        case .untilQuit: return "Mute Until It Quits"
        }
    }

    /// How long it lasts; nil for "until it quits".
    public var duration: TimeInterval? {
        switch self {
        case .fifteenMinutes: return 15 * 60
        case .oneHour: return 60 * 60
        case .untilQuit: return nil
        }
    }
}

/// Pending timed mutes by settings key: at most one per app, the latest choice replacing any
/// earlier one. Saved at `storageKey`, one per line, as `<key>\tat\t<seconds since 1970>` or
/// `<key>\tquits\t<pid>\t<start, or empty>`; an empty set is saved as nothing.
///
/// A pending entry only says when to unmute. Any other mute or unmute of the app (its mute button,
/// a shortcut, a slider move that unmutes, Reset to Default) ends it: `clear` it then, or a later
/// deadline would unmute an app the user has since muted for good.
public struct TimedMutes: Equatable, Sendable {
    public static let storageKey = "audio.mixer.timedMutes"

    public private(set) var ends: [String: TimedMuteEnd] = [:]

    public init(_ ends: [String: TimedMuteEnd] = [:]) { self.ends = ends }

    /// Reads the saved form. Lines it can't read are dropped: at worst an app stays muted, which its
    /// mute button undoes.
    public init(stored: String?) {
        for line in (stored ?? "").split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 3, !fields[0].isEmpty else { continue }
            switch fields[1] {
            case "at":
                guard fields.count == 3, let seconds = TimeInterval(fields[2]), seconds.isFinite else { continue }
                ends[fields[0]] = .at(Date(timeIntervalSince1970: seconds))
            case "quits":
                guard fields.count == 4, let pid = Int32(fields[2]), pid > 0 else { continue }
                let started = fields[3].isEmpty ? nil : TimeInterval(fields[3])
                if !fields[3].isEmpty, started == nil { continue }
                ends[fields[0]] = .quits(pid: pid, started: started)
            default:
                continue
            }
        }
    }

    /// The saved form, keys in order; nil when there is nothing pending.
    public var stored: String? {
        guard !ends.isEmpty else { return nil }
        return ends.keys.sorted().map { key -> String in
            switch ends[key]! {
            case .at(let date):
                return "\(key)\tat\t\(date.timeIntervalSince1970)"
            case .quits(let pid, let started):
                return "\(key)\tquits\t\(pid)\t\(started.map { "\($0)" } ?? "")"
            }
        }.joined(separator: "\n")
    }

    public var isEmpty: Bool { ends.isEmpty }

    public func end(for key: String) -> TimedMuteEnd? { ends[key] }

    /// Starts (or replaces) `key`'s timed mute. A key the saved form can't hold (a tab or a line
    /// break in it; no bundle ID or process name has one) is refused: false.
    @discardableResult
    public mutating func set(_ end: TimedMuteEnd, for key: String) -> Bool {
        guard !key.isEmpty, !key.contains(where: { $0 == "\t" || $0.isNewline }) else { return false }
        ends[key] = end
        return true
    }

    /// Ends `key`'s timed mute without unmuting (the user muted or unmuted it some other way).
    /// Returns whether one was pending.
    @discardableResult
    public mutating func clear(_ key: String) -> Bool { ends.removeValue(forKey: key) != nil }

    /// The soonest deadline, for the one timer; nil when only quits (or nothing) are pending.
    public var nextDeadline: Date? {
        ends.values.compactMap { end -> Date? in
            if case .at(let date) = end { return date }
            return nil
        }.min()
    }

    /// The processes whose exit ends a mute.
    public var watchedPIDs: Set<Int32> {
        Set(ends.values.compactMap { end -> Int32? in
            if case .quits(let pid, _) = end { return pid }
            return nil
        })
    }

    /// Takes out every mute whose deadline is `now` or past, and returns their keys (sorted), to
    /// unmute.
    public mutating func expire(now: Date) -> [String] {
        take { end in
            if case .at(let date) = end { return date <= now }
            return false
        }
    }

    /// `pid` exited: takes out the mutes waiting for it and returns their keys, to unmute.
    public mutating func processExited(pid: Int32) -> [String] {
        take { end in
            if case .quits(let waited, _) = end { return waited == pid }
            return false
        }
    }

    /// At start: takes out the mutes whose process is gone, or whose pid now belongs to a process
    /// that started at another time. `isRunning(pid, started)` answers for the live system.
    public mutating func pruneExited(isRunning: (Int32, TimeInterval?) -> Bool) -> [String] {
        take { end in
            if case .quits(let pid, let started) = end { return !isRunning(pid, started) }
            return false
        }
    }

    private mutating func take(where ended: (TimedMuteEnd) -> Bool) -> [String] {
        let keys = ends.filter { ended($0.value) }.keys.sorted()
        for key in keys { ends[key] = nil }
        return keys
    }

    /// Whether a process started at `actual` is the one a mute recorded as started at `recorded`:
    /// the same second (the start time is read from the kernel both times; the slack only absorbs
    /// the decimal round trip). An unknown recorded start trusts the pid.
    public static func sameStart(recorded: TimeInterval?, actual: TimeInterval) -> Bool {
        guard let recorded else { return true }
        return abs(recorded - actual) < 1
    }

    /// The timer's leeway for a deadline `remaining` seconds away: 1% of it, between half a second
    /// and 5 s, so the unmute coalesces with other wakeups yet is never noticeably late.
    public static func leeway(forRemaining remaining: TimeInterval) -> TimeInterval {
        min(max(remaining * 0.01, 0.5), 5)
    }
}
