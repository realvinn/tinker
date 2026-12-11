import Foundation

/// How every System Monitor reading is written, so the menu, the menu-bar readout, Settings and a
/// Touch Bar widget say the same thing the same way. Locale-independent on purpose (a decimal
/// point, "GB"): a readout that changes width with the region would also change the menu bar's
/// reserved length.
public enum SystemFormat {
    /// "12%". A fraction outside 0...1 (a torn sample) is clamped; NaN reads as 0.
    public static func percent(_ fraction: Double) -> String {
        "\(percentValue(fraction))%"
    }

    public static func percentValue(_ fraction: Double) -> Int {
        guard fraction.isFinite else { return 0 }
        return Int((min(max(fraction, 0), 1) * 100).rounded())
    }

    /// Memory sizes, binary units labelled "GB" as Activity Monitor does: "12.4 GB", "512 MB".
    public static func memory(_ bytes: UInt64) -> String {
        let gib = Double(bytes) / 1_073_741_824
        // From 1023.5 MB up, which would round to "1024 MB", say GB.
        if gib >= 0.9995 { return "\(oneDecimal(gib)) GB" }
        return "\(Int((Double(bytes) / 1_048_576).rounded())) MB"
    }

    /// Disk sizes, decimal as Finder shows them: "34 GB", "1.2 TB", "512 MB".
    public static func disk(_ bytes: UInt64) -> String {
        let value = Double(bytes)
        // Each step starts where the smaller unit would round to 1000, so "1000 GB" never shows.
        if value >= 999.5e9 { return "\(oneDecimal(value / 1e12)) TB" }
        if value >= 999.5e6 { return "\(Int((value / 1e9).rounded())) GB" }
        return "\(Int((value / 1e6).rounded())) MB"
    }

    /// A transfer rate, decimal: "0 B/s", "832 B/s", "1.2 KB/s", "14 KB/s", "3.4 MB/s", "1.1 GB/s".
    public static func rate(_ bytesPerSecond: Double) -> String {
        let (number, unit) = scaledRate(bytesPerSecond)
        return "\(number) \(unit)/s"
    }

    /// The narrow form for the menu bar: "1.2M", "14K", "832B".
    public static func compactRate(_ bytesPerSecond: Double) -> String {
        let (number, unit) = scaledRate(bytesPerSecond)
        return number + unit.prefix(1)
    }

    private static func scaledRate(_ bytesPerSecond: Double) -> (String, String) {
        var value = bytesPerSecond.isFinite ? max(0, bytesPerSecond) : 0
        let units = ["B", "KB", "MB", "GB"]
        var index = 0
        // Step up once the figure would round to 1000, so "1000 KB/s" never shows (999.6 KB is 1.0 MB).
        while index < units.count - 1, value >= 999.5 {
            value /= 1_000
            index += 1
        }
        return (index == 0 ? "\(Int(value.rounded()))" : scaled(value), units[index])
    }

    /// One decimal below 10, none from there: 1.2, 9.9, 14.
    private static func scaled(_ value: Double) -> String {
        value < 9.95 ? oneDecimal(value) : "\(Int(value.rounded()))"
    }

    private static func oneDecimal(_ value: Double) -> String {
        String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    /// "51°C".
    public static func temperature(_ celsius: Double) -> String { "\(Int(celsius.rounded()))°C" }

    /// "12.3 W".
    public static func watts(_ watts: Double) -> String {
        let magnitude = abs(watts)
        return magnitude < 10 ? "\(oneDecimal(magnitude)) W" : "\(Int(magnitude.rounded())) W"
    }

    /// "45 min", "2 h", "2 h 15 min".
    public static func duration(minutes: Int) -> String {
        guard minutes > 0 else { return "0 min" }
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return "\(rest) min" }
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }

    // MARK: Battery

    /// "80%, on the power adapter", "45%, 2 h 15 min left", "62%, charging, 40 min to full",
    /// "100%, fully charged".
    public static func batterySummary(_ b: BatteryState) -> String {
        var parts = ["\(b.percent)%"]
        if b.isFullyCharged || (b.isOnAdapter && b.percent >= 100 && !b.isCharging) {
            parts.append("fully charged")
        } else if b.isCharging {
            parts.append("charging")
            if let m = SystemMath.validMinutes(b.minutesToFull) { parts.append("\(duration(minutes: m)) to full") }
        } else if b.isOnAdapter {
            parts.append("on the power adapter")
        } else if let m = SystemMath.validMinutes(b.minutesToEmpty) {
            parts.append("\(duration(minutes: m)) left")
        }
        return parts.joined(separator: ", ")
    }

    /// The battery's power flow: "Charging at 12 W", "Using 8.1 W", nil when it is not moving or
    /// not known. Below a quarter of a watt a battery is just resting.
    public static func batteryFlow(_ b: BatteryState) -> String? {
        guard let w = b.batteryWatts, abs(w) >= 0.25 else { return nil }
        return w > 0 ? "Charging at \(watts(w))" : "Using \(watts(w))"
    }

    // MARK: Rows

    /// One row of the menu: a title and the value, "CPU — 23%".
    public static func menuTitle(_ reading: SystemReading, _ s: SystemSnapshot) -> String {
        "\(reading.title) — \(menuValue(reading, s))"
    }

    /// The value half of a row, "—" when there is none yet.
    public static func menuValue(_ reading: SystemReading, _ s: SystemSnapshot) -> String {
        switch reading {
        case .cpu:
            return s.cpu.map { percent($0.total) } ?? placeholder
        case .memory:
            guard let m = s.memory else { return placeholder }
            return "\(memory(m.usedBytes)) of \(memory(m.totalBytes))"
        case .temperature:
            guard let t = s.temperature else { return placeholder }
            if let cpu = t.cpu { return "CPU \(temperature(cpu))" }
            if let battery = t.battery { return "battery \(temperature(battery))" }
            return t.hottest.map { "\(temperature($0)) hottest" } ?? placeholder
        case .battery:
            return s.battery.map(batterySummary) ?? placeholder
        case .network:
            guard let n = s.network else { return placeholder }
            return "↓ \(rate(n.downBytesPerSecond))  ↑ \(rate(n.upBytesPerSecond))"
        case .disk:
            return s.disk.map { "\(disk($0.availableBytes)) free" } ?? placeholder
        }
    }

    public static let placeholder = "—"

    /// The per-reading breakdown shown in the row's submenu: label and value pairs, in order.
    public static func details(_ reading: SystemReading, _ s: SystemSnapshot) -> [DetailLine] {
        switch reading {
        case .cpu:
            guard let c = s.cpu else { return [] }
            var lines = [DetailLine("User", percent(c.user)), DetailLine("System", percent(c.system))]
            if c.clusters.count > 1 {
                lines += c.clusters.map { DetailLine($0.kind.title, percent($0.load)) }
            }
            return lines
        case .memory:
            guard let m = s.memory else { return [] }
            var lines = [DetailLine("Pressure", m.pressure.title),
                         DetailLine("App memory", memory(m.appBytes)),
                         DetailLine("Wired", memory(m.wiredBytes)),
                         DetailLine("Compressed", memory(m.compressedBytes)),
                         DetailLine("Cached files", memory(m.cachedBytes))]
            if m.swapTotalBytes > 0 { lines.append(DetailLine("Swap used", memory(m.swapUsedBytes))) }
            return lines
        case .temperature:
            guard let t = s.temperature else { return [] }
            var lines: [DetailLine] = []
            if let v = t.cpu { lines.append(DetailLine("CPU", temperature(v))) }
            if let v = t.battery { lines.append(DetailLine("Battery", temperature(v))) }
            if let v = t.hottest { lines.append(DetailLine("Hottest sensor", temperature(v))) }
            return lines
        case .battery:
            guard let b = s.battery else { return [] }
            var lines = [DetailLine("Charge", "\(b.percent)%")]
            lines.append(DetailLine("Power source", b.isOnAdapter ? "Power adapter" : "Battery"))
            if let flow = batteryFlow(b) { lines.append(DetailLine("Battery", flow)) }
            if b.isOnAdapter, let w = b.inputWatts, w >= 0.25 { lines.append(DetailLine("Mac is drawing", watts(w))) }
            if let w = b.adapterWatts, b.isOnAdapter, w > 0 { lines.append(DetailLine("Adapter", "\(w) W")) }
            if let m = SystemMath.validMinutes(b.minutesToEmpty), !b.isOnAdapter {
                lines.append(DetailLine("Time remaining", duration(minutes: m)))
            }
            if let m = SystemMath.validMinutes(b.minutesToFull), b.isCharging {
                lines.append(DetailLine("Time to full", duration(minutes: m)))
            }
            if let h = b.healthPercent { lines.append(DetailLine("Capacity", "\(h)% of new")) }
            if let c = b.cycleCount { lines.append(DetailLine("Charge cycles", "\(c)")) }
            return lines
        case .network:
            guard let n = s.network else { return [] }
            return [DetailLine("Download", rate(n.downBytesPerSecond)), DetailLine("Upload", rate(n.upBytesPerSecond))]
        case .disk:
            guard let d = s.disk else { return [] }
            return [DetailLine("Free", disk(d.availableBytes)), DetailLine("Total", disk(d.totalBytes)),
                    DetailLine("Used", percent(d.totalBytes == 0 ? 0 : 1 - Double(d.availableBytes) / Double(d.totalBytes)))]
        }
    }
}

/// A label and its value in a reading's breakdown.
public struct DetailLine: Equatable, Sendable {
    public let label: String
    public let value: String
    public init(_ label: String, _ value: String) { self.label = label; self.value = value }
    /// "User — 12%", the way a menu row shows it.
    public var title: String { "\(label) — \(value)" }
}
