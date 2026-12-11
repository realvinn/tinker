import Foundation

/// Which agents Agent Usage reads and shows. An agent switched off here is not read at all.
public struct AgentUsageSettings: Equatable, Sendable {
    public var shown: Set<AgentKind>

    public init(shown: Set<AgentKind> = Set(AgentKind.allCases)) { self.shown = shown }

    /// The shown agents in their fixed order.
    public var agents: [AgentKind] { AgentKind.allCases.filter { shown.contains($0) } }

    public func isShown(_ agent: AgentKind) -> Bool { shown.contains(agent) }

    public mutating func set(_ agent: AgentKind, shown isShown: Bool) {
        if isShown { shown.insert(agent) } else { shown.remove(agent) }
    }
}

/// Persists `AgentUsageSettings` through the `KeyValueStore` seam, under `agent-usage.*`. An
/// agent nobody switched off is shown.
public final class AgentUsageSettingsStore {
    private let store: KeyValueStore
    public init(store: KeyValueStore) { self.store = store }

    static func key(_ agent: AgentKind) -> String { "agent-usage.shows.\(agent.rawValue)" }

    public func load() -> AgentUsageSettings {
        AgentUsageSettings(shown: Set(AgentKind.allCases.filter { store.bool(forKey: Self.key($0)) ?? true }))
    }

    public func save(_ settings: AgentUsageSettings) {
        for agent in AgentKind.allCases { store.setBool(settings.isShown(agent), forKey: Self.key(agent)) }
    }
}
