import AppKit
import Darwin
import TinkerCore

/// Runs the mixer's timed mutes ("Mute for 15 Minutes", "for 1 Hour", "Until It Quits"): keeps
/// them saved (`TimedMutes`, in defaults), so they survive a relaunch, and says when each app's
/// mute has run out. The mute itself is an ordinary saved mute; the toy unmutes on `onExpire`.
///
/// Nothing runs at rest. While mutes are pending it holds only what can end one:
/// - one wall-clock timer, with leeway, for the soonest deadline. Wall time, not uptime: "for 1
///   hour" is a moment on the clock, so it passes while the Mac sleeps (an uptime timer would
///   stretch by however long it slept), and a wake observer catches up at once;
/// - one kernel exit source per process waited on ("until it quits"). NSWorkspace's terminate
///   notification misses processes that aren't regular apps, and a crash or force quit counts the
///   same.
///
/// `start()` first ends what ran out while Tinker (or the toy) was off: a passed deadline, or a
/// process that is gone or whose pid now belongs to a later process. `stop()` drops the timer and
/// the watches and keeps the entries saved.
///
/// Main thread only.
final class TimedMuteKeeper {
    /// The keys whose mute ran out: unmute them. After the entries are gone and saved.
    var onExpire: (([String]) -> Void)?
    /// The pending set changed, for the mixer rows' "Muted until …" lines.
    var onChange: (([String: TimedMuteEnd]) -> Void)?

    private let store: KeyValueStore
    private var mutes: TimedMutes
    private var running = false
    private var timer: DispatchSourceTimer?
    private var armedDeadline: Date?
    private var exits: [Int32: DispatchSourceProcess] = [:]
    private var wakeObserver: NSObjectProtocol?

    init(store: KeyValueStore) {
        self.store = store
        mutes = TimedMutes(stored: store.string(forKey: TimedMutes.storageKey))
    }

    deinit { disarm() }

    var ends: [String: TimedMuteEnd] { mutes.ends }

    func start() {
        guard !running else { return }
        running = true
        var ended = mutes.expire(now: Date())
        ended += mutes.pruneExited { pid, started in
            guard let actual = ProcessStart.time(of: pid) else { return false }
            return TimedMutes.sameStart(recorded: started, actual: actual)
        }
        commit(ended: ended, reason: "ran out while Tinker was off")
    }

    func stop() {
        guard running else { return }
        running = false
        disarm()
    }

    /// When a mute chosen now would end: in `choice.duration` from now, or when `pid` exits. Nil
    /// for "until it quits" without a live process (it quit since the menu opened), so the caller
    /// can refuse before muting anything.
    static func end(for choice: TimedMuteChoice, pid: Int32?) -> TimedMuteEnd? {
        if let duration = choice.duration { return .at(Date(timeIntervalSinceNow: duration)) }
        guard let pid, let started = ProcessStart.time(of: pid) else { return nil }
        return .quits(pid: pid, started: started)
    }

    /// Starts `key`'s timed mute (the caller has saved the mute itself), replacing any earlier one.
    func mute(_ key: String, until end: TimedMuteEnd) {
        guard mutes.set(end, for: key) else { return }
        audioLog.notice("timed mute for \(key, privacy: .public) until \(Self.describe(end), privacy: .public)")
        commit(ended: [], reason: "")
    }

    /// `key` was muted or unmuted some other way: its timer no longer applies.
    func clear(_ key: String) {
        guard mutes.clear(key) else { return }
        audioLog.notice("timed mute for \(key, privacy: .public) cleared")
        commit(ended: [], reason: "")
    }

    // MARK: Private

    private static func describe(_ end: TimedMuteEnd) -> String {
        switch end {
        case .at(let date): return date.formatted(.iso8601)
        case .quits(let pid, _): return "pid \(pid) quits"
        }
    }

    /// Saves, re-arms what the pending set needs, and reports the ended keys.
    private func commit(ended: [String], reason: String) {
        store.setString(mutes.stored, forKey: TimedMutes.storageKey)
        if running { rearm() }
        onChange?(mutes.ends)
        guard !ended.isEmpty else { return }
        audioLog.notice("timed mute ended (\(reason, privacy: .public)): \(ended.joined(separator: ", "), privacy: .public)")
        onExpire?(ended)
    }

    private func rearm() {
        armTimer(for: mutes.nextDeadline)
        watchExits(mutes.watchedPIDs)
        let wantsWake = mutes.nextDeadline != nil
        if wantsWake, wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                    self?.deadlinePassed()
                }
        } else if !wantsWake, let observer = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            wakeObserver = nil
        }
    }

    private func armTimer(for deadline: Date?) {
        guard deadline != armedDeadline else { return }
        timer?.cancel()
        timer = nil
        armedDeadline = deadline
        guard let deadline else { return }
        let remaining = max(0, deadline.timeIntervalSinceNow)
        let leeway = TimedMutes.leeway(forRemaining: remaining)
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(wallDeadline: .now() + remaining, leeway: .milliseconds(Int(leeway * 1000)))
        timer.setEventHandler { [weak self] in
            // One-shot: forget it, so the re-arm after the expiry books the next deadline.
            self?.armedDeadline = nil
            self?.deadlinePassed()
        }
        timer.resume()
        self.timer = timer
    }

    private func deadlinePassed() {
        guard running else { return }
        let ended = mutes.expire(now: Date())
        if ended.isEmpty {
            rearm()   // early (a wake before the deadline): book it again
        } else {
            commit(ended: ended, reason: "time's up")
        }
    }

    private func watchExits(_ pids: Set<Int32>) {
        for (pid, source) in exits where !pids.contains(pid) {
            source.cancel()
            exits[pid] = nil
        }
        for pid in pids where exits[pid] == nil {
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            source.setEventHandler { [weak self] in self?.processExited(pid) }
            source.resume()
            exits[pid] = source
            // Gone before the source was armed: the kernel won't report an exit that already
            // happened. Checked after arming, so an exit in between isn't lost either.
            if kill(pid, 0) != 0, errno == ESRCH {
                DispatchQueue.main.async { [weak self] in self?.processExited(pid) }
            }
        }
    }

    private func processExited(_ pid: Int32) {
        guard running else { return }
        exits.removeValue(forKey: pid)?.cancel()
        let ended = mutes.processExited(pid: pid)
        guard !ended.isEmpty else { return }
        commit(ended: ended, reason: "it quit")
    }

    private func disarm() {
        timer?.cancel()
        timer = nil
        armedDeadline = nil
        for source in exits.values { source.cancel() }
        exits = [:]
        if let observer = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            wakeObserver = nil
        }
    }
}

/// When a process started, from the kernel (`proc_pidinfo`, which also answers for other users'
/// processes): tells a process from a later one that reuses its pid.
enum ProcessStart {
    /// Seconds since 1970, or nil when there is no such process.
    static func time(of pid: Int32) -> TimeInterval? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000
    }
}
