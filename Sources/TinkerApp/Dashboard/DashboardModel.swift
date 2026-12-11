import AppKit
import Observation
import TinkerCore

/// What the Dashboard shows: System Monitor's readings and graphs, and Agent Usage's report. Live
/// only while the window is open: `open()` subscribes to every reading at 1 s (each one also
/// recorded into System Monitor's history, so the graphs move) and to Agent Usage's refresh;
/// `close()` ends both. Switching either toy on or off while it is open is picked up
/// (`ToyManager` is observable, and `refresh()` re-subscribes).
@MainActor
@Observable
final class DashboardModel {
    private(set) var system: SystemSnapshot?
    private(set) var recorder: SystemHistoryRecorder?
    private(set) var agentReport: AgentUsageReport?
    private(set) var agentsShown = AgentUsageSettings()
    private(set) var agentRefreshing = false

    var systemOn: Bool { manager.isEnabled(id: SystemMonitorToy.descriptor.id) }
    var agentsOn: Bool { manager.isEnabled(id: AgentUsageToy.descriptor.id) }

    @ObservationIgnored let manager: ToyManager
    @ObservationIgnored private var systemSubscription: CancelHandle?
    @ObservationIgnored private var agentSubscription: AgentUsageSubscription?
    @ObservationIgnored private weak var systemToy: SystemMonitorToy?
    @ObservationIgnored private weak var agentToy: AgentUsageToy?
    @ObservationIgnored private(set) var isOpen = false

    init(manager: ToyManager) { self.manager = manager }

    func open() {
        isOpen = true
        hidden = false
        refresh()
    }

    func close() {
        isOpen = false
        systemSubscription?.cancel()
        systemSubscription = nil
        agentSubscription?.cancel()
        agentSubscription = nil
        systemToy = nil
        agentToy = nil
    }

    /// The window went out of sight (false) or came back (true). Out of sight, nothing is sampled.
    func setVisible(_ visible: Bool) {
        guard isOpen, visible == hidden else { return }
        hidden = !visible
        if hidden {
            systemSubscription?.cancel()
            systemSubscription = nil
            agentSubscription?.cancel()
            agentSubscription = nil
            systemToy = nil
            agentToy = nil
        } else {
            refresh()
        }
    }

    @ObservationIgnored private var hidden = false

    /// Takes the subscriptions the toys that are on now offer, and drops those of toys switched off.
    func refresh() {
        guard isOpen, !hidden else { return }
        let system = SystemMonitorToy.live(in: manager)
        if system !== systemToy {
            systemSubscription?.cancel()
            systemSubscription = nil
            systemToy = system
            self.system = nil
            recorder = system?.recorder
            if let system, let hub = system.hub {
                let recorder = system.recorder
                recorder.dropStale()
                systemSubscription = hub.subscribe(Set(SystemReading.allCases), interval: 1) { [weak self] snapshot in
                    self?.system = snapshot
                    recorder.record(snapshot)
                }
            }
        }
        let agents = manager.toy(id: AgentUsageToy.descriptor.id) as? AgentUsageToy
        if agents !== agentToy {
            agentSubscription?.cancel()
            agentSubscription = nil
            agentToy = agents
            agentReport = agents?.model.report
            if let agents {
                agentsShown = agents.model.settings
                agentRefreshing = agents.model.isRefreshing
                agentSubscription = agents.subscribe { [weak self, weak agents] _ in
                    guard let self, let agents else { return }
                    self.agentReport = agents.model.report
                    self.agentsShown = agents.model.settings
                    self.agentRefreshing = agents.model.isRefreshing
                }
            }
        }
    }

    /// The agents to draw: shown in Settings and with something in the last seven days.
    var agents: [AgentReport] {
        agentReport?.withData.filter { agentsShown.isShown($0.agent) } ?? []
    }

    func refreshAgents() { agentToy?.refresh() }

    func turnOn(_ id: String) {
        manager.setEnabled(true, id: id)
        refresh()
    }
}
