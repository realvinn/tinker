import Foundation
import TouchBarCore

/// Clock widgets redraw on the minute (or the second, when the format shows seconds) instead of
/// every second.
func runClockScheduleTests() {
    suite("ClockSchedule")

    expect(ClockSchedule.updateInterval(format: "HH:mm") == 60, "HH:mm updates once a minute")
    expect(ClockSchedule.updateInterval(format: "h:mm a") == 60, "12-hour with AM/PM: once a minute")
    expect(ClockSchedule.updateInterval(format: "HH:mm:ss") == 1, "a seconds field updates every second")
    expect(ClockSchedule.updateInterval(format: "mm:ss.SSS") == 1, "fractional seconds count as seconds")
    expect(ClockSchedule.updateInterval(format: "HH'h'mm") == 60, "quoted letters are literal")
    expect(ClockSchedule.updateInterval(format: "HH:mm 'secs'") == 60, "a quoted 's' is not a seconds field")
    expect(ClockSchedule.updateInterval(format: "HH:mm 'o''clock' ss") == 1,
           "an escaped quote inside a literal doesn't hide a later seconds field")

    // 2026-09-22 14:03:27.400 UTC on the reference-date scale.
    let base = Date(timeIntervalSinceReferenceDate: 811_778_580 + 27.4)   // 811_778_580 is a whole minute
    let minute = ClockSchedule.nextTick(after: base, interval: 60, margin: 0)
    expect(minute.timeIntervalSinceReferenceDate == 811_778_640, "next tick is the next whole minute")
    let exact = ClockSchedule.nextTick(after: Date(timeIntervalSinceReferenceDate: 811_778_640), interval: 60,
                                       margin: 0)
    expect(exact.timeIntervalSinceReferenceDate == 811_778_700, "exactly on a boundary: the following one")
    let second = ClockSchedule.nextTick(after: base, interval: 1, margin: 0)
    expect(abs(second.timeIntervalSinceReferenceDate - (811_778_580 + 28)) < 0.0001, "second ticks align too")
    let margined = ClockSchedule.nextTick(after: base, interval: 60)
    expect(margined > minute && margined.timeIntervalSince(minute) < 0.1,
           "the default margin lands just after the boundary")

    // The minute boundary on the reference scale is the local minute boundary.
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!   // UTC+5:30
    expect(calendar.component(.second, from: minute) == 0, "whole minutes hold in a half-hour zone")
}
