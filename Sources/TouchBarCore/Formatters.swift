import Foundation

public struct BatteryStatus: Equatable {
    public let percent: Int
    public let isCharging: Bool

    public init(percent: Int, isCharging: Bool) {
        self.percent = percent
        self.isCharging = isCharging
    }
}

/// The percentage text shown next to the icon. `nil` (no battery) → an em dash.
public func batteryTitle(_ status: BatteryStatus?) -> String {
    guard let status else { return "—" }
    return "\(status.percent)%"
}

/// The lucide icon name for the current charge, so the bar matches its other lucide icons.
/// Charging always shows the charging bolt; otherwise the fill reflects the level.
public func batteryIconName(_ status: BatteryStatus?) -> String {
    guard let status else { return "battery" }
    if status.isCharging { return "battery-charging" }
    switch status.percent {
    case ...10: return "battery-warning"
    case 11...35: return "battery-low"
    case 36...80: return "battery-medium"
    default: return "battery-full"
    }
}

/// macOS moves display brightness in sixteenths of the full range.
public let brightnessStep: Float = 1.0 / 16.0

/// The brightness a single key press should move to, clamped to the representable range.
/// Pure so the stepping behaviour is testable without touching a display.
public func steppedBrightness(from current: Float, delta: Float) -> Float {
    guard current.isFinite, delta.isFinite else { return current }
    return min(1, max(0, current + delta))
}

/// `timeZone` and `locale` are parameters (not globals) so this stays pure and testable.
public func clockTitle(
    date: Date,
    format: String,
    timeZone: TimeZone = .current,
    locale: Locale = .current
) -> String {
    let formatter = DateFormatter()
    formatter.locale = locale
    formatter.timeZone = timeZone
    formatter.dateFormat = format
    return formatter.string(from: date)
}
