import AppKit
import TinkerCore
import TouchBarCore

/// The readings you picked from System Monitor (CPU, memory pressure, temperature, battery power,
/// network), compact: a small label over each value, in columns of a fixed width so the bar does
/// not shuffle as numbers change.
///
/// It subscribes to System Monitor's hub (`SystemMonitorToy.hub(in:)`, then `subscribe`) only while
/// the widget runs (the bar is visible) with the toy on, at the interval the item asks for, and
/// holds nothing but that subscription's `CancelHandle`: never the hub, never the toy. Dropping it
/// (suspend, tear-down, the toy switched off) ends the sampling, and with the last subscriber all
/// sampling stops. Values arrive on main from the hub, so nothing here reads a sensor.
final class SystemStatsItem: ToyWidgetItem {
    private struct Column {
        let reading: StatsReading
        let stack: NSStackView
        let top: NSTextField
        let bottom: NSTextField
    }

    private let readings: [StatsReading]
    private let interval: Int
    private var columns: [Column] = []
    private var subscription: CancelHandle?
    private var latest: SystemSnapshot?

    init(identifier: NSTouchBarItem.Identifier, readings: [StatsReading], interval: Int) {
        self.readings = StatsLayout.normalized(readings)
        self.interval = StatsLayout.clampInterval(Double(interval))
        super.init(identifier: identifier, toyID: SystemMonitorToy.descriptor.id,
                   toyName: SystemMonitorToy.descriptor.metadata.name)

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = CGFloat(StatsLayout.columnSpacing)
        row.distribution = .gravityAreas
        row.translatesAutoresizingMaskIntoConstraints = false
        for reading in self.readings {
            let column = makeColumn(for: reading)
            columns.append(column)
        }
        passiveView.addSubview(row)
        NSLayoutConstraint.activate([
            passiveView.widthAnchor.constraint(equalToConstant: CGFloat(StatsLayout.width(self.readings))),
            row.centerXAnchor.constraint(equalTo: passiveView.centerXAnchor),
            row.centerYAnchor.constraint(equalTo: passiveView.centerYAnchor),
        ])
        for column in columns {
            row.addArrangedSubview(column.stack)
        }
        draw(nil)
        setFaceAlpha(1)
        start()
    }

    private func makeColumn(for reading: StatsReading) -> Column {
        let isNetwork = reading == .network
        let top = Self.makeLabel(size: isNetwork ? 10 : 8, weight: isNetwork ? .semibold : .medium)
        let bottom = Self.makeLabel(size: isNetwork ? 10 : 12, weight: .semibold)
        top.textColor = isNetwork ? .white : NSColor(white: 1, alpha: 0.55)
        let stack = NSStackView(views: [top, bottom])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.widthAnchor.constraint(equalToConstant: CGFloat(StatsLayout.columnWidth(reading))).isActive = true
        return Column(reading: reading, stack: stack, top: top, bottom: bottom)
    }

    private static func makeLabel(size: CGFloat, weight: NSFont.Weight) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: size, weight: weight)
        label.alignment = .center
        label.lineBreakMode = .byClipping
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    // MARK: Subscription

    override func bind() {
        guard let manager = ActionDispatcher.toyManager,
              let hub = SystemMonitorToy.hub(in: manager) else { return }
        let wanted = Set(readings.map(Self.systemReading))
        subscription = hub.subscribe(wanted, interval: TimeInterval(interval)) { [weak self] snapshot in
            self?.latest = snapshot
            self?.draw(snapshot)
        }
    }

    override func unbind() {
        subscription?.cancel()
        subscription = nil
        latest = nil
    }

    override func refresh() {
        draw(toyIsOn ? latest : nil)
    }

    /// Battery stands in for power: the widget shows the watts the battery moves, which the
    /// battery reading carries.
    private static func systemReading(_ reading: StatsReading) -> SystemReading {
        switch reading {
        case .cpu: return .cpu
        case .memory: return .memory
        case .temperature: return .temperature
        case .power: return .battery
        case .network: return .network
        }
    }

    // MARK: Look

    private func draw(_ snapshot: SystemSnapshot?) {
        for column in columns {
            let (top, bottom, tone) = Self.text(for: column.reading, snapshot)
            column.top.stringValue = top
            column.bottom.stringValue = bottom
            column.bottom.textColor = Self.color(tone)
            if column.reading == .network { column.top.textColor = Self.color(tone) }
        }
        setFaceAlpha(1)
    }

    /// The two lines of a column, and the tone of its value.
    private static func text(for reading: StatsReading, _ snapshot: SystemSnapshot?) -> (String, String, ReadoutTone) {
        let none = StatsFormat.placeholder
        switch reading {
        case .network:
            guard let rate = snapshot?.network else { return ("↓" + none, "↑" + none, .normal) }
            return ("↓" + SystemFormat.compactRate(rate.downBytesPerSecond),
                    "↑" + SystemFormat.compactRate(rate.upBytesPerSecond), .normal)
        case .power:
            return (reading.label, StatsFormat.power(watts: snapshot?.battery?.batteryWatts), .normal)
        case .cpu, .memory, .temperature:
            // System Monitor's own words and tones for these, so the bar and the menu agree.
            let segment = SystemReadout.segments(for: [systemReading(reading)], style: .text,
                                                 snapshot: snapshot ?? SystemSnapshot()).first
            return (reading.label, segment?.text ?? none, segment?.tone ?? .normal)
        }
    }

    private static func color(_ tone: ReadoutTone) -> NSColor {
        switch tone {
        case .normal: return .white
        case .caution: return .systemOrange
        case .critical: return .systemRed
        }
    }
}
