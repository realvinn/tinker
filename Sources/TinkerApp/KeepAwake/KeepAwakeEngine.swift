import AppKit
import Observation
import os
import TinkerCore

/// Runs Keep Awake's sessions. `KeepAwakePolicy` (TinkerCore, tested) decides; this holds what it
/// decides: exactly one power assertion while it says `.holding`, none otherwise, and it asks the
/// policy again whenever the answer could change.
///
/// Nothing runs at rest. While a session runs, it listens only for what can end or pause it:
/// - one wall-clock timer, with leeway, for a deadline (a duration or a time of day). It keeps
///   counting through sleep and follows clock changes; the assertion also carries the deadline
///   as powerd's own timeout, so it goes on time even if the timer is late;
/// - the watched app's processes exiting (one kernel exit source per running instance), for
///   "while an app is running". NSWorkspace's terminate notification would miss apps outside
///   the Dock (measured: none for an accessory app), and a crash or force quit ends it the same;
/// - the adapter coming or going (`PowerSourceSwitchWatcher`), for "only on power adapter";
/// - wake, to catch up on anything missed while asleep;
/// - the clock being set and the time zone changing. powerd's timeout is handed over as seconds
///   from when the assertion is made, not as a moment on the clock, so either one makes a timed
///   assertion again with the time left now (and a name showing the new clock); a time-zone
///   change also moves an "until" deadline to that time on the new clock (`KeepAwakePolicy.rezone`).
/// A session ends, and everything it started is released, on every path: stop, expiry, the app
/// quitting, a power switch (the assertion only), the toy switching off and Tinker quitting
/// (`shutdown()`, from the toy's `deactivate`). If Tinker dies, powerd drops the assertion itself.
///
/// Main thread only. `@Observable`, so the Settings page follows the state.
@MainActor
@Observable
final class KeepAwakeEngine {
    /// Where a change came from, so feedback shows only where it helps: the HUD appears for the
    /// shortcut and for changes nobody asked for (paused, resumed, ended), not for menu clicks.
    enum Origin {
        case shortcut, menu, automatic
    }

    private static let log = Logger(subsystem: "dev.tinker.app", category: "keep-awake")

    private(set) var policy: KeepAwakePolicy

    /// Called after every change the engine applies, including those with no event (a scope
    /// swap). `session` is the one the event is about: the ended one for `.stopped` and `.ended`.
    @ObservationIgnored var onChange: ((_ event: KeepAwakeEvent?, _ session: KeepAwakeSession?, _ origin: Origin) -> Void)?

    let settings: KeepAwakeSettingsStore
    private let sessions: KeepAwakeSessionStore
    /// What was last written to `sessions`, so a change that leaves the session alone (a scope
    /// swap) writes nothing.
    @ObservationIgnored private var persisted: KeepAwakeSession?

    @ObservationIgnored private var assertion: (held: PowerAssertion, key: AssertionKey)?
    @ObservationIgnored private var timer: DispatchSourceTimer?
    @ObservationIgnored private var armedDeadline: Date?
    @ObservationIgnored private var powerWatcher: PowerSourceSwitchWatcher?
    /// An exit source per running instance of the watched app, by pid.
    @ObservationIgnored private var appExits: [pid_t: DispatchSourceProcess] = [:]
    /// Instances whose exit already fired in this session: LaunchServices can list them for a
    /// moment longer, and a zombie still answers `kill(pid, 0)`.
    @ObservationIgnored private var exitedPIDs: Set<pid_t> = []
    /// The session `exitedPIDs` belongs to.
    @ObservationIgnored private var exitsSession: KeepAwakeSession?
    @ObservationIgnored private var wakeObservers: [(NotificationCenter, NSObjectProtocol)] = []
    /// Set when the clock or the time zone changes: the held assertion's timeout and name were
    /// worked out on the old clock, so the next reconcile replaces a timed one even though the
    /// session and scope are the same.
    @ObservationIgnored private var assertionIsStale = false

    /// What the current assertion was made for: a new session or scope needs a new one, since an
    /// assertion's type and name are fixed when it is created.
    private struct AssertionKey: Equatable {
        let scope: KeepAwakeScope
        let session: KeepAwakeSession
    }

    init(settings: KeepAwakeSettingsStore, sessions: KeepAwakeSessionStore) {
        self.settings = settings
        self.sessions = sessions
        policy = KeepAwakePolicy(options: settings.load().options)
    }

    // MARK: Commands

    func start(_ request: KeepAwakeRequest, origin: Origin) {
        let now = Date()
        exitedPIDs = []   // a fresh session; an old one's exits say nothing about it
        let event = policy.start(request, conditions(now: now, app: Self.app(of: request)))
        // A session that couldn't begin (its app already quit) never existed; describe it anyway.
        let about = policy.session ?? KeepAwakeSession(request, startedAt: now)
        commit(event, about: about, origin: origin)
    }

    func stop(origin: Origin) {
        let ending = policy.session
        commit(policy.stop(), about: ending, origin: origin)
    }

    /// The shortcut: stops a running session, or starts the one Settings picked for it.
    func toggle(origin: Origin) {
        if policy.session != nil {
            stop(origin: origin)
        } else {
            start(settings.load().shortcutRequest, origin: origin)
        }
    }

    func setScope(_ scope: KeepAwakeScope) {
        setOptions(settings.update { $0.options.scope = scope }.options)
    }

    func setOnlyOnPower(_ onlyOnPower: Bool) {
        setOptions(settings.update { $0.options.onlyOnPower = onlyOnPower }.options)
    }

    /// Picks up the session a previous run left, if it is still valid (`KeepAwakePolicy.restore`):
    /// a timed one with the time that was left, never more; an app one only if the app still runs.
    /// A stale record is erased. Silent: there is no event, so no HUD, only the menu-bar dot and
    /// menu row coming back (through `onChange`). Call once, right after `onChange` is set.
    func restoreSaved() {
        guard let saved = sessions.load() else { return }
        let app = saved.request.flatMap(Self.app(of:))
        exitedPIDs = []
        guard policy.restore(saved, conditions(now: Date(), app: app)) else {
            sessions.save(nil)
            return
        }
        persisted = policy.session
        Self.log.notice("resumed the session from before the relaunch")
        // Holds the assertion (with the time left as its timeout), arms the deadline timer and
        // the observers. If IOKit refuses, this stops the session and clears the record.
        commit(nil, about: policy.session, origin: .automatic)
    }

    /// Forgets the saved session without touching the running one: the toy was switched off, which
    /// ends a session for good (unlike Tinker quitting, which must leave it for the next launch).
    func discardSavedSession() {
        persisted = nil
        sessions.save(nil)
    }

    /// Releases everything without an event: the toy is switching off or Tinker is quitting.
    /// The saved session is left as it is, so a quit can resume it; `discardSavedSession()` is
    /// for the switch-off.
    func shutdown() {
        if policy.session != nil { Self.log.notice("session dropped: Keep Awake is shutting down") }
        policy.stop()
        onChange = nil
        reconcile()
    }

    // MARK: Applying the policy

    private func setOptions(_ options: KeepAwakeOptions) {
        let event = policy.setOptions(options, conditions(now: Date(), app: policy.session?.app))
        commit(event, about: policy.session, origin: .menu)
    }

    /// Asks the policy again with fresh conditions.
    private func reevaluate() {
        guard let current = policy.session else { return }
        let event = policy.update(conditions(now: Date(), app: current.app))
        commit(event, about: policy.session ?? current, origin: .automatic)
    }

    private func commit(_ event: KeepAwakeEvent?, about session: KeepAwakeSession?, origin: Origin) {
        var event = event
        // A refused assertion has already ended the session: report that, not what was asked.
        if !reconcile() { event = .stopped }
        if persisted != policy.session {
            persisted = policy.session
            sessions.save(policy.session)
        }
        if let event { log(event, session: session, origin: origin) }
        onChange?(event, session, origin)
    }

    /// Makes the held assertion, the timer and the observers match `policy`. False if the policy
    /// asked for an assertion IOKit refused, which stops the session.
    @discardableResult
    private func reconcile() -> Bool {
        let held = reconcileAssertion()
        reconcileTimer()
        reconcileObservers()
        return held
    }

    private func reconcileAssertion() -> Bool {
        var wanted: AssertionKey?
        if case .holding(let scope) = policy.state, let session = policy.session {
            wanted = AssertionKey(scope: scope, session: session)
        }
        let stale = assertionIsStale && wanted?.session.deadline != nil
        assertionIsStale = false
        guard wanted != assertion?.key || stale else { return true }
        var succeeded = true
        let old = assertion
        assertion = nil
        if let wanted {
            let name = KeepAwakeText.assertionName(wanted.session, calendar: .current, time: KeepAwakeClock.time)
            do {
                // Made before the old one goes, so a scope swap never leaves a gap.
                let held = try PowerAssertion(type: wanted.scope.assertionType, name: name,
                                              timeout: wanted.session.remaining(at: Date()))
                assertion = (held, wanted)
                Self.log.notice("holding \(held.type, privacy: .public) \(held.idText, privacy: .public): \(name, privacy: .public)")
            } catch {
                // Not expected (any process may assert), but a session that holds nothing must not
                // claim to: end it, which the caller's onChange then reports.
                Self.log.error("creating \(wanted.scope.assertionType, privacy: .public) failed (\(String(describing: error), privacy: .public)); stopping the session")
                policy.stop()
                succeeded = false
            }
        }
        if let old {
            old.held.release()
            Self.log.notice("released \(old.held.type, privacy: .public) \(old.held.idText, privacy: .public)")
        }
        return succeeded
    }

    private func reconcileTimer() {
        let deadline = policy.nextCheck
        guard deadline != armedDeadline else { return }
        timer?.cancel()
        timer = nil
        armedDeadline = deadline
        guard let deadline else { return }
        let remaining = max(0, deadline.timeIntervalSinceNow)
        let leeway = KeepAwakePolicy.timerLeeway(forRemaining: remaining)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        // Wall time, not uptime: a deadline is a moment on the clock, and it must pass while the
        // Mac sleeps too (an uptime deadline would stretch by however long it slept).
        timer.schedule(wallDeadline: .now() + remaining, leeway: .milliseconds(Int(leeway * 1000)))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                // One-shot: forget it, so a policy that isn't done yet (the clock moved back)
                // gets a fresh one armed by the reconcile this triggers.
                self.armedDeadline = nil
                self.reevaluate()
            }
        }
        timer.resume()
        self.timer = timer
    }

    private func reconcileObservers() {
        let session = policy.session

        let wantsPower = session != nil && policy.options.onlyOnPower
        if wantsPower, powerWatcher == nil {
            let watcher = PowerSourceSwitchWatcher { [weak self] in self?.reevaluate() }
            if !watcher.isWatching {
                Self.log.error("can't follow the power adapter: IOPSCreateLimitedPowerNotification failed")
            }
            powerWatcher = watcher
        } else if !wantsPower, let watcher = powerWatcher {
            watcher.stop()
            powerWatcher = nil
        }

        // Every live instance of the watched app, re-read on each change: an instance launched
        // since the start is picked up when an older one quits, and keeps the session going.
        if session != exitsSession {
            exitsSession = session
            exitedPIDs = []
        }
        let instances = session?.app.map(livePIDs(of:)) ?? []
        for (pid, source) in appExits where !instances.contains(pid) {
            source.cancel()
            appExits[pid] = nil
        }
        for pid in instances where appExits[pid] == nil {
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.appExited(pid) }
            }
            source.resume()
            appExits[pid] = source
        }

        let wantsWake = session != nil
        if wantsWake, wakeObservers.isEmpty {
            let workspace = NSWorkspace.shared.notificationCenter
            let wake = workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reevaluate() }
            }
            let clock = NotificationCenter.default.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.clockChanged() }
            }
            let zone = NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.timeZoneChanged() }
            }
            wakeObservers = [(workspace, wake), (NotificationCenter.default, clock), (NotificationCenter.default, zone)]
        } else if !wantsWake, !wakeObservers.isEmpty {
            for (center, observer) in wakeObservers { center.removeObserver(observer) }
            wakeObservers = []
        }
    }

    /// The clock was set. The deadline is a moment on the clock, so the policy and the wall timer
    /// follow by themselves; the assertion's timeout was handed to powerd as seconds from its
    /// making (with the clock set back, it could go early while Tinker still shows the session),
    /// so a timed one is made again.
    private func clockChanged() {
        assertionIsStale = true
        reevaluate()
    }

    /// The time zone changed: an "until" session keeps its time on the new clock (or ends, if the
    /// new clock is already past it), and a timed assertion is made again with its name in the
    /// new zone. The system zone is re-read first, in case Foundation still has the old one.
    private func timeZoneChanged() {
        guard let current = policy.session else { return }
        NSTimeZone.resetSystemTimeZone()
        assertionIsStale = true
        let event = policy.rezone(conditions(now: Date(), app: current.app), calendar: .current)
        commit(event, about: policy.session ?? current, origin: .automatic)
    }

    private func appExited(_ pid: pid_t) {
        appExits.removeValue(forKey: pid)?.cancel()
        exitedPIDs.insert(pid)
        reevaluate()
    }

    // MARK: Reading the world

    private func conditions(now: Date, app: KeepAwakeApp?) -> KeepAwakeConditions {
        KeepAwakeConditions(now: now,
                            onBattery: PowerSourceSwitchWatcher.isOnBattery,
                            appRunning: app.map { !livePIDs(of: $0).isEmpty } ?? true)
    }

    private static func app(of request: KeepAwakeRequest) -> KeepAwakeApp? {
        if case .whileRunning(let app) = request { return app }
        return nil
    }

    /// The app's live instances: by bundle ID, so a second copy keeps the session, else by pid.
    private func livePIDs(of app: KeepAwakeApp) -> Set<pid_t> {
        let candidates: [NSRunningApplication]
        if let bundleID = app.bundleID {
            candidates = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
        } else {
            candidates = NSRunningApplication(processIdentifier: app.pid).map { [$0] } ?? []
        }
        let exited = exitedPIDs
        return Set(candidates
            .filter { !$0.isTerminated }
            .map(\.processIdentifier)
            .filter { !exited.contains($0) && (kill($0, 0) == 0 || errno == EPERM) })
    }

    private func log(_ event: KeepAwakeEvent, session: KeepAwakeSession?, origin: Origin) {
        // "for 1 hour", "until 18:00", "while Parsec is running", "indefinitely".
        let what = session.map { session in
            let title = KeepAwakeText.title(session.request, now: session.started, calendar: .current, time: KeepAwakeClock.time)
            return title.prefix(1).lowercased() + title.dropFirst()
        } ?? "-"
        let text: String
        switch event {
        case .started: text = "started \(what)"
        case .stopped: text = "stopped \(what)"
        case .paused: text = "paused on battery"
        case .resumed: text = "resumed on power"
        case .ended(.expired): text = "ended: time's up (\(what))"
        case .ended(.appQuit): text = "ended: the app quit (\(what))"
        }
        Self.log.notice("\(text, privacy: .public) [\(String(describing: origin), privacy: .public)]")
    }
}

/// Clock times as the user's locale writes them ("18:00", "6:00 PM").
enum KeepAwakeClock {
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    static func time(_ date: Date) -> String { formatter.string(from: date) }
}
