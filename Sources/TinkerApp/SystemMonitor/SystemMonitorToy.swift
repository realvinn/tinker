import AppKit
import SwiftUI
import TinkerCore

/// System Monitor toy: what the Mac is doing (CPU, memory, temperature, battery and power, network,
/// disk) in the Tinker panel's glance strip and the Dashboard's graphs, the Tinker menu's System
/// section, optionally in a menu-bar readout of its own, and, for a Touch Bar widget, through `hub`.
///
/// - The graphs' history (`recorder`): while the toy is on and its setting allows it (on by
///   default), CPU, memory and network are read every 5 s, the three cheap readings (well under a
///   millisecond each; never temperature or disk), so a graph has the last few minutes the moment
///   it opens. It sleeps while nobody could be looking (`Presence.userPresent`), like the readout.
///   This is why the descriptor says `.periodic`: a graph that starts empty every time it is
///   opened told nothing.
///
/// - The Tinker menu's rows update live while the menu is open: they subscribe when it opens and
///   cancel when it closes (`menuWillOpen` / `menuDidClose`).
/// - The menu-bar readout is off by default. Switched on in Settings it holds one subscription at
///   the chosen interval (default 5 s, never under 2 s), which is the toy's only cost at rest, so
///   the descriptor says `.idle` (the readout is a choice made on its page, and the page says so
///   plainly) and the toy runs nothing until it is made.
/// - A widget takes a subscription from `SystemMonitorToy.hub(in:)` while the bar is visible.
///
/// Nothing is kept past `deactivate()`: the readout item, the menu's subscription and the hub with
/// its queue and sampler all go, and the sampler has already stopped itself with its last
/// subscriber.
@MainActor
final class SystemMonitorToy: NSObject, @preconcurrency Toy, @preconcurrency ToyMenuProviding,
                              @preconcurrency ToyViewProviding {
    nonisolated static let descriptor = ToyDescriptor(
        metadata: ToyMetadata(id: "system-monitor", name: "System Monitor", symbol: "gauge.with.dots.needle.50percent",
                              summary: "CPU, memory, temperature, battery, network and disk, with graphs of the last few minutes."),
        restCost: .periodic)
    var isEnabled = false

    /// Set by the shell: opens Settings, from the menu-bar readout's menu.
    var openSettings: (() -> Void)?

    /// The live toy's hub: how a widget subscribes. Nil while the toy is off.
    private(set) var hub: SystemMonitorHub?
    private var menu: SystemMonitorMenu?
    private var readout: MenuBarReadout?
    private let settingsStore = SystemMonitorSettingsStore(store: DefaultsStore())
    /// The last few minutes of CPU, memory and network, for the panel and the Dashboard. Anything
    /// that subscribes faster while it is open (they do, at 1 s) records into it too.
    let recorder = SystemHistoryRecorder()
    private var historySubscription: CancelHandle?
    private var presence: CancelHandle?
    private var userPresent = true
    private var keepsHistory = false

    /// The hub of System Monitor if it is switched on. A widget calls this when it appears and
    /// shows nothing (or its off state) when it returns nil; it must not keep the hub, only the
    /// subscription it takes.
    static func hub(in manager: ToyManager) -> SystemMonitorHub? {
        (manager.toy(id: descriptor.id) as? SystemMonitorToy)?.hub
    }

    /// The live toy, for the panel and the Dashboard (its hub and its graphs' history).
    static func live(in manager: ToyManager) -> SystemMonitorToy? {
        manager.toy(id: descriptor.id) as? SystemMonitorToy
    }

    func activate() {
        let hub = SystemMonitorHub()
        let menu = SystemMonitorMenu(hub: hub)
        menu.openSettings = { [weak self] in self?.openSettings?() }
        self.hub = hub
        self.menu = menu
        readout = MenuBarReadout(hub: hub, menu: menu)
        applySettings()
    }

    func deactivate() {
        presence?.cancel()
        presence = nil
        historySubscription?.cancel()
        historySubscription = nil
        readout?.stop()   // the item and its subscription
        readout = nil
        menu?.end()
        menu = nil
        hub?.shutdown()   // every subscription, including a widget's, and with them all sampling
        hub = nil
    }

    func handleShortcut(id: String) {}

    /// Called by Settings after every edit, so the readout follows at once.
    private func applySettings() {
        let settings = settingsStore.load()
        readout?.apply(settings)
        keepsHistory = settings.keepsHistory
        if keepsHistory, presence == nil {
            // Calls back at once with the current state, which subscribes.
            presence = PresenceMonitor.shared.observe(\.userPresent) { [weak self] present in
                self?.userPresent = present
                self?.resubscribeHistory()
            }
        } else {
            if !keepsHistory {
                presence?.cancel()
                presence = nil
            }
            resubscribeHistory()
        }
    }

    /// The background reading for the graphs: on while the setting is and someone is at the Mac.
    private func resubscribeHistory() {
        historySubscription?.cancel()
        historySubscription = nil
        guard keepsHistory, userPresent, let hub else { return }
        historySubscription = hub.subscribe([.cpu, .memory, .network],
                                            interval: TimeInterval(SystemMonitorSettings.historySeconds)) { [weak self] snapshot in
            self?.recorder.record(snapshot)
        }
    }

    // MARK: ToyMenuProviding

    var menuGroup: MenuGroup { .system }

    func menuRows(_ context: ToyMenuContext) -> [NSMenuItem] {
        menu?.makeRows() ?? []
    }

    func menuWillOpen() { menu?.begin() }
    func menuDidClose() { menu?.end() }

    // MARK: ToyViewProviding

    func makeSettingsView() -> AnyView {
        AnyView(SystemMonitorSettingsView(store: settingsStore, onChange: { [weak self] in self?.applySettings() }))
    }
}

// MARK: ToyStoredSettingsProviding

extension SystemMonitorToy: ToyStoredSettingsProviding {
    /// The choices live in defaults, so they stay editable while the toy is off.
    static func makeStoredSettingsView() -> AnyView {
        AnyView(SystemMonitorSettingsView(store: SystemMonitorSettingsStore(store: DefaultsStore()), onChange: {}))
    }
}

/// The graphs' history: what `SystemMonitorToy` records in the background, plus whatever an open
/// panel or Dashboard records at 1 s. Main thread only.
@MainActor
@Observable
final class SystemHistoryRecorder {
    private(set) var history = SystemHistory()
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?

    /// Readings are timed in uptime, which stops while the Mac sleeps, so a night's sleep looks
    /// like no gap at all to `SystemHistory`'s stale check. Waking starts the history afresh.
    init() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.history = SystemHistory() }
            }
    }

    isolated deinit {
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    }

    func record(_ snapshot: SystemSnapshot) {
        history.append(snapshot)
    }

    /// Something is about to show the graphs: forget points from before a long gap (sleep, lock).
    func dropStale() {
        history.dropStale(now: TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000)
    }
}
