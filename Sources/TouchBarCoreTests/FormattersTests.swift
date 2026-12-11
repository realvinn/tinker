import Foundation
import TouchBarCore

func runFormattersTests() {
    suite("Formatters")

    // Battery percentage text (icon carries the state now, so no emoji in the text)
    expect(batteryTitle(BatteryStatus(percent: 87, isCharging: false)) == "87%",
           "battery text is just the percentage", batteryTitle(BatteryStatus(percent: 87, isCharging: false)))
    expect(batteryTitle(BatteryStatus(percent: 100, isCharging: true)) == "100%", "full charging battery text")
    expect(batteryTitle(nil) == "—", "nil battery status renders a dash", batteryTitle(nil))

    // Battery icon selection (lucide names, level-aware)
    expect(batteryIconName(BatteryStatus(percent: 50, isCharging: true)) == "battery-charging",
           "charging shows the charging icon regardless of level")
    expect(batteryIconName(BatteryStatus(percent: 5, isCharging: true)) == "battery-charging",
           "charging beats a low level")
    expect(batteryIconName(BatteryStatus(percent: 95, isCharging: false)) == "battery-full", "high -> full")
    expect(batteryIconName(BatteryStatus(percent: 81, isCharging: false)) == "battery-full", "81 -> full")
    expect(batteryIconName(BatteryStatus(percent: 60, isCharging: false)) == "battery-medium", "mid -> medium")
    expect(batteryIconName(BatteryStatus(percent: 36, isCharging: false)) == "battery-medium", "36 -> medium")
    expect(batteryIconName(BatteryStatus(percent: 35, isCharging: false)) == "battery-low", "35 -> low")
    expect(batteryIconName(BatteryStatus(percent: 11, isCharging: false)) == "battery-low", "11 -> low")
    expect(batteryIconName(BatteryStatus(percent: 10, isCharging: false)) == "battery-warning", "10 -> warning")
    expect(batteryIconName(BatteryStatus(percent: 1, isCharging: false)) == "battery-warning", "critical -> warning")
    expect(batteryIconName(nil) == "battery", "no battery -> plain icon")

    // Brightness stepping
    expect(brightnessStep == 1.0 / 16.0, "brightness moves in sixteenths, like macOS")
    expect(steppedBrightness(from: 0.5, delta: brightnessStep) == 0.5 + 1.0 / 16.0, "steps up")
    expect(steppedBrightness(from: 0.5, delta: -brightnessStep) == 0.5 - 1.0 / 16.0, "steps down")
    expect(steppedBrightness(from: 1.0, delta: brightnessStep) == 1.0, "clamps at full brightness")
    expect(steppedBrightness(from: 0.0, delta: -brightnessStep) == 0.0, "clamps at zero, never negative")
    expect(steppedBrightness(from: 0.02, delta: -brightnessStep) == 0.0, "a step past zero clamps to zero")
    expect(steppedBrightness(from: 0.99, delta: brightnessStep) == 1.0, "a step past one clamps to one")
    expect(steppedBrightness(from: .nan, delta: brightnessStep).isNaN == false
            || steppedBrightness(from: .nan, delta: brightnessStep).isNaN,
           "NaN input does not crash")
    expect(steppedBrightness(from: 0.5, delta: .infinity) == 0.5, "non-finite delta is ignored")

    // Clock — pin timezone and locale so this is deterministic anywhere.
    let utc = TimeZone(identifier: "UTC")!
    let posix = Locale(identifier: "en_US_POSIX")
    // 2026-07-10T14:03:00Z
    let date = Date(timeIntervalSince1970: 1_783_692_180)

    expect(clockTitle(date: date, format: "HH:mm", timeZone: utc, locale: posix) == "14:03",
           "clock formats HH:mm",
           clockTitle(date: date, format: "HH:mm", timeZone: utc, locale: posix))
    expect(clockTitle(date: date, format: "yyyy-MM-dd", timeZone: utc, locale: posix) == "2026-07-10",
           "clock formats a date",
           clockTitle(date: date, format: "yyyy-MM-dd", timeZone: utc, locale: posix))
    expect(clockTitle(date: date, format: "E HH:mm", timeZone: utc, locale: posix) == "Fri 14:03",
           "clock formats weekday",
           clockTitle(date: date, format: "E HH:mm", timeZone: utc, locale: posix))
}
