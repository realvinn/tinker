import Foundation

/// How the menu-bar readout draws its readings.
public enum ReadoutStyle: String, CaseIterable, Sendable {
    /// "CPU 12%  MEM 61%".
    case text
    /// A tiny bar per reading, no words (network has no fill to show, so it stays text).
    case bars
    /// A tiny bar and its number, no label: "▮ 12%  ▮ 61%".
    case both

    public var title: String {
        switch self { case .text: return "Text"; case .bars: return "Bars"; case .both: return "Bars and numbers" }
    }
}

/// System Monitor's saved choices, on disk (`SystemMonitorSettingsStore`) so they stay editable
/// while the toy is off. The menu-bar readout is off by default; the graphs' history is on, and is
/// why the toy declares itself `periodic`.
public struct SystemMonitorSettings: Equatable, Sendable {
    public static let minRefreshSeconds = 2
    public static let maxRefreshSeconds = 60
    public static let defaultRefreshSeconds = 5
    public static let defaultReadings: Set<SystemReading> = [.cpu, .memory]

    public var showsInMenuBar: Bool
    /// What the readout shows, drawn in `SystemReading.allCases` order. Never empty: an empty
    /// choice falls back to the default, so turning the readout on never shows a blank item.
    public var menuBarReadings: Set<SystemReading>
    public var style: ReadoutStyle
    /// How often the readout refreshes while it is on, `minRefreshSeconds` to `maxRefreshSeconds`.
    public var refreshSeconds: Int
    /// Read CPU, memory and network every `historySeconds` in the background, so the panel's and
    /// the Dashboard's graphs have the last few minutes when they open. On by default; off, the
    /// graphs start when they are opened.
    public var keepsHistory: Bool
    public static let historySeconds = 5

    public init(showsInMenuBar: Bool = false,
                menuBarReadings: Set<SystemReading> = SystemMonitorSettings.defaultReadings,
                style: ReadoutStyle = .text,
                refreshSeconds: Int = SystemMonitorSettings.defaultRefreshSeconds,
                keepsHistory: Bool = true) {
        self.showsInMenuBar = showsInMenuBar
        self.keepsHistory = keepsHistory
        self.menuBarReadings = menuBarReadings.isEmpty ? Self.defaultReadings : menuBarReadings
        self.style = style
        self.refreshSeconds = min(max(refreshSeconds, Self.minRefreshSeconds), Self.maxRefreshSeconds)
    }

    /// The readout's readings in drawing order.
    public var orderedMenuBarReadings: [SystemReading] {
        SystemReading.allCases.filter { menuBarReadings.contains($0) }
    }
}

/// Persists `SystemMonitorSettings` through the `KeyValueStore` seam, under `system-monitor.*`. A
/// missing or unreadable value falls back to its default and an out-of-range one is clamped.
public final class SystemMonitorSettingsStore {
    private let store: KeyValueStore
    public init(store: KeyValueStore) { self.store = store }

    static let enabledKey = "system-monitor.menuBar.enabled"
    static let readingsKey = "system-monitor.menuBar.readings"
    static let styleKey = "system-monitor.menuBar.style"
    static let refreshKey = "system-monitor.menuBar.refreshSeconds"
    static let historyKey = "system-monitor.history.enabled"

    public func load() -> SystemMonitorSettings {
        let d = SystemMonitorSettings()
        let readings = store.string(forKey: Self.readingsKey).map { raw in
            Set(raw.split(separator: ",").compactMap { SystemReading(rawValue: String($0)) })
        }
        return SystemMonitorSettings(
            showsInMenuBar: store.bool(forKey: Self.enabledKey) ?? d.showsInMenuBar,
            menuBarReadings: readings ?? d.menuBarReadings,
            style: store.string(forKey: Self.styleKey).flatMap(ReadoutStyle.init(rawValue:)) ?? d.style,
            refreshSeconds: store.float(forKey: Self.refreshKey).map { $0.isFinite ? Int($0.rounded()) : d.refreshSeconds }
                ?? d.refreshSeconds,
            keepsHistory: store.bool(forKey: Self.historyKey) ?? d.keepsHistory)
    }

    public func save(_ settings: SystemMonitorSettings) {
        store.setBool(settings.showsInMenuBar, forKey: Self.enabledKey)
        store.setString(settings.orderedMenuBarReadings.map(\.rawValue).joined(separator: ","), forKey: Self.readingsKey)
        store.setString(settings.style.rawValue, forKey: Self.styleKey)
        store.setFloat(Float(settings.refreshSeconds), forKey: Self.refreshKey)
        store.setBool(settings.keepsHistory, forKey: Self.historyKey)
    }
}
