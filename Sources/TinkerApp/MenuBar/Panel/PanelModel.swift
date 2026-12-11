import AppKit
import Observation
import TinkerCore

/// What the Tinker panel shows, built from the live toys when it opens and kept current while it
/// is open. Nothing here runs while it is closed: `open()` takes the subscriptions (System Monitor
/// at 1 s for CPU, memory and network, Agent Usage's refresh, the output volume, the toys' change
/// signals) and `close()` drops every one of them. The panel is the quick part: a glance at the
/// graphs, with the full ones a click away in the Dashboard.
///
/// The panel reuses what the toys already give the menu (`ToyMenuProviding`): their status rows
/// become the pills at the top, their rows become tiles. A tile with one plain row runs it; a tile
/// with more pops those same rows as a menu, so every command the old menu had is still one click
/// from the panel, with its shortcut drawn beside it. Only Sound, System Monitor and Agent Usage
/// have modules of their own, because they have something better to show than rows: a slider and
/// graphs.
///
/// Like the menu, building reads only what the toys have already published: no HAL, file or
/// Accessibility work on main.
@MainActor
@Observable
final class TinkerPanelModel {
    struct Status: Identifiable {
        let id: String
        let toyID: String
        let symbol: String
        let text: String
        let action: String
        let run: () -> Void
    }

    enum TileStyle { case pill, compact }

    enum TileTap {
        /// Runs at once. `closesPanel`: the action works on what is behind the panel (the front
        /// window, the screen), so the panel gets out of the way.
        case run(@MainActor () -> Void, closesPanel: Bool)
        /// Pops the toy's rows as a menu, built when tapped so they are current.
        case menu(() -> [NSMenuItem], closesPanel: Bool)
    }

    struct Tile: Identifiable {
        let id: String
        let title: String
        let subtitle: String?
        let symbol: String
        let isActive: Bool
        let style: TileStyle
        let tap: TileTap
    }

    struct Sound {
        var outputName: String?
        var outputSymbol: String
        var inputName: String?
        var micsMuted: Bool
        var hasSoundDevices: Bool
        var hasMixer: Bool
    }

    // MARK: Published state

    private(set) var statuses: [Status] = []
    private(set) var pills: [Tile] = []
    private(set) var compacts: [Tile] = []
    private(set) var sound: Sound?
    let volume = PanelOutputVolume()
    /// What the panel shows: the tiles and graphs, or the Mixer (per-app volume) in their place.
    enum Page: Equatable { case main, mixer }
    private(set) var page: Page = .main
    /// The mixer's rows, while its page shows; nil otherwise.
    private(set) var mixer: AudioMixerState?
    /// Nil while System Monitor is off.
    private(set) var system: SystemSnapshot?
    /// System Monitor's graphs' history; nil while it is off.
    private(set) var recorder: SystemHistoryRecorder?
    /// Agents with something to show; empty while Agent Usage is off or before its first read.
    private(set) var agents: [AgentReport] = []
    private(set) var agentUsageOn = false
    private(set) var agentRefreshing = false
    private(set) var agentGeneratedAt: Date?

    // MARK: Wiring

    @ObservationIgnored private let manager: ToyManager
    @ObservationIgnored private var systemSubscription: CancelHandle?
    @ObservationIgnored private var agentSubscription: AgentUsageSubscription?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var rebuildQueued = false
    /// Between `open()` and `close()`: a rebuild queued just before closing does nothing.
    @ObservationIgnored private var isOpen = false
    /// Closes the panel (and ends the status item's session).
    @ObservationIgnored var closePanel: () -> Void = {}
    /// Opens the Dashboard window, the graphs in full.
    @ObservationIgnored var openDashboard: () -> Void = {}
    /// The toys whose signals change what the panel shows; others (Per-App Audio posts on every
    /// app volume change) are ignored rather than rebuilding every tile.
    @ObservationIgnored private var watchedIDs: Set<String> = []

    /// Ids with a module of their own, never a tile.
    static let moduleToyIDs: Set<String> = ["sound-devices", "per-app-audio", "system-monitor", "agent-usage"]
    /// Toys that are something you switch or start: a labelled pill that lights up while it runs.
    /// Everything else (tools that act on the front window or the screen) is a compact round tile.
    static let pillToyIDs: [String] = ["keep-awake", "dictation", "always-on-top", "clean-mode",
                                       "auto-clicker", "clipboard-history", "quit-guard", "bluetooth-sleep"]
    /// Pills whose action works on what's behind the panel, or must not have the panel in the way:
    /// Auto Clicker clicks at the pointer (which is on the tile), Dictation types into the app you
    /// were in, Clean Mode covers the screen, Clipboard History opens its picker, Always On Top pins
    /// the front window. Their tap closes the panel first, stopping included. The others (Keep
    /// Awake, Quit Guard, Bluetooth Sleep) are switches: the panel stays to show the change.
    static let closingPillIDs: Set<String> = ["auto-clicker", "dictation", "clean-mode", "clipboard-history",
                                              "always-on-top"]
    /// A compact tile's label: one short word under the icon.
    static let shortNames: [String: String] = [
        "window-layout": "Layout", "screen-tools": "Screen", "quick-actions": "Actions",
        "eject-helper": "Eject", "touch-bar": "Touch Bar", "displays": "Displays",
        "clipboard-history": "Clipboard",
    ]

    init(manager: ToyManager) { self.manager = manager }

    // MARK: Open and close

    func open() {
        isOpen = true
        page = .main
        rebuild()
        volume.start()
        startSystem()
        startAgents()
        observers.append(NotificationCenter.default.addObserver(
            forName: ToyMenuState.didChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleRebuild() }
            })
        observers.append(ToyWidgetSignal.observeAll { [weak self] id in
            guard let self, self.watchedIDs.contains(id) else { return }
            self.scheduleRebuild()
        })
    }

    func close() {
        isOpen = false
        endMixerPage()
        volume.stop()
        systemSubscription?.cancel()
        systemSubscription = nil
        agentSubscription?.cancel()
        agentSubscription = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
    }

    /// Several signals often arrive together (a toggle posts both): one rebuild for all of them.
    func scheduleRebuild() {
        guard isOpen, !rebuildQueued else { return }
        rebuildQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.rebuildQueued = false
            guard self.isOpen else { return }
            self.rebuild()
        }
    }

    // MARK: Building

    private func context(_ id: String) -> ToyMenuContext {
        ToyMenuContext(binding: { [weak manager] shortcutID in
            manager?.binding(for: ShortcutRef(toyId: id, shortcutId: shortcutID))
        })
    }

    func rebuild() {
        var statuses: [Status] = []
        var pills: [Tile] = []
        var compacts: [Tile] = []

        // Status pills, in the menu's order.
        var contributions: [MenuStatusContribution<Status>] = []
        for toy in manager.liveToys {
            guard let provider = toy as? ToyMenuProviding else { continue }
            let id = toy.metadata.id
            for (index, status) in provider.menuStatuses(context(id)).enumerated() {
                let split = PanelText.status(status.title)
                contributions.append(MenuStatusContribution(toyID: id, rank: status.rank, status: Status(
                    id: "\(id)#\(index)", toyID: id, symbol: toy.metadata.symbol, text: split.text,
                    action: split.action, run: status.stop)))
            }
        }
        statuses = MenuPlan.statusOrder(contributions)

        for descriptor in MenuPlacement.listOrder(manager.descriptors) {
            let id = descriptor.id
            guard !Self.moduleToyIDs.contains(id), manager.isEnabled(id: id) else { continue }
            let style: TileStyle = Self.pillToyIDs.contains(id) ? .pill : .compact
            if let tile = makeTile(id: id, metadata: descriptor.metadata, style: style,
                                   status: statuses.first { $0.toyID == id }) {
                if style == .pill { pills.append(tile) } else { compacts.append(tile) }
            }
        }
        // Pills in the table's order: the same place every time, as Control Center keeps its tiles.
        pills.sort { (Self.pillToyIDs.firstIndex(of: $0.id) ?? .max) < (Self.pillToyIDs.firstIndex(of: $1.id) ?? .max) }

        let sound = makeSound()
        // A state already shown where its toy is (a lit tile, the Sound card's red microphone)
        // isn't repeated as a row at the top: Control Center puts state on the tile.
        var shownElsewhere = Set((pills + compacts).map(\.id))
        if sound?.hasSoundDevices == true { shownElsewhere.insert("sound-devices") }
        self.statuses = statuses.filter { !shownElsewhere.contains($0.toyID) }
        self.pills = pills
        self.compacts = compacts
        self.sound = sound
        watchedIDs = Set((pills + compacts).map(\.id)).union(["sound-devices", "agent-usage"])
        agentUsageOn = manager.isEnabled(id: "agent-usage")
        if let toy = manager.toy(id: "agent-usage") as? AgentUsageToy { takeAgentReport(toy) } else { agents = [] }
        // Per-App Audio switched off while its page shows: there is nothing left to show, so back
        // to the tiles. (A switch changes `ToyMenuState`, which schedules this rebuild.)
        if page == .mixer, !manager.isEnabled(id: "per-app-audio") { endMixerPage() }
    }

    private func makeTile(id: String, metadata: ToyMetadata, style: TileStyle, status: Status?) -> Tile? {
        let name = style == .compact ? (Self.shortNames[id] ?? metadata.name) : metadata.name
        let closes = style == .compact || Self.closingPillIDs.contains(id)
        // Something is running: the tile lights up and a tap stops it, as the status row does.
        // (Finishing a dictation types its words, so that one closes the panel too.)
        if let status {
            return Tile(id: id, title: name, subtitle: status.text, symbol: metadata.symbol, isActive: true,
                        style: style, tap: .run(status.run, closesPanel: Self.closingPillIDs.contains(id)))
        }
        guard let toy = manager.toy(id: id) else { return nil }
        if let command = toy as? ToyMenuCommand, !(toy is ToyMenuProviding) {
            return Tile(id: id, title: name, subtitle: command.menuCommandTitle, symbol: metadata.symbol,
                        isActive: false, style: style,
                        tap: .run({ [weak manager] in (manager?.toy(id: id) as? ToyMenuCommand)?.runMenuCommand() },
                                  closesPanel: true))
        }
        guard let provider = toy as? ToyMenuProviding else { return nil }
        let rows = provider.menuRows(context(id)).filter { !$0.isHidden }
        let buildRows: () -> [NSMenuItem] = { [weak manager] in
            guard let manager, let provider = manager.toy(id: id) as? ToyMenuProviding else { return [] }
            let context = ToyMenuContext(binding: { [weak manager] shortcutID in
                manager?.binding(for: ShortcutRef(toyId: id, shortcutId: shortcutID))
            })
            let rows = provider.menuRows(context).filter { !$0.isHidden }
            // One submenu row ("Keep Awake ▸"): its items are the menu. A submenu its delegate
            // fills as it opens (Keep Awake's durations, Quick Actions' list) is filled now.
            if rows.count == 1, let submenu = rows[0].submenu {
                submenu.delegate?.menuNeedsUpdate?(submenu)
                rows[0].submenu = nil
                let items = submenu.items
                submenu.removeAllItems()
                return items
            }
            return rows
        }
        if rows.count == 1, rows[0].submenu == nil, rows[0].isEnabled, let action = rows[0].action {
            let row = rows[0]
            let target = row.target
            let isOn = row.state == .on
            // A checked row is a switch (Mute All Microphones): it stays open to show the change.
            return Tile(id: id, title: name, subtitle: isOn ? "On" : row.title, symbol: metadata.symbol,
                        isActive: isOn, style: style,
                        tap: .run({ NSApp.sendAction(action, to: target, from: row) }, closesPanel: closes && !isOn))
        }
        if rows.isEmpty { return nil }
        // Nothing running (no status): a single submenu of choices (Keep Awake's durations) reads
        // "Off"; a list of commands reads as its first one.
        let subtitle: String? = style == .compact ? nil
            : (rows.count == 1 && rows[0].submenu != nil) ? "Off"
            : rows.first(where: { $0.isEnabled && !$0.isSeparatorItem })?.title
        return Tile(id: id, title: name, subtitle: subtitle, symbol: metadata.symbol,
                    isActive: false, style: style, tap: .menu(buildRows, closesPanel: closes))
    }

    private func makeSound() -> Sound? {
        let devices = manager.toy(id: "sound-devices") as? PanelSoundSource
        let hasMixer = manager.isEnabled(id: "per-app-audio")
        guard devices != nil || hasMixer else { return nil }
        let output = devices?.currentOutput
        return Sound(outputName: output?.name, outputSymbol: output?.symbolName() ?? "hifispeaker.fill",
                     inputName: devices?.currentInput?.name,
                     micsMuted: devices?.microphonesMuted ?? false,
                     hasSoundDevices: devices != nil, hasMixer: hasMixer)
    }

    // MARK: Sound actions

    /// Sound Devices' own rows: 0 is Output ▸, 1 is Input ▸.
    func soundMenu(_ index: Int) -> [NSMenuItem] {
        guard let provider = manager.toy(id: "sound-devices") as? ToyMenuProviding else { return [] }
        let rows = provider.menuRows(context("sound-devices"))
        guard rows.indices.contains(index), let submenu = rows[index].submenu else { return [] }
        rows[index].submenu = nil
        let items = submenu.items
        submenu.removeAllItems()
        return items
    }

    func toggleMicrophones() {
        (manager.toy(id: "sound-devices") as? PanelSoundSource)?.toggleMicrophoneMuteFromTouchBar()
        scheduleRebuild()
    }

    /// The Mixer button: per-app volume and output on a page of the panel itself, in place of the
    /// tiles. The mixer follows every app only while the page shows.
    func openMixer() {
        guard mixer == nil, let source = manager.toy(id: "per-app-audio") as? PanelMixerSource else { return }
        mixer = source.beginPanelMixer()
        page = .mixer
    }

    /// The page's back button, and Esc on it: back to the tiles, the panel stays.
    func closeMixer() {
        endMixerPage()
    }

    private func endMixerPage() {
        guard mixer != nil || page == .mixer else { return }
        (manager.toy(id: "per-app-audio") as? PanelMixerSource)?.endPanelMixer()
        mixer = nil
        page = .main
    }

    // MARK: System Monitor

    /// While open: every reading at 1 s, the latest for the glance strip, each one also recorded
    /// into the toy's history so the graphs move.
    private func startSystem() {
        guard let toy = SystemMonitorToy.live(in: manager), let hub = toy.hub else {
            system = nil
            recorder = nil
            return
        }
        let recorder = toy.recorder
        recorder.dropStale()
        self.recorder = recorder
        systemSubscription = hub.subscribe([.cpu, .memory, .network], interval: 1) { [weak self] snapshot in
            guard let self else { return }
            self.system = snapshot
            recorder.record(snapshot)
        }
    }

    // MARK: Agent Usage

    private func startAgents() {
        guard let toy = manager.toy(id: "agent-usage") as? AgentUsageToy else { return }
        agentRefreshing = toy.model.isRefreshing
        agentSubscription = toy.subscribe { [weak self, weak toy] _ in
            guard let self, let toy else { return }
            self.takeAgentReport(toy)
        }
    }

    private func takeAgentReport(_ toy: AgentUsageToy) {
        let shown = toy.model.settings
        agents = toy.model.report?.withData.filter { shown.isShown($0.agent) } ?? []
        agentGeneratedAt = toy.model.report?.generatedAt
        agentRefreshing = toy.model.isRefreshing && toy.model.report == nil
    }

    // MARK: Footer

    func openSettings(_ show: () -> Void) {
        closePanel()
        show()
    }
}

/// What the panel's Sound card needs from Sound Devices: the current output, the microphones'
/// mute, and the mute switch. A seam so the card is driven by what the toy already published.
@MainActor
protocol PanelSoundSource: AnyObject {
    var currentOutput: SoundDevice? { get }
    var currentInput: SoundDevice? { get }
    var microphonesMuted: Bool { get }
    func toggleMicrophoneMuteFromTouchBar()
}

extension SoundDevicesToy: PanelSoundSource {}

/// What the panel's Mixer page needs from Per-App Audio: the state its rows come from, and a begin
/// and an end, so the mixer follows every app only while the page shows.
@MainActor
protocol PanelMixerSource: AnyObject {
    func beginPanelMixer() -> AudioMixerState
    func endPanelMixer()
}
