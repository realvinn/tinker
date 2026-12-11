import AppKit
import SwiftUI
import TinkerCore

/// What the panel's buttons do beyond the model: the window controller supplies them.
struct TinkerPanelActions {
    /// Pops `items` as a menu at the pointer. `closesPanel`: close once something is chosen.
    var popMenu: (_ items: [NSMenuItem], _ closesPanel: Bool) -> Void
    /// The full Tinker menu, every toy's rows and the Toys switches, as it was before the panel.
    var showAllControls: () -> Void
    var openSettings: () -> Void
    var openDashboard: () -> Void
    var quit: () -> Void
    /// The content's natural size changed: the window follows it, keeping its top edge.
    var sizeChanged: (CGSize) -> Void
    var maxHeight: CGFloat
}

/// The Tinker panel: Control Center's layout for Tinker's toys, kept small enough to need no
/// scrolling. Top to bottom: a header, anything running that no tile shows, Sound, the toys as
/// tiles, then a glance at System Monitor and Agent Usage with small graphs; a click on the glance
/// opens the Dashboard, where the graphs are in full. A section whose toy is off is not there.
///
/// One untinted Liquid Glass shape for the whole panel (a small floating overlay, so explicit glass
/// is right; Support/Glass.swift). Nothing glass inside it: the cards are plain fills.
///
/// The window decides the size: the content reports its natural height (`sizeChanged`), the
/// controller sizes the window to it (up to the screen), and this fills the window. Only on a
/// screen too short for it does it scroll.
///
/// The Mixer is a second page of the same panel (`MixerPage`): the Sound card's Mixer button swaps
/// the tiles for it, and its back button, or Esc, swaps them back. It is the same window, so
/// nothing closes or opens elsewhere.
struct TinkerPanelView: View {
    let model: TinkerPanelModel
    let actions: TinkerPanelActions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let width: CGFloat = 360
    /// The glass's corner radius; the window clips to it (`TinkerPanelController.show`).
    static let cornerRadius: CGFloat = 24

    var body: some View {
        ZStack(alignment: .top) {
            if model.page == .mixer, let mixer = model.mixer {
                scrolling { MixerPage(state: mixer, model: model, actions: actions) }
                    .transition(.opacity)
            } else {
                scrolling { content }
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: model.page)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
    }

    /// A page in the panel's scroll view, reporting its height to the window. Each page has its
    /// own scroll view, so one always opens at its top.
    private func scrolling<Page: View>(@ViewBuilder _ page: () -> Page) -> some View {
        ScrollView(.vertical) {
            page()
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                    actions.sizeChanged(CGSize(width: Self.width, height: height))
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.never)
        .defaultScrollAnchor(.top)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeader(actions: actions)
            if !model.statuses.isEmpty {
                VStack(spacing: 6) {
                    ForEach(model.statuses) { StatusRow(status: $0) }
                }
            }
            if let sound = model.sound {
                SoundCard(sound: sound, model: model, actions: actions)
            }
            if !model.pills.isEmpty {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(model.pills) { PillTile(tile: $0, model: model, actions: actions) }
                }
            }
            if !model.compacts.isEmpty {
                PanelCard(padding: 8) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 5), spacing: 8) {
                        ForEach(model.compacts) { CompactTile(tile: $0, model: model, actions: actions) }
                    }
                }
            }
            if model.recorder != nil || model.agentUsageOn {
                GlanceCard(model: model, actions: actions)
            }
        }
        .padding(12)
        .frame(width: Self.width)
    }
}

// MARK: - Building blocks

/// A plain rounded fill: the panel's card. Never glass (the panel is the glass).
struct PanelCard<Content: View>: View {
    var padding: CGFloat = 12
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(PanelInk.card))
    }
}

/// The panel's neutral fills, chosen per appearance so a card reads on the glass in both modes.
enum PanelInk {
    static let card = PanelPalette.adaptiveAlpha(light: (0xFFFFFF, 0.55), dark: (0xFFFFFF, 0.07))
    static let well = PanelPalette.adaptiveAlpha(light: (0x000000, 0.08), dark: (0xFFFFFF, 0.10))
    static let sliderFill = PanelPalette.adaptiveAlpha(light: (0xFFFFFF, 1), dark: (0xFFFFFF, 0.92))
    static let sliderTrack = PanelPalette.adaptiveAlpha(light: (0x000000, 0.12), dark: (0xFFFFFF, 0.14))
}

extension PanelPalette {
    static func adaptiveAlpha(light: (UInt32, CGFloat), dark: (UInt32, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let (hex, alpha) = isDark ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
        })
    }
}

/// Dims a little while pressed, as Control Center's tiles do.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.7 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Header

private struct PanelHeader: View {
    let actions: TinkerPanelActions

    var body: some View {
        HStack(spacing: 8) {
            appIcon.accessibilityHidden(true)
            Text("Tinker").font(.system(size: 15, weight: .semibold))
            Spacer()
            HeaderButton(symbol: "chart.xyaxis.line", help: "Dashboard", action: actions.openDashboard)
            HeaderButton(symbol: "list.bullet", help: "All Controls", action: actions.showAllControls)
            HeaderButton(symbol: "gearshape", help: "Settings", action: actions.openSettings)
            HeaderButton(symbol: "power", help: "Quit Tinker", action: actions.quit)
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }

    /// The app's own icon (the chrome spanner), as in the Dock. A build run outside its bundle has
    /// none, and shows a symbol instead.
    @ViewBuilder private var appIcon: some View {
        if Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") != nil, let icon = NSApp.applicationIconImage {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: 26, height: 26)
        } else {
            Image(systemName: "wrench.adjustable.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.accentColor.gradient))
        }
    }
}

private struct HeaderButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @StateBox private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 26, height: 26)
                .background(Circle().fill(hovering ? PanelInk.well : .clear))
        }
        .buttonStyle(PressStyle())
        .foregroundStyle(.secondary)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: - Status

private struct StatusRow: View {
    let status: TinkerPanelModel.Status

    var body: some View {
        HStack(spacing: 10) {
            ToyIdentityTile(id: status.toyID, symbol: status.symbol, size: 26)
            Text(status.text)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(status.action, action: status.run)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(ToyIdentityColor.color(for: status.toyID))
                .accessibilityLabel("\(status.action): \(status.text)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(PanelInk.card))
    }

}

// MARK: - Tiles

@MainActor
private func perform(_ tile: TinkerPanelModel.Tile, model: TinkerPanelModel, actions: TinkerPanelActions) {
    switch tile.tap {
    case .run(let run, let closes):
        if closes {
            model.closePanel()
            DispatchQueue.main.async { run() }
        } else {
            run()
            model.scheduleRebuild()
        }
    case .menu(let rows, let closes):
        actions.popMenu(rows(), closes)
    }
}

/// Control Center's two-wide module: a round icon that fills with the toy's colour while it runs,
/// its name and what it is doing.
private struct PillTile: View {
    let tile: TinkerPanelModel.Tile
    let model: TinkerPanelModel
    let actions: TinkerPanelActions
    @StateBox private var hovering = false

    var body: some View {
        Button { perform(tile, model: model, actions: actions) } label: {
            HStack(spacing: 9) {
                ZStack {
                    Circle().fill(tile.isActive ? AnyShapeStyle(ToyIdentityColor.color(for: tile.id).gradient)
                                                : AnyShapeStyle(PanelInk.well))
                    Image(systemName: tile.symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tile.isActive ? Color.white : Color.primary)
                }
                .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tile.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    if let subtitle = tile.subtitle {
                        Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(7)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(PanelInk.card)
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.05 : 0))))
        }
        .buttonStyle(PressStyle())
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(tile.title)
        .accessibilityValue(tile.subtitle ?? "")
        .accessibilityAddTraits(tile.isActive ? .isSelected : [])
    }

    private var help: String {
        switch tile.tap {
        case .run: return tile.isActive ? "Click to stop" : (tile.subtitle ?? tile.title)
        case .menu: return "Options for \(tile.title)"
        }
    }
}

/// Control Center's small module: a round icon with a one-word label under it.
private struct CompactTile: View {
    let tile: TinkerPanelModel.Tile
    let model: TinkerPanelModel
    let actions: TinkerPanelActions
    @StateBox private var hovering = false

    var body: some View {
        Button { perform(tile, model: model, actions: actions) } label: {
            VStack(spacing: 4) {
                ZStack {
                    Circle().fill(tile.isActive ? AnyShapeStyle(ToyIdentityColor.color(for: tile.id).gradient)
                                                : AnyShapeStyle(PanelInk.well))
                    Circle().fill(Color.primary.opacity(hovering && !tile.isActive ? 0.06 : 0))
                    Image(systemName: tile.symbol)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(tile.isActive ? Color.white : Color.primary)
                }
                .frame(width: 36, height: 36)
                Text(tile.title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PressStyle())
        .onHover { hovering = $0 }
        .help(tile.subtitle ?? tile.title)
        .accessibilityLabel(tile.title)
        .accessibilityHint(tile.subtitle ?? "")
    }
}

// MARK: - Glance

/// System Monitor and Agent Usage at a glance: three small graphs and a line per agent. The whole
/// card is one button to the Dashboard, where they are in full.
private struct GlanceCard: View {
    let model: TinkerPanelModel
    let actions: TinkerPanelActions
    @StateBox private var hovering = false

    /// What the small graphs cover: two minutes, enough to see a trend, short enough to read.
    static let span: TimeInterval = 120

    var body: some View {
        Button(action: actions.openDashboard) {
            VStack(alignment: .leading, spacing: 8) {
                if let recorder = model.recorder {
                    let samples = recorder.history.recent(Self.span)
                    HStack(spacing: 6) {
                        GlanceStat(title: "CPU", value: model.system?.cpu.map { PanelText.percent($0.total) } ?? "—",
                                   samples: samples, pick: \.cpu, color: PanelPalette.cpu)
                        GlanceStat(title: "Memory", value: model.system?.memory.map { PanelText.percent($0.usedFraction) } ?? "—",
                                   samples: samples, pick: \.memory, color: PanelPalette.memory)
                        GlanceNetwork(network: model.system?.network, samples: samples)
                    }
                }
                if model.agentUsageOn {
                    if model.agents.isEmpty {
                        Text(model.agentRefreshing || model.agentGeneratedAt == nil ? "Agent Usage · reading logs…"
                                                                                     : "Agent Usage · nothing in the last 7 days")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 8) {
                            ForEach(model.agents, id: \.agent) { AgentGlanceRow(report: $0) }
                        }
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(PanelInk.card)
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.04 : 0))))
        }
        .buttonStyle(PressStyle())
        .onHover { hovering = $0 }
        .help("Open the Dashboard")
        .accessibilityHint("Opens the Dashboard with the full graphs.")
    }
}

private struct GlanceStat: View {
    let title: String
    let value: String
    let samples: [SystemHistory.Sample]
    let pick: KeyPath<SystemHistory.Sample, Double?>
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(title).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(value).font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText())
            }
            PanelSparkline(samples: samples, span: GlanceCard.span, value: { $0[keyPath: pick] }, color: color)
                .frame(height: 24)
        }
        .padding(8)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(PanelInk.well.opacity(0.6)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }
}

private struct GlanceNetwork: View {
    let network: NetworkRate?
    let samples: [SystemHistory.Sample]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Tight: the arrows, in the series colours, are the legend; the numbers stay in the text ink.
            HStack(spacing: 5) {
                RateLabel(color: PanelPalette.down, arrow: "arrow.down", rate: network?.downBytesPerSecond,
                          name: "Download", compact: true)
                Spacer(minLength: 0)
                RateLabel(color: PanelPalette.up, arrow: "arrow.up", rate: network?.upBytesPerSecond,
                          name: "Upload", compact: true)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            PanelNetworkChart(samples: samples, span: GlanceCard.span)
                .frame(height: 24)
        }
        .padding(8)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(PanelInk.well.opacity(0.6)))
    }
}

/// A coloured swatch (identity), the arrow and the value in the text ink: the value is never
/// drawn in the series colour.
struct RateLabel: View {
    let color: Color
    let arrow: String
    let rate: Double?
    let name: String
    var size: CGFloat = 10.5
    /// No swatch: the arrow carries the series colour instead (for the narrow glance).
    var compact = false

    var body: some View {
        HStack(spacing: compact ? 2 : 3) {
            if !compact {
                RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: 7, height: 3)
            }
            Image(systemName: arrow).font(.system(size: size * 0.75, weight: .heavy))
                .foregroundStyle(compact ? AnyShapeStyle(color) : AnyShapeStyle(.secondary))
            Text(rate.map(SystemFormat.compactRate) ?? "—")
                .font(.system(size: size, weight: .medium).monospacedDigit())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(rate.map(SystemFormat.rate) ?? "Measuring")
    }
}

/// One agent in a line: name, today's tokens and estimate, seven tiny bars, and its live limit or
/// current 5-hour window as a thin meter under it.
private struct AgentGlanceRow: View {
    let report: AgentReport

    var body: some View {
        let color = PanelPalette.agent(report.agent)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(report.agent.toolName).font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 4)
                Text("\(AgentUsageText.tokens(report.today.usage.fresh)) today")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                if let estimate = AgentUsageText.estimate(report.today) {
                    Text(estimate).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
                }
                if !report.days.isEmpty {
                    PanelDayBars(days: report.days, color: color, compact: true)
                        .frame(width: 52, height: 16)
                }
            }
            if let meter = AgentMeter(report: report) {
                HStack(spacing: 8) {
                    PanelMeter(level: meter.level, color: color, height: 4)
                    Text(meter.short).font(.system(size: 9.5).monospacedDigit()).foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// An agent's live limit, or else its current 5-hour window's time used, as a meter.
struct AgentMeter {
    let level: Double
    /// "5-hour 62%", "Window · resets 4:00".
    let short: String
    let caption: String
    let trailing: String

    init?(report: AgentReport, now: Date = Date()) {
        if let limit = report.liveLimit {
            level = limit.percent / 100
            let reset = AgentUsageClock.time(limit.window.resetsAt)
            short = "\(limit.window.lengthLabel) \(Int(limit.percent.rounded()))% · \(reset)"
            caption = AgentUsageText.limitName(limit.window)
            trailing = "\(Int(limit.percent.rounded()))% used · resets \(reset)"
        } else if let span = report.windowSpan, let window = report.window {
            let total = span.end.timeIntervalSince(span.start)
            level = total > 0 ? min(1, max(0, now.timeIntervalSince(span.start) / total)) : 0
            let reset = AgentUsageClock.time(span.end)
            short = "5-hour window · resets \(reset)"
            caption = "5-hour window · \(AgentUsageText.tokens(window.usage.fresh)) tokens"
            trailing = "resets \(reset)"
        } else {
            return nil
        }
    }
}
