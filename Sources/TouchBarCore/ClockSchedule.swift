import Foundation

/// When a clock widget has to redraw. Pure, so the timing rules are testable.
public enum ClockSchedule {
    /// Seconds between digit changes for a `DateFormatter` pattern: 1 when it shows seconds (or
    /// finer), otherwise 60. Letters inside single quotes are literal text, so `'s'` doesn't count.
    public static func updateInterval(format: String) -> TimeInterval {
        var quoted = false
        for character in format {
            if character == "'" {
                quoted.toggle()   // `''` (an escaped quote) toggles twice: no net change
                continue
            }
            // s: second, S: fractional second, A: milliseconds in the day.
            if !quoted, character == "s" || character == "S" || character == "A" { return 1 }
        }
        return 60
    }

    /// The first instant after `date` where the display can change: the next whole minute (or
    /// second, for `interval` 1), plus a small margin so a timer that fires exactly on time never
    /// reads the old value. Wall-clock minutes are aligned on the reference date, which sits on a
    /// whole minute; every zone in use today is offset from it by whole minutes.
    public static func nextTick(after date: Date, interval: TimeInterval, margin: TimeInterval = 0.02) -> Date {
        let t = date.timeIntervalSinceReferenceDate
        let next = (floor(t / interval) + 1) * interval
        return Date(timeIntervalSinceReferenceDate: next + margin)
    }
}
