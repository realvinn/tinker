import Foundation

/// How worried a reading looks. The app colours a bar or a number from it (never text alone:
/// a tone is also in the tooltip and the accessibility description).
public enum ReadoutTone: String, Equatable, Sendable {
    case normal, caution, critical
}

/// One reading in the menu-bar readout, ready to draw.
public struct ReadoutSegment: Equatable, Sendable {
    public let reading: SystemReading
    /// "CPU", for the text style; nil where the style leaves words out.
    public let label: String?
    /// The number or rate, "12%" or "↓1.2M ↑40K"; nil for a bars-only segment.
    public let text: String?
    /// 0...1 for a bar; nil when there is nothing to fill (no value yet, or a rate).
    public let fraction: Double?
    public let tone: ReadoutTone

    public init(reading: SystemReading, label: String?, text: String?, fraction: Double?, tone: ReadoutTone) {
        self.reading = reading; self.label = label; self.text = text
        self.fraction = fraction; self.tone = tone
    }

    /// Whether drawing `other` would put the same pixels on screen as drawing this one: everything
    /// equal, and a bar's fraction equal once rounded to `barSteps` (the bar's height in device
    /// pixels). The menu-bar readout skips a redraw for it: a status item redraw is a WindowServer
    /// round trip, and on an idle Mac most ticks repeat the last.
    public func drawsSame(as other: ReadoutSegment, barSteps: Int) -> Bool {
        guard reading == other.reading, label == other.label, text == other.text, tone == other.tone else { return false }
        switch (fraction, other.fraction) {
        case (nil, nil): return true
        case let (a?, b?): return (a * Double(barSteps)).rounded() == (b * Double(barSteps)).rounded()
        default: return false
        }
    }
}

extension Array where Element == ReadoutSegment {
    public func drawSame(as other: [ReadoutSegment], barSteps: Int) -> Bool {
        count == other.count && zip(self, other).allSatisfy { $0.drawsSame(as: $1, barSteps: barSteps) }
    }
}

/// The readout layout: which segments, in what order, with what words. Pure; the app turns the
/// segments into an attributed title and a tiny bar image.
public enum SystemReadout {
    /// Segments for `readings` in `SystemReading.allCases` order. With no snapshot value yet a
    /// segment reads "—" with no bar. Pass `snapshot: nil` and `widest: true` for the longest form
    /// each reading can take, which the app measures to reserve the status item's width so the
    /// menu bar does not shuffle as numbers change.
    public static func segments(for readings: Set<SystemReading>, style: ReadoutStyle,
                                snapshot: SystemSnapshot?, widest: Bool = false) -> [ReadoutSegment] {
        SystemReading.allCases.filter { readings.contains($0) }.map { reading in
            let v = widest ? widestValue(reading) : value(reading, snapshot ?? SystemSnapshot())
            switch style {
            case .text:
                return ReadoutSegment(reading: reading, label: reading.shortTitle, text: v.text,
                                      fraction: nil, tone: v.tone)
            case .bars:
                // A rate has no fill: the number is all there is to show.
                if v.fraction == nil && reading == .network {
                    return ReadoutSegment(reading: reading, label: nil, text: v.text, fraction: nil, tone: v.tone)
                }
                return ReadoutSegment(reading: reading, label: nil, text: nil, fraction: v.fraction ?? 0, tone: v.tone)
            case .both:
                return ReadoutSegment(reading: reading, label: nil, text: v.text, fraction: v.fraction, tone: v.tone)
            }
        }
    }

    /// The segments as one line of text, for a plain title, a tooltip or a test:
    /// "CPU 12%  MEM 61%".
    public static func line(_ segments: [ReadoutSegment]) -> String {
        segments.map { [$0.label, $0.text].compactMap { $0 }.joined(separator: " ") }
            .filter { !$0.isEmpty }
            .joined(separator: "  ")
    }

    /// What VoiceOver reads and the tooltip shows: "CPU 12 percent, memory 61 percent".
    public static func spoken(for readings: Set<SystemReading>, snapshot: SystemSnapshot?) -> String {
        let snapshot = snapshot ?? SystemSnapshot()
        return SystemReading.allCases.filter { readings.contains($0) }.map { reading in
            "\(reading.title) \(SystemFormat.menuValue(reading, snapshot))"
        }.joined(separator: ", ")
    }

    // MARK: Values

    struct Value: Equatable {
        var text: String
        var fraction: Double?
        var tone: ReadoutTone
    }

    static func value(_ reading: SystemReading, _ s: SystemSnapshot) -> Value {
        let none = Value(text: SystemFormat.placeholder, fraction: nil, tone: .normal)
        switch reading {
        case .cpu:
            guard let c = s.cpu else { return none }
            return Value(text: SystemFormat.percent(c.total), fraction: clamp(c.total),
                         tone: tone(c.total, caution: 0.7, critical: 0.9))
        case .memory:
            guard let m = s.memory else { return none }
            let tone: ReadoutTone = m.pressure == .critical ? .critical : m.pressure == .warning ? .caution : .normal
            return Value(text: SystemFormat.percent(m.usedFraction), fraction: m.usedFraction, tone: tone)
        case .temperature:
            guard let t = s.temperature, let degrees = t.cpu ?? t.hottest ?? t.battery else { return none }
            return Value(text: "\(Int(degrees.rounded()))°", fraction: clamp((degrees - 30) / 70),
                         tone: tone(degrees, caution: 80, critical: 95))
        case .battery:
            guard let b = s.battery else { return none }
            let low: ReadoutTone = b.isOnAdapter ? .normal : (b.percent <= 10 ? .critical : b.percent <= 20 ? .caution : .normal)
            return Value(text: "\(b.percent)%", fraction: clamp(Double(b.percent) / 100), tone: low)
        case .network:
            guard let n = s.network else { return none }
            return Value(text: "↓\(SystemFormat.compactRate(n.downBytesPerSecond)) ↑\(SystemFormat.compactRate(n.upBytesPerSecond))",
                         fraction: nil, tone: .normal)
        case .disk:
            guard let d = s.disk else { return none }
            let freeFraction = d.totalBytes == 0 ? 1 : Double(d.availableBytes) / Double(d.totalBytes)
            // Free space shrinking is the bad direction, the opposite of the others.
            let tone: ReadoutTone = freeFraction < 0.05 ? .critical : freeFraction < 0.10 ? .caution : .normal
            return Value(text: compactDisk(d.availableBytes), fraction: clamp(1 - freeFraction), tone: tone)
        }
    }

    /// The longest each reading gets, so a reserved width fits every value.
    static func widestValue(_ reading: SystemReading) -> Value {
        switch reading {
        case .cpu, .memory, .battery: return Value(text: "100%", fraction: 1, tone: .normal)
        case .temperature: return Value(text: "100°", fraction: 1, tone: .normal)
        case .network: return Value(text: "↓999M ↑999M", fraction: nil, tone: .normal)
        case .disk: return Value(text: "999G", fraction: 1, tone: .normal)
        }
    }

    /// "34G", "1.2T", "512M": free space in the menu bar's width.
    static func compactDisk(_ bytes: UInt64) -> String {
        let v = Double(bytes)
        if v >= 999.5e9 { return String(format: "%.1fT", locale: Locale(identifier: "en_US_POSIX"), v / 1e12) }
        if v >= 999.5e6 { return "\(Int((v / 1e9).rounded()))G" }
        return "\(Int((v / 1e6).rounded()))M"
    }

    private static func tone(_ v: Double, caution: Double, critical: Double) -> ReadoutTone {
        v >= critical ? .critical : v >= caution ? .caution : .normal
    }

    private static func clamp(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0 }
}
