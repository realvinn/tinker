import AppKit
import Observation
import os
import TinkerCore

private let log = Logger(subsystem: "dev.tinker.app", category: "displays")

/// What the Displays toy knows about the monitors right now, and the one place that changes them.
///
/// Discovery pairs every online display with the IOAVService that carries its DDC (the rules are
/// `DisplayMatcher`'s), then reads each paired monitor once: brightness, and volume and mute where
/// it has them (`DisplayWorker.probe`). It runs when the toy starts and again, debounced, when macOS
/// says the screens changed or woke (`didChangeScreenParameters`, `screensDidWake`): nothing
/// polls, so the toy costs nothing at rest. A monitor already known and working is not asked
/// again; one that did not answer is asked again twice, a few seconds apart, since a monitor that
/// is still waking after a plug-in or a wake often answers the second time. Past that only "Read
/// again" in Settings reads the monitors.
///
/// Changes are optimistic: the cached level moves at once, the write follows on the monitor's own
/// queue, and a write that fails says so (once in a few seconds) and reads the monitor again.
/// Everything here is main-thread; the bus work is the workers'.
///
/// The widget-facing surface for a Touch Bar widget is `controllable`, `level(of:_:)`,
/// `setLevel(_:_:on:)` and `observe(_:)`: a widget subscribes only while it is on screen, and
/// without a subscriber nothing here calls out.
@MainActor @Observable
final class DisplayManager {
    struct Entry: Identifiable, Equatable {
        let id: UInt32
        let key: String
        var name: String
        var isBuiltIn: Bool
        var state: DisplayControlState
        /// The IOAVService endpoint DDC goes through, to tell the same monitor from one plugged into
        /// another port.
        var endpoint: String?

        /// A slider, shortcut or gesture can drive its brightness.
        var controlsBrightness: Bool { state.status.isControllable && state.brightness != nil }
        var controlsVolume: Bool { state.status.isControllable && state.volume != nil }
    }

    enum Control: Sendable { case brightness, volume }

    private(set) var entries: [Entry] = []
    private(set) var settings: DisplaysSettings

    @ObservationIgnored private var workers: [UInt32: DisplayWorker] = [:]
    /// The last state read for each display identity, so a monitor that is plugged back in shows
    /// its last levels while the new read runs.
    @ObservationIgnored private var remembered: [String: DisplayControlState] = [:]
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var running = false
    @ObservationIgnored private var debounce: DispatchWorkItem?
    @ObservationIgnored private var tokens: [(center: NotificationCenter, token: NSObjectProtocol)] = []
    @ObservationIgnored private var handlers: [UUID: () -> Void] = [:]
    @ObservationIgnored private var lastFailureReport: [UInt32: TimeInterval] = [:]
    @ObservationIgnored private let discoveryQueue = DispatchQueue(label: "dev.tinker.displays.discovery", qos: .utility)

    /// Reports a failed write once per this many seconds per display.
    private static let failureReportGap: TimeInterval = 4
    /// Delay before the first and second re-read of a monitor that did not answer.
    private static let retryDelays: [TimeInterval] = [3, 8]
    /// How long after a screen change the registry gets read: the framebuffer and its AV service
    /// are published a moment after the notification.
    private static let settleDelay: TimeInterval = 1

    /// Called when a write failed and the HUD should say so.
    @ObservationIgnored var onWriteFailed: ((Entry) -> Void)?

    init(settings: DisplaysSettings) {
        self.settings = settings
    }

    // MARK: Lifecycle

    func start() {
        guard !running else { return }
        running = true
        observe(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification)
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.screensDidWakeNotification)
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification)
        discover(explicit: false)
    }

    /// Stops everything it started and forgets what it read: a switched-off toy holds nothing.
    func stop() {
        running = false
        generation += 1
        debounce?.cancel()
        debounce = nil
        for (center, token) in tokens { center.removeObserver(token) }
        tokens.removeAll()
        for worker in workers.values { worker.shutdown() }
        workers.removeAll()
        entries = []
        remembered.removeAll()
        handlers.removeAll()
        lastFailureReport.removeAll()
        onWriteFailed = nil
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleDiscovery() }
        }
        tokens.append((center, token))
    }

    /// Reads the displays again after the burst of notifications a plug or wake sends has passed.
    private func scheduleDiscovery() {
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.discover(explicit: false) }
        }
        debounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay, execute: work)
    }

    /// "Read again": rediscovers and asks every monitor again, working or not.
    func refresh() {
        guard running else { return }
        debounce?.cancel()
        discover(explicit: true)
    }

    func apply(_ settings: DisplaysSettings) { self.settings = settings }

    // MARK: Discovery

    private func discover(explicit: Bool) {
        generation += 1
        let current = generation
        let names = DisplayRegistry.screenNames()
        discoveryQueue.async { [weak self] in
            let facts = DisplayRegistry.current(names: names)
            let services = IOAVServices.enumerate()
            let outcomes = DisplayMatcher.match(displays: facts, services: services.map(\.facts))
            let keys = DisplayIdentity.keys(for: facts)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.merge(generation: current, explicit: explicit, facts: facts, services: services,
                                outcomes: outcomes, keys: keys)
                }
            }
        }
    }

    private func merge(generation current: Int, explicit: Bool, facts: [DisplayFacts], services: [FoundAVService],
                       outcomes: [UInt32: DisplayMatchOutcome], keys: [UInt32: String]) {
        guard running, current == generation else { return }
        var next: [Entry] = []
        var probes: [UInt32] = []
        // What the sliders were set to since the last read is the latest the toy knows, so a monitor
        // unplugged and plugged back shows it, not the older reading.
        for old in entries where old.state.status.isControllable { remembered[old.key] = old.state }

        for display in facts {
            let key = keys[display.id] ?? "\(display.id)"
            let outcome = outcomes[display.id] ?? .noService
            guard case .service(let index) = outcome, services.indices.contains(index) else {
                workers.removeValue(forKey: display.id)?.shutdown()
                let state = DisplayControlState.from(match: outcome) ?? DisplayControlState(status: .noService)
                next.append(Entry(id: display.id, key: key, name: display.name, isBuiltIn: display.isBuiltIn,
                                  state: state, endpoint: nil))
                log.debug("display \(display.id, privacy: .public): \(String(describing: outcome), privacy: .public)")
                continue
            }
            let found = services[index]
            let endpoint = found.facts.endpointName
            if !explicit, var old = entries.first(where: { $0.id == display.id }), old.key == key,
               old.endpoint == endpoint, workers[display.id] != nil, old.state.status.isControllable {
                // Same monitor on the same port and working: a resolution change must not read it
                // again. It does get this pass's service handle: after a wake the display link is
                // retrained and a handle from before it can be dead, which would fail every write.
                old.name = display.name
                next.append(old)
                workers[display.id]?.shutdown()
                workers[display.id] = makeWorker(id: display.id, key: key, transport: found.transport)
                continue
            }
            workers[display.id]?.shutdown()
            let id = display.id
            workers[id] = makeWorker(id: id, key: key, transport: found.transport)
            let state = remembered[key] ?? DisplayControlState.checking
            next.append(Entry(id: id, key: key, name: display.name, isBuiltIn: false,
                              state: state, endpoint: endpoint))
            probes.append(id)
            log.debug("display \(id, privacy: .public) on \(endpoint, privacy: .public): reading")
        }

        let gone = workers.keys.filter { id in !next.contains { $0.id == id } }
        for id in gone { workers.removeValue(forKey: id)?.shutdown() }
        entries = next
        changed()
        for id in probes { probe(id, attempt: 0) }
    }

    private func makeWorker(id: UInt32, key: String, transport: DDCTransport) -> DisplayWorker {
        let worker = DisplayWorker(label: key, transport: transport)
        worker.onWriteFailed = { [weak self] _ in
            MainActor.assumeIsolated { self?.writeFailed(id) }
        }
        return worker
    }

    // MARK: Reading

    private func probe(_ id: UInt32, attempt: Int) {
        guard let worker = workers[id] else { return }
        let current = generation
        worker.probe { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, current == self.generation, self.workers[id] === worker else { return }
                self.finishProbe(id, state, attempt: attempt)
            }
        }
    }

    private func finishProbe(_ id: UInt32, _ state: DisplayControlState, attempt: Int) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].state = state
        remembered[entries[index].key] = state
        log.info("display \(id, privacy: .public): \(String(describing: state.status), privacy: .public)")
        changed()
        guard !state.status.isControllable, attempt < Self.retryDelays.count else { return }
        let current = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.retryDelays[attempt]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, current == self.generation else { return }
                self.probe(id, attempt: attempt + 1)
            }
        }
    }

    /// A write did not go through: say so (not on every drag step), and look for the monitor afresh
    /// (a new service handle, a new read) so the slider shows where it really is and a handle that
    /// went stale is replaced.
    private func writeFailed(_ id: UInt32) {
        guard let entry = entries.first(where: { $0.id == id }) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastFailureReport[id], now - last < Self.failureReportGap { return }
        lastFailureReport[id] = now
        log.error("display \(id, privacy: .public): a DDC write failed")
        onWriteFailed?(entry)
        discover(explicit: true)
    }

    // MARK: Reading state

    func entry(_ id: UInt32) -> Entry? { entries.first { $0.id == id } }

    /// The monitors a slider can drive.
    var controllable: [Entry] { entries.filter { $0.controlsBrightness || $0.controlsVolume } }

    /// 0...1, for the widget-facing API. Nil when the display has no such control.
    func level(of display: UInt32, _ control: Control) -> Double? {
        guard let entry = entry(display) else { return nil }
        switch control {
        case .brightness: return entry.controlsBrightness ? entry.state.brightness?.fraction : nil
        case .volume: return entry.controlsVolume ? entry.state.volume?.fraction : nil
        }
    }

    // MARK: Changing

    /// Sets a level from 0...1 (a slider). Returns the level now cached, or nil when the display
    /// has no such control.
    @discardableResult
    func setLevel(_ fraction: Double, _ control: Control, on display: UInt32) -> Double? {
        switch control {
        case .brightness:
            guard let index = brightnessIndex(display), let level = entries[index].state.brightness else { return nil }
            return commitBrightness(level.setting(fraction: fraction), at: index)
        case .volume:
            guard let index = volumeIndex(display), let level = entries[index].state.volume else { return nil }
            return commitVolume(level.setting(fraction: fraction), at: index)
        }
    }

    /// One shortcut step, `direction` +1 or -1, by the step setting. Returns the new level (0...1).
    @discardableResult
    func step(_ control: Control, direction: Int, on display: UInt32) -> Double? {
        switch control {
        case .brightness:
            guard let index = brightnessIndex(display), let level = entries[index].state.brightness else { return nil }
            return commitBrightness(level.stepped(direction: direction, percent: settings.stepPercent), at: index)
        case .volume:
            guard let index = volumeIndex(display), let level = entries[index].state.volume else { return nil }
            return commitVolume(level.stepped(direction: direction, percent: settings.stepPercent), at: index)
        }
    }

    /// Moves brightness by `delta` of the scale (the Touch Bar's sixteenths).
    @discardableResult
    func moveBrightness(by delta: Double, on display: UInt32) -> Double? {
        guard let index = brightnessIndex(display), let level = entries[index].state.brightness else { return nil }
        return commitBrightness(level.moved(by: delta), at: index)
    }

    /// Flips mute. Returns whether it is muted now, nil when the monitor has no mute.
    @discardableResult
    func toggleMute(on display: UInt32) -> Bool? {
        guard let index = volumeIndex(display), entries[index].state.muted != nil else { return nil }
        let muted = !(entries[index].state.muted ?? false)
        entries[index].state.muted = muted
        workers[display]?.setMuted(muted)
        changed()
        return muted
    }

    private func brightnessIndex(_ id: UInt32) -> Int? {
        entries.firstIndex { $0.id == id && $0.controlsBrightness && workers[id] != nil }
    }

    private func volumeIndex(_ id: UInt32) -> Int? {
        entries.firstIndex { $0.id == id && $0.controlsVolume && workers[id] != nil }
    }

    private func commitBrightness(_ next: DDCLevel, at index: Int) -> Double {
        let old = entries[index].state.brightness
        guard old?.raw != next.raw || old?.isEstimate == true else { return next.fraction }
        entries[index].state.brightness = next
        workers[entries[index].id]?.setBrightness(next.raw)
        changed()
        return next.fraction
    }

    private func commitVolume(_ next: DDCLevel, at index: Int) -> Double {
        let old = entries[index].state.volume
        guard old?.raw != next.raw else { return next.fraction }
        let id = entries[index].id
        // A louder volume unmutes, as a hardware volume key does.
        if entries[index].state.muted == true, next.raw > (old?.raw ?? 0) {
            entries[index].state.muted = false
            workers[id]?.setMuted(false)
        }
        entries[index].state.volume = next
        workers[id]?.setVolume(next.raw)
        changed()
        return next.fraction
    }

    // MARK: Which display

    /// The display the pointer is on, when DDC drives its brightness.
    func brightnessDisplayUnderPointer() -> UInt32? {
        let ids = Set(entries.filter(\.controlsBrightness).map(\.id))
        return DisplayTargeting.controllable(under: NSEvent.mouseLocation, in: DisplayRegistry.screenFrames(), controllable: ids)
    }

    /// The monitor the Touch Bar's brightness gestures drive now: the one under the pointer when
    /// Settings says so and DDC drives it, otherwise nil and they stay on the built-in panel.
    func touchBarDisplay() -> UInt32? {
        // The pointer is only looked up when it can matter.
        guard settings.touchBarTarget == .underPointer else { return nil }
        return settings.touchBarTarget.externalDisplay(controllableUnderPointer: brightnessDisplayUnderPointer())
    }

    // MARK: Observing

    /// Calls `handler` (on the main thread) whenever a display or its levels change. The widget-facing
    /// subscription: nothing runs for it unless someone holds one.
    func observe(_ handler: @escaping () -> Void) -> CancelHandle {
        let id = UUID()
        handlers[id] = handler
        return CancelHandle { [weak self] in
            // A handle can be dropped from any thread; the table is the main thread's.
            DispatchQueue.main.async { MainActor.assumeIsolated { _ = self?.handlers.removeValue(forKey: id) } }
        }
    }

    private func changed() {
        for handler in handlers.values { handler() }
    }
}
