import AppKit
import Charts
import SwiftUI
import TinkerCore

/// The Dashboard: System Monitor and Agent Usage in full, the part the Tinker panel only glances
/// at. A plain window of cards (no glass of its own: the toolbar is the glass). Every graph shares
/// the panel's marks and colours (`PanelPalette`), and hovering one shows that moment's values.
struct DashboardView: View {
    let model: DashboardModel

    /// What the history graphs cover here: the whole history, five minutes.
    static let span: TimeInterval = SystemHistory.defaultWindow

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                SystemSection(model: model)
                AgentSection(model: model)
            }
            .padding(20)
            .frame(maxWidth: 980)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.top)
    }
}

// MARK: - Building blocks

private struct DashCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.background.secondary))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.separator.opacity(0.5), lineWidth: 0.5))
    }
}

private struct SectionHeading<Trailing: View>: View {
    let title: String
    let symbol: String
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Label(title, systemImage: symbol).font(.title3.weight(.semibold))
            Spacer()
            trailing
        }
    }
}

private struct CardTitle: View {
    let title: String
    var body: some View {
        Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
    }
}

/// The figure a card leads with.
private struct BigValue: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit())
            .contentTransition(.numericText())
    }
}

/// A toy that is off: say so, and offer the switch.
private struct OffCard: View {
    let name: String
    let detail: String
    let turnOn: () -> Void

    var body: some View {
        DashCard {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(name) is off").font(.headline)
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Turn On", action: turnOn)
            }
        }
    }
}

// MARK: - System

private struct SystemSection: View {
    let model: DashboardModel
    @StateBox private var cpuHover: SystemHistory.Sample?
    @StateBox private var memoryHover: SystemHistory.Sample?
    @StateBox private var networkHover: SystemHistory.Sample?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(title: "System", symbol: "gauge.with.dots.needle.50percent") {
                Text("Last 5 minutes").font(.caption).foregroundStyle(.secondary)
            }
            if !model.systemOn {
                OffCard(name: "System Monitor", detail: "Turn it on to see CPU, memory, network, battery and more.") {
                    model.turnOn(SystemMonitorToy.descriptor.id)
                }
            } else {
                let samples = model.recorder?.history.samples ?? []
                let s = model.system
                Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                    GridRow {
                        CPUCard(cpu: s?.cpu, samples: samples, hovered: $cpuHover)
                        MemoryCard(memory: s?.memory, samples: samples, hovered: $memoryHover)
                    }
                    GridRow {
                        NetworkCard(network: s?.network, samples: samples, hovered: $networkHover)
                            .gridCellColumns(2)
                    }
                    GridRow {
                        BatteryCard(battery: s?.battery)
                        HStack(spacing: 12) {
                            TemperatureCard(temperature: s?.temperature)
                            DiskCard(disk: s?.disk)
                        }
                    }
                }
            }
        }
    }
}

/// "12 s ago" for a hovered point, against the newest one.
private func ago(_ sample: SystemHistory.Sample, in samples: [SystemHistory.Sample]) -> String {
    let seconds = Int(((samples.last?.at ?? sample.at) - sample.at).rounded())
    if seconds <= 0 { return "Now" }
    return seconds < 90 ? "\(seconds) s ago" : "\(seconds / 60) min ago"
}

private struct CPUCard: View {
    let cpu: CPULoad?
    let samples: [SystemHistory.Sample]
    @Binding var hovered: SystemHistory.Sample?

    var body: some View {
        DashCard {
            VStack(alignment: .leading, spacing: 8) {
                CardTitle(title: "CPU")
                HStack(alignment: .firstTextBaseline) {
                    BigValue(text: (hovered?.cpu ?? cpu?.total).map(PanelText.percent) ?? "—")
                    Spacer()
                    Text(hovered.map { ago($0, in: samples) } ?? cpu.map { "User \(PanelText.percent($0.user)) · System \(PanelText.percent($0.system))" } ?? "Measuring…")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                PanelSparkline(samples: samples, span: DashboardView.span, value: { $0.cpu }, color: PanelPalette.cpu,
                               showsGrid: true, hovered: $hovered)
                    .frame(height: 110)
                if let clusters = cpu?.clusters, clusters.count > 1 {
                    VStack(spacing: 6) {
                        ForEach(clusters, id: \.kind) { cluster in
                            MeterRow(name: "\(cluster.kind.title) (\(cluster.coreCount))", level: cluster.load,
                                     value: PanelText.percent(cluster.load), color: PanelPalette.cpu)
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct MemoryCard: View {
    let memory: MemoryUsage?
    let samples: [SystemHistory.Sample]
    @Binding var hovered: SystemHistory.Sample?

    var body: some View {
        DashCard {
            VStack(alignment: .leading, spacing: 8) {
                CardTitle(title: "Memory")
                HStack(alignment: .firstTextBaseline) {
                    BigValue(text: (hovered?.memory ?? memory?.usedFraction).map(PanelText.percent) ?? "—")
                    Spacer()
                    if let hovered {
                        Text(ago(hovered, in: samples)).font(.caption).foregroundStyle(.secondary)
                    } else if let memory {
                        Text("\(SystemFormat.memory(memory.usedBytes)) of \(SystemFormat.memory(memory.totalBytes))")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                PanelSparkline(samples: samples, span: DashboardView.span, value: { $0.memory }, color: PanelPalette.memory,
                               showsGrid: true, hovered: $hovered)
                    .frame(height: 110)
                if let memory {
                    MemoryBreakdown(memory: memory)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// What the used memory is made of: one thin segmented bar (app, wired, compressed, in the first
/// three categorical slots, which validate all-pairs) over the whole of memory, and its legend
/// with the amounts. Pressure and swap below, pressure with an icon when it isn't normal.
private struct MemoryBreakdown: View {
    let memory: MemoryUsage

    private var parts: [(name: String, bytes: UInt64, color: Color)] {
        [("App", memory.appBytes, PanelPalette.cpu), ("Wired", memory.wiredBytes, PanelPalette.up),
         ("Compressed", memory.compressedBytes, PanelPalette.down)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                let total = Double(max(memory.totalBytes, 1))
                let shown = parts.filter { $0.bytes > 0 }
                let gaps = CGFloat(max(0, shown.count - 1)) * 2
                HStack(spacing: 2) {
                    ForEach(shown, id: \.name) { part in
                        Capsule().fill(part.color)
                            .frame(width: max(2, (geo.size.width - gaps) * CGFloat(Double(part.bytes) / total)))
                    }
                    Spacer(minLength: 0)
                }
                .background(Capsule().fill(.quaternary))
                .clipShape(Capsule())
            }
            .frame(height: 8)
            .accessibilityHidden(true)
            HStack(spacing: 12) {
                ForEach(parts, id: \.name) { part in
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2).fill(part.color).frame(width: 8, height: 8)
                        Text(part.name).foregroundStyle(.secondary)
                        Text(SystemFormat.memory(part.bytes)).monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.caption)
            HStack(spacing: 12) {
                if memory.pressure != .normal {
                    Label("Pressure: \(memory.pressure.title)", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(memory.pressure == .critical ? PanelPalette.critical : PanelPalette.warning)
                } else {
                    Label("Pressure: Normal", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                }
                Text("Cached \(SystemFormat.memory(memory.cachedBytes))").foregroundStyle(.secondary)
                if memory.swapUsedBytes > 0 {
                    Text("Swap \(SystemFormat.memory(memory.swapUsedBytes))").foregroundStyle(.secondary)
                }
            }
            .font(.caption.monospacedDigit())
        }
    }
}

private struct NetworkCard: View {
    let network: NetworkRate?
    let samples: [SystemHistory.Sample]
    @Binding var hovered: SystemHistory.Sample?

    var body: some View {
        let down = hovered?.down ?? network?.downBytesPerSecond
        let up = hovered?.up ?? network?.upBytesPerSecond
        let peak = samples.reduce(0.0) { max($0, $1.down ?? 0, $1.up ?? 0) }
        DashCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    CardTitle(title: "Network")
                    Spacer()
                    if let hovered {
                        Text(ago(hovered, in: samples)).font(.caption).foregroundStyle(.secondary)
                    } else if peak > 0 {
                        Text("Peak \(SystemFormat.rate(peak))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 24) {
                    RateFigure(name: "Download", arrow: "arrow.down", color: PanelPalette.down, rate: down)
                    RateFigure(name: "Upload", arrow: "arrow.up", color: PanelPalette.up, rate: up)
                    Spacer()
                }
                PanelNetworkChart(samples: samples, span: DashboardView.span, lineWidth: 2, hovered: $hovered)
                    .frame(height: 96)
            }
        }
    }
}

/// A rate as a legend entry and a figure: swatch and name in secondary ink, the value in primary.
private struct RateFigure: View {
    let name: String
    let arrow: String
    let color: Color
    let rate: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: 10, height: 3)
                Label(name, systemImage: arrow).labelStyle(.titleAndIcon)
            }
            .font(.caption).foregroundStyle(.secondary)
            Text(rate.map(SystemFormat.rate) ?? "—")
                .font(.system(size: 20, weight: .semibold, design: .rounded).monospacedDigit())
        }
        .accessibilityElement(children: .combine)
    }
}

/// A named meter on one line: name, thin bar, value.
private struct MeterRow: View {
    let name: String
    let level: Double
    let value: String
    let color: Color

    var body: some View {
        HStack(spacing: 10) {
            Text(name).font(.caption).foregroundStyle(.secondary).frame(width: 130, alignment: .leading)
            PanelMeter(level: level, color: color, height: 6)
            Text(value).font(.caption.monospacedDigit()).frame(width: 40, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct BatteryCard: View {
    let battery: BatteryState?

    var body: some View {
        DashCard {
            VStack(alignment: .leading, spacing: 8) {
                CardTitle(title: "Battery")
                if let b = battery {
                    HStack(alignment: .firstTextBaseline) {
                        BigValue(text: "\(b.percent)%")
                        if b.isCharging {
                            Image(systemName: "bolt.fill").foregroundStyle(.secondary).accessibilityLabel("Charging")
                        }
                        Spacer()
                    }
                    PanelMeter(level: Double(b.percent) / 100, color: PanelPalette.cpu, height: 6, inverted: true)
                    Text(SystemFormat.batterySummary(b).dropFirst("\(b.percent)%".count).trimmingCharacters(in: CharacterSet(charactersIn: ", ")).capitalizedFirst)
                        .font(.callout)
                    VStack(alignment: .leading, spacing: 3) {
                        if let flow = SystemFormat.batteryFlow(b) { Text(flow) }
                        if let health = b.healthPercent { Text("Health \(health)%" + (b.cycleCount.map { " · \($0) cycles" } ?? "")) }
                        if let adapter = b.adapterWatts, b.isOnAdapter { Text("\(adapter) W adapter") }
                    }
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                } else {
                    Text("No battery").foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct TemperatureCard: View {
    let temperature: TemperatureReading?

    var body: some View {
        DashCard {
            VStack(alignment: .leading, spacing: 8) {
                CardTitle(title: "Temperature")
                if let t = temperature, let lead = t.cpu ?? t.hottest {
                    BigValue(text: SystemFormat.temperature(lead))
                    VStack(alignment: .leading, spacing: 3) {
                        if t.cpu != nil { Text("CPU") }
                        if let battery = t.battery { Text("Battery \(SystemFormat.temperature(battery))") }
                        if let hottest = t.hottest, hottest != lead { Text("Hottest \(SystemFormat.temperature(hottest))") }
                    }
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                } else {
                    Text(temperature == nil ? "Reading…" : "No sensors").foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct DiskCard: View {
    let disk: DiskCounters?

    var body: some View {
        DashCard {
            VStack(alignment: .leading, spacing: 8) {
                CardTitle(title: "Disk")
                if let d = disk, d.totalBytes > 0 {
                    let used = 1 - Double(d.availableBytes) / Double(d.totalBytes)
                    BigValue(text: SystemFormat.disk(d.availableBytes))
                    Text("free of \(SystemFormat.disk(d.totalBytes))").font(.caption).foregroundStyle(.secondary)
                    PanelMeter(level: used, color: PanelPalette.memory, height: 6)
                } else {
                    Text("Reading…").foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Agent Usage

private struct AgentSection: View {
    let model: DashboardModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(title: "Agent Usage", symbol: "gauge.with.needle") {
                if model.agentsOn {
                    HStack(spacing: 10) {
                        if let at = model.agentReport?.generatedAt {
                            Text("Updated \(AgentUsageClock.time(at)) · estimated from local logs")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Button { model.refreshAgents() } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.borderless)
                            .help("Refresh now")
                            .accessibilityLabel("Refresh agent usage")
                    }
                }
            }
            if !model.agentsOn {
                OffCard(name: "Agent Usage", detail: "Turn it on to see Claude Code and Codex usage from their local logs.") {
                    model.turnOn(AgentUsageToy.descriptor.id)
                }
            } else if model.agents.isEmpty {
                DashCard {
                    Text(model.agentReport == nil ? "Reading logs…" : "Nothing in the last 7 days.")
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(model.agents, id: \.agent) { AgentCard(report: $0) }
            }
        }
    }
}

private struct AgentCard: View {
    let report: AgentReport
    @StateBox private var hoveredDay: Int?

    var body: some View {
        let color = PanelPalette.agent(report.agent)
        DashCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text(report.agent.toolName).font(.headline)
                    Spacer()
                    if let meter = AgentMeter(report: report) {
                        Text(meter.caption).font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack(alignment: .top, spacing: 20) {
                    PeriodFigure(title: "Today", period: report.today)
                    if let window = report.window, let span = report.windowSpan {
                        PeriodFigure(title: "5-hour window", period: window,
                                     note: "resets \(AgentUsageClock.time(span.end))")
                    }
                    PeriodFigure(title: "Last 7 days", period: report.week)
                    Spacer(minLength: 0)
                }
                if !report.days.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(dayCaption).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Spacer()
                        }
                        PanelDayBars(days: report.days, color: color, hovered: $hoveredDay)
                            .frame(height: 120)
                    }
                }
                if !report.limits.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(Array(report.limits.enumerated()), id: \.offset) { _, limit in
                            MeterRow(name: AgentUsageText.limitName(limit.window), level: limit.isReset ? 0 : limit.percent / 100,
                                     value: limit.isReset ? "reset" : "\(Int(limit.percent.rounded()))%", color: color)
                        }
                    }
                } else if let meter = AgentMeter(report: report) {
                    MeterRow(name: "5-hour window", level: meter.level, value: meter.trailing.replacingOccurrences(of: "resets ", with: ""),
                             color: color)
                }
                if !report.models.isEmpty {
                    ModelTable(models: Array(report.models.prefix(5)))
                }
            }
        }
    }

    private var dayCaption: String {
        if let hoveredDay, report.days.indices.contains(hoveredDay) {
            let day = report.days[hoveredDay]
            var text = "\(day.start.formatted(.dateTime.weekday(.wide).day().month())): \(AgentUsageText.tokens(day.period.usage.fresh)) tokens"
            if let estimate = AgentUsageText.estimate(day.period) { text += " · \(estimate)" }
            return text
        }
        return "Tokens per day (input, output and cache writes)"
    }
}

private struct PeriodFigure: View {
    let title: String
    let period: PeriodUsage
    var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(AgentUsageText.tokens(period.usage.fresh))
                .font(.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit())
            Text([AgentUsageText.estimate(period), note].compactMap { $0 }.joined(separator: " · "))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The busiest models over seven days: a small table, since five rows of names and two numbers
/// read better as rows than as more colours.
private struct ModelTable: View {
    let models: [ModelUsage]

    var body: some View {
        let top = Double(models.map(\.week.usage.fresh).max() ?? 1)
        VStack(alignment: .leading, spacing: 6) {
            Text("By model, last 7 days").font(.caption).foregroundStyle(.secondary)
            ForEach(models, id: \.model) { model in
                HStack(spacing: 10) {
                    Text(model.model).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                        .frame(width: 180, alignment: .leading)
                    GeometryReader { geo in
                        Capsule().fill(.quaternary)
                            .overlay(alignment: .leading) {
                                Capsule().fill(.secondary)
                                    .frame(width: max(4, geo.size.width * Double(model.week.usage.fresh) / max(top, 1)))
                            }
                    }
                    .frame(height: 4)
                    .accessibilityHidden(true)
                    Text(AgentUsageText.tokens(model.week.usage.fresh)).font(.caption.monospacedDigit())
                        .frame(width: 56, alignment: .trailing)
                    Text(AgentUsageText.estimate(model.week) ?? "—").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .frame(width: 70, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
