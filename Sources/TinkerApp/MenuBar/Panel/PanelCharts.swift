import AppKit
import Charts
import SwiftUI
import TinkerCore

/// The panel's chart colours: categorical slots from the dataviz reference palette, each with its
/// own step for the dark surface (selected, not flipped), validated as a set with
/// `validate_palette.js` (network down/up: CVD ΔE 9.2 light, 9.4 dark). The light aqua sits under
/// 3:1 on a light surface, so the network chart always carries its values as visible labels.
/// Text never wears these: values and labels stay in the primary and secondary inks.
enum PanelPalette {
    static let cpu = adaptive(light: 0x2A78D6, dark: 0x3987E5)        // slot 1, blue
    static let memory = adaptive(light: 0x6250D6, dark: 0x9085E9)     // slot 7, violet
    static let down = adaptive(light: 0x1BAF7A, dark: 0x199E70)       // slot 3, aqua
    static let up = adaptive(light: 0xEB6834, dark: 0xD95926)         // slot 2, orange
    /// The status palette, fixed in both modes and kept apart from the series hues: a meter past
    /// 75% turns warning, past 90% critical. Always beside a printed percentage, never alone.
    static let warning = adaptive(light: 0xFAB219, dark: 0xFAB219)
    static let critical = adaptive(light: 0xD03B3B, dark: 0xD03B3B)

    static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return color(isDark ? dark : light)
        })
    }

    private static func color(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    /// An agent's identity colour: Claude in slot 2 (orange), Codex in slot 3 (aqua).
    static func agent(_ agent: AgentKind) -> Color { agent == .claude ? up : down }

    /// A meter's fill for a 0...1 level: the series hue until 75%, then warning, then critical.
    static func meter(_ level: Double, base: Color) -> Color {
        level >= 0.9 ? critical : level >= 0.75 ? warning : base
    }
}

// MARK: - Sparkline

/// One value over the last `span` seconds, as a thin line over a soft fill, 0...1 on a fixed scale
/// so 40% always looks like 40%. The window is fixed in time, so a young history fills from the
/// right instead of stretching a few points across the width. No axes in the small form (the stat
/// beside it carries the number); the Dashboard's adds recessive gridlines at 25/50/75%. With a
/// `hovered` binding, hovering marks a moment and hands it to the stat to show.
struct PanelSparkline: View {
    let samples: [SystemHistory.Sample]
    let span: TimeInterval
    let value: (SystemHistory.Sample) -> Double?
    let color: Color
    var showsGrid = false
    var hovered: Binding<SystemHistory.Sample?>?

    var body: some View {
        let points = samples.compactMap { s in value(s).map { (s.at, min(1, max(0, $0))) } }
        let mark = hovered?.wrappedValue
        Chart {
            ForEach(points, id: \.0) { point in
                AreaMark(x: .value("Time", point.0), yStart: .value("Base", 0), yEnd: .value("Value", point.1))
                    .foregroundStyle(LinearGradient(colors: [color.opacity(0.30), color.opacity(0.03)],
                                                    startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.monotone)
                LineMark(x: .value("Time", point.0), y: .value("Value", point.1))
                    .foregroundStyle(color)
                    .lineStyle(StrokeStyle(lineWidth: showsGrid ? 2 : 1.5, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)
            }
            if let mark, let v = value(mark) {
                RuleMark(x: .value("Time", mark.at))
                    .foregroundStyle(.secondary.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                PointMark(x: .value("Time", mark.at), y: .value("Value", min(1, max(0, v))))
                    .foregroundStyle(color)
                    .symbolSize(48)
            }
        }
        .chartXScale(domain: PanelTimeDomain.domain(samples, span: span))
        .chartYScale(domain: 0...1)
        .chartXAxis(.hidden)
        .chartYAxis {
            if showsGrid {
                AxisMarks(position: .trailing, values: [0, 0.5, 1]) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3])).foregroundStyle(.quaternary)
                    AxisValueLabel {
                        if let v = value.as(Double.self) {
                            Text(PanelText.percent(v)).font(.system(size: 9)).foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .chartPlotStyle { $0.clipped() }
        .chartOverlay { proxy in
            if let hovered {
                PanelHover(proxy: proxy) { t in
                    hovered.wrappedValue = t.flatMap { t in
                        samples.filter { value($0) != nil }.min { abs($0.at - t) < abs($1.at - t) }
                    }
                }
            }
        }
        .accessibilityHidden(true)   // the stat beside it reads the value
    }
}

/// The time window every history graph shares: the last `span` seconds up to the newest point.
enum PanelTimeDomain {
    static func domain(_ samples: [SystemHistory.Sample], span: TimeInterval) -> ClosedRange<TimeInterval> {
        let last = samples.last?.at ?? span
        return (last - span)...last
    }
}

/// A clear layer over a chart that turns the pointer's x into the chart's time; nil when it leaves.
struct PanelHover: View {
    let proxy: ChartProxy
    let onChange: (TimeInterval?) -> Void

    var body: some View {
        Rectangle().fill(.clear).contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    onChange(proxy.value(atX: location.x))
                case .ended:
                    onChange(nil)
                }
            }
    }
}

// MARK: - Network

/// Download as a soft area, upload as a line, on one shared scale (`SystemHistory.networkPeak` of
/// the points shown): one axis, never two. Down and up are told apart by hue, by mark (area
/// against line) and by the labelled values beside the chart.
struct PanelNetworkChart: View {
    let samples: [SystemHistory.Sample]
    let span: TimeInterval
    var lineWidth: CGFloat = 1.5
    var hovered: Binding<SystemHistory.Sample?>?

    var body: some View {
        let domain = PanelTimeDomain.domain(samples, span: span)
        let shown = samples.filter { $0.at >= domain.lowerBound }
        let peak = SystemHistory.networkPeak(shown)
        let mark = hovered?.wrappedValue
        Chart {
            ForEach(shown.filter { $0.down != nil }, id: \.at) { s in
                AreaMark(x: .value("Time", s.at), yStart: .value("Base", 0),
                         yEnd: .value("Download", (s.down ?? 0) / peak), series: .value("Series", "Download"))
                    .foregroundStyle(LinearGradient(colors: [PanelPalette.down.opacity(0.38), PanelPalette.down.opacity(0.04)],
                                                    startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.monotone)
                LineMark(x: .value("Time", s.at), y: .value("Download", (s.down ?? 0) / peak),
                         series: .value("Series", "Download"))
                    .foregroundStyle(PanelPalette.down)
                    .lineStyle(StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .interpolationMethod(.monotone)
            }
            ForEach(shown.filter { $0.up != nil }, id: \.at) { s in
                LineMark(x: .value("Time", s.at), y: .value("Upload", (s.up ?? 0) / peak),
                         series: .value("Series", "Upload"))
                    .foregroundStyle(PanelPalette.up)
                    .lineStyle(StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .interpolationMethod(.monotone)
            }
            if let mark {
                RuleMark(x: .value("Time", mark.at))
                    .foregroundStyle(.secondary.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1))
            }
        }
        .chartXScale(domain: domain)
        .chartYScale(domain: 0...1.05)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .chartPlotStyle { $0.clipped() }
        .chartOverlay { proxy in
            if let hovered {
                PanelHover(proxy: proxy) { t in
                    hovered.wrappedValue = t.flatMap { t in
                        shown.filter { $0.down != nil }.min { abs($0.at - t) < abs($1.at - t) }
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Seven days

/// Seven bars, one per calendar day, today in the series hue and the six before it in a recessive
/// tint of it: the eye goes to today, the rest is context. Bars have 4 pt rounded tops (2 pt in
/// the compact form) and sit on the baseline. The x axis is categorical (one key per day), so each
/// bar has a band to fill. With a `hovered` binding, hovering a bar hands its index to the caller.
struct PanelDayBars: View {
    let days: [DayUsage]
    let color: Color
    var compact = false
    var hovered: Binding<Int?>?

    var body: some View {
        let values = days.map { Double($0.period.usage.fresh) }
        let top = max(values.max() ?? 0, 1)
        let keys = days.indices.map { "d\($0)" }
        Chart {
            ForEach(days.indices, id: \.self) { index in
                BarMark(x: .value("Day", keys[index]), y: .value("Tokens", max(values[index] / top, values[index] > 0 ? 0.02 : 0)),
                        width: .ratio(compact ? 0.7 : 0.6))
                    .foregroundStyle(barColor(index))
                    .cornerRadius(compact ? 1.5 : 4, style: .continuous)
            }
        }
        .chartXScale(domain: keys)
        .chartYScale(domain: 0...1)
        .chartYAxis(.hidden)
        .chartXAxis {
            if !compact {
                AxisMarks(values: keys) { value in
                    AxisValueLabel(centered: true) {
                        if let key = value.as(String.self), let index = keys.firstIndex(of: key) {
                            Text(index == days.count - 1 ? "Today" : PanelText.dayLetter(days[index].start, long: true))
                                .font(.system(size: 9.5, weight: index == days.count - 1 ? .semibold : .regular))
                                .foregroundStyle(index == days.count - 1 ? .primary : .secondary)
                        }
                    }
                }
            }
        }
        .chartLegend(.hidden)
        .chartOverlay { proxy in
            if let hovered {
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            let key: String? = proxy.value(atX: location.x)
                            hovered.wrappedValue = key.flatMap { keys.firstIndex(of: $0) }
                        case .ended:
                            hovered.wrappedValue = nil
                        }
                    }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Last seven days")
        .accessibilityValue(days.map { "\(PanelText.dayLetter($0.start, long: true)): \(AgentUsageText.tokens($0.period.usage.fresh))" }
            .joined(separator: ", "))
    }

    private func barColor(_ index: Int) -> Color {
        if let hovered = hovered?.wrappedValue { return index == hovered ? color : color.opacity(0.3) }
        return index == days.count - 1 ? color : color.opacity(0.4)
    }
}

// MARK: - Meter

/// A single ratio against its limit: a thin rounded track in a light step of the fill's hue, the
/// fill carrying severity (`PanelPalette.meter`).
struct PanelMeter: View {
    let level: Double
    let color: Color
    var height: CGFloat = 6
    /// For a level where low is the problem (a battery): warning at 20%, critical at 10%.
    var inverted = false

    var body: some View {
        GeometryReader { geo in
            let fill = inverted ? PanelPalette.meter(level <= 0.1 ? 0.95 : level <= 0.2 ? 0.8 : 0, base: color)
                                : PanelPalette.meter(level, base: color)
            ZStack(alignment: .leading) {
                Capsule().fill(fill.opacity(0.18))
                Capsule().fill(fill)
                    .frame(width: max(height, geo.size.width * min(1, max(0, level))))
                    .opacity(level > 0 ? 1 : 0)
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}
