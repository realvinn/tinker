import AppKit
import Observation
import os
import SwiftUI
import TinkerCore

/// Agent Usage: how much Claude Code and Codex have been used, from their own session logs on
/// this Mac. Tokens today, in the current 5-hour window and over seven days, per model, an
/// estimated API value, and Codex's logged rate-limit percentages. The work is `AgentUsageEngine`'s
/// (TinkerCore); this is the shell around it.
///
/// It runs only while someone is looking, so its rest cost is `idle`:
/// - the Tinker menu opening starts one refresh, in the background; the rows show the last result
///   at once and update in place when the new one lands (`AgentUsageMenu`);
/// - Settings' page asks for a refresh when it appears and keeps refreshing once a minute while it
///   is on screen;
/// - a Touch Bar widget calls `subscribe`, which does the same while the subscription lives;
/// - the Refresh button.
/// Nothing else wakes it: no timer runs, no file is opened, with all of those gone. A refresh
/// reads only the bytes the logs gained since the last one, off the main thread. The first one
/// after the toy is switched on reads about a week of logs (2 seconds for a gigabyte here).
///
/// ## For a Touch Bar widget
/// Find the toy with `manager.toy(id: "agent-usage") as? AgentUsageToy` (nil while it is off), then
/// - `glances`: the last result, no work done. One `AgentUsageText.Glance` per agent that has
///   data: `short` ("1.2M today"), `long`, `estimate`, and for an agent with a limit reading a
///   `level` in 0...1 with its `levelCaption` ("5-hour limit") and `resetText`.
/// - `subscribe { glances in … }`: asks for fresh data now and about once a minute while the
///   returned `AgentUsageSubscription` is held, calling back on the main thread after each
///   refresh. Cancel it (or drop it) in `suspend()`/`tearDown()`; capture the widget weakly.
/// Without a subscriber nothing refreshes, and `glances` just goes stale.
@MainActor
final class AgentUsageToy: NSObject, @preconcurrency Toy, @preconcurrency ToyMenuProviding,
                           @preconcurrency ToyViewProviding {
    nonisolated static let descriptor = ToyDescriptor(
        metadata: ToyMetadata(id: "agent-usage", name: "Agent Usage", symbol: "gauge.with.needle",
                              summary: "How much Claude Code and Codex have been used, from their local logs."),
        restCost: .idle)
    var isEnabled = false

    private static let log = Logger(subsystem: "dev.tinker.app", category: "agent-usage")
    /// While anything is looking (a visible Settings page, a subscribed widget).
    private static let pollInterval: TimeInterval = 60

    let model: AgentUsageModel
    private let settingsStore = AgentUsageSettingsStore(store: DefaultsStore())
    private var engine: AgentUsageEngine?
    private var demand: DemandSet<String>?
    private var pollTimer: Timer?
    private var refreshQueued = false
    private var subscribers: [UUID: @MainActor ([AgentUsageText.Glance]) -> Void] = [:]
    private var pageToken: DemandToken?
    private let menu = AgentUsageMenu()

    override init() {
        model = AgentUsageModel(settings: AgentUsageSettingsStore(store: DefaultsStore()).load())
        super.init()
    }

    func activate() {
        engine = AgentUsageEngine()
        let demand = DemandSet<String>()
        demand.onStart = { [weak self] in
            self?.refresh()
            self?.startPolling()
        }
        demand.onStop = { [weak self] in self?.stopPolling() }
        self.demand = demand
    }

    func deactivate() {
        stopPolling()
        engine?.cancel()
        engine = nil
        demand = nil
        pageToken = nil
        subscribers = [:]
        menu.reset()
        // A refresh in flight is dropped by `finish` (its engine is gone), so it would never clear these.
        model.isRefreshing = false
        refreshQueued = false
    }

    func handleShortcut(id: String) {}

    // MARK: Refreshing

    /// Reads whatever the logs gained since last time, in the background, then publishes. A request
    /// that arrives while one runs is answered by one more run right after it.
    func refresh() {
        guard let engine else { return }
        if model.isRefreshing { refreshQueued = true; return }
        let agents = model.settings.agents
        model.isRefreshing = true
        // The work runs off the main thread; this task only waits for it and hands the result back.
        Task { [weak self] in
            let (stats, report) = await Task.detached(priority: .utility) {
                (engine.refresh(agents: agents), engine.report(agents: agents))
            }.value
            self?.finish(report, stats, engine: engine)
        }
    }

    private func finish(_ report: AgentUsageReport, _ stats: AgentScanStats, engine finished: AgentUsageEngine) {
        guard engine === finished else { return }   // the toy was switched off and on meanwhile
        model.isRefreshing = false
        model.report = report
        model.stats = stats
        Self.log.debug("refresh: \(stats.filesRead, privacy: .public) of \(stats.filesSeen, privacy: .public) files, \(stats.bytesRead, privacy: .public) bytes, \(stats.events, privacy: .public) records, \(stats.seconds, privacy: .public) s, rebuilt \(stats.rebuilt, privacy: .public)")
        menu.update(report: report)
        let glances = self.glances
        for callback in subscribers.values { callback(glances) }
        if refreshQueued {
            refreshQueued = false
            refresh()
        }
    }

    private func startPolling() {
        guard pollTimer == nil else { return }
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    /// Which agents are read and shown changed in Settings.
    func settingsChanged(_ settings: AgentUsageSettings) {
        settingsStore.save(settings)
        model.settings = settings
        refresh()
    }

    // MARK: Settings page

    /// The page appeared: refresh now and keep doing so once a minute while it is visible.
    func pageAppeared() {
        guard pageToken == nil else { return }
        pageToken = takeDemand("settings")
    }

    /// Takes a demand for polling. The first one starts a refresh by itself (`onStart`); a later one
    /// asks for fresh numbers too, since whoever it is has just started looking.
    private func takeDemand(_ reason: String) -> DemandToken? {
        guard let demand else { return nil }
        let token = demand.acquire(reason)
        if demand.total > 1 { refresh() }
        return token
    }

    func pageDisappeared() { pageToken = nil }

    // MARK: Widget API

    /// The last result, with no work done: one entry per agent that has something to show.
    var glances: [AgentUsageText.Glance] {
        guard let report = model.report else { return [] }
        return AgentUsageText.glances(report, time: AgentUsageClock.time)
    }

    /// A callback on every refresh while held. See the type's notes.
    func subscribe(_ onChange: @escaping @MainActor ([AgentUsageText.Glance]) -> Void) -> AgentUsageSubscription {
        let id = UUID()
        subscribers[id] = onChange
        let token = takeDemand("widget")
        return AgentUsageSubscription(token: token) { [weak self] in self?.subscribers[id] = nil }
    }

    // MARK: ToyMenuProviding

    var menuGroup: MenuGroup { .system }

    func menuRows(_ context: ToyMenuContext) -> [NSMenuItem] {
        refresh()   // the menu is open: one refresh, then nothing until it opens again
        return menu.rows(report: model.report, shown: model.settings, context: context) { [weak self] in self?.refresh() }
    }

    // MARK: ToyViewProviding

    func makeSettingsView() -> AnyView {
        AnyView(AgentUsageSettingsView(
            model: model,
            onChange: { [weak self] in self?.settingsChanged($0) },
            onRefresh: { [weak self] in self?.refresh() },
            onAppear: { [weak self] in self?.pageAppeared() },
            onDisappear: { [weak self] in self?.pageDisappeared() }))
    }
}

// MARK: ToyStoredSettingsProviding

extension AgentUsageToy: ToyStoredSettingsProviding {
    /// Which agents are shown lives in defaults, so it stays editable while the toy is off. There
    /// is nothing to read then, so no numbers.
    static func makeStoredSettingsView() -> AnyView {
        let store = AgentUsageSettingsStore(store: DefaultsStore())
        return AnyView(AgentUsageSettingsView(
            model: AgentUsageModel(settings: store.load()),
            onChange: { store.save($0) }, onRefresh: nil, onAppear: nil, onDisappear: nil))
    }
}

/// What the Settings page and the menu read. Main thread only.
@MainActor
@Observable
final class AgentUsageModel {
    var settings: AgentUsageSettings
    var report: AgentUsageReport?
    var stats: AgentScanStats?
    var isRefreshing = false

    init(settings: AgentUsageSettings) { self.settings = settings }
}

/// A widget's hold on Agent Usage's refreshing. Dropping it, or `cancel()`, lets go.
@MainActor
final class AgentUsageSubscription {
    private var token: DemandToken?
    private var onCancel: (() -> Void)?

    init(token: DemandToken?, onCancel: @escaping () -> Void) {
        self.token = token
        self.onCancel = onCancel
    }

    func cancel() {
        token?.release()
        token = nil
        onCancel?()
        onCancel = nil
    }

    isolated deinit { cancel() }
}

/// Wall-clock times in the user's own format ("15:40" or "3:40 PM").
enum AgentUsageClock {
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    static func time(_ date: Date) -> String { formatter.string(from: date) }
}
