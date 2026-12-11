import Foundation

// Quit Guard's pure half: its saved choices, which apps it leaves alone, and the hold state
// machine that turns "⌘Q went down / came up / time passed" into "show the hint", "show progress"
// and "quit now". The app layer claims ⌘Q, owns the timer and the HUD, and asks the system to
// quit the app. Time is passed in, so the tests run a hold without a clock.

/// The key Quit Guard guards: ⌘ with the key where Q sits on an ANSI keyboard (`kVK_ANSI_Q`). The
/// toy declares it as its one fixed shortcut, and the status menu asks whether it is claimed
/// before it draws ⌘Q beside "Quit Tinker". Here so both, and the tests, name the same key.
public enum QuitGuardKey {
    public static let combo = KeyCombo(keyCode: 0x0C, modifiers: [.command])
}

/// The app a ⌘Q hold is aimed at: whoever was in front when the key went down. The quit goes to
/// this process, not to whatever is in front when the hold completes.
public struct QuitGuardTarget: Equatable, Sendable {
    public let pid: Int32
    public let bundleID: String?
    /// The name the HUD shows ("Safari").
    public let name: String

    public init(pid: Int32, bundleID: String?, name: String) {
        self.pid = pid; self.bundleID = bundleID; self.name = name
    }
}

/// Quit Guard's saved choices.
public struct QuitGuardSettings: Equatable, Sendable {
    /// How long ⌘Q must be held, in seconds.
    public var holdSeconds: Double
    /// Bundle ids (lower case) whose ⌘Q is left alone: Quit Guard lets the key through to them
    /// while they are in front.
    public var neverGuard: [String]

    public static let holdRange: ClosedRange<Double> = 0.3...2.0
    public static let defaultHoldSeconds = 0.6

    /// Where the list starts: remote-desktop and virtual-machine clients, which forward ⌘Q to the
    /// machine they show (a held ⌘Q there would never reach it), and Apple's screen-sharing apps.
    /// Games aren't listed: there are too many, and the user adds the ones that need it. A wrong or
    /// retired id here only means that app isn't recognised.
    public static let defaultNeverGuard: [String] = [
        "tv.parsec.www",
        "com.apple.screensharing",
        "com.apple.remotedesktop",
        "com.microsoft.rdc.macos",
        "com.p5sys.jump.mac.viewer",
        "com.teamviewer.teamviewer",
        "com.philandro.anydesk",
        "com.moonlight-stream.moonlight",
        "com.valvesoftware.steamlink",
        "com.parallels.desktop.console",
        "com.vmware.fusion",
        "org.virtualbox.app.virtualboxvm",
        "com.utmapp.utm",
    ]

    public init(holdSeconds: Double = defaultHoldSeconds, neverGuard: [String] = defaultNeverGuard) {
        self.holdSeconds = Self.holdRange.clamp(holdSeconds)
        self.neverGuard = neverGuard
    }
}

extension ClosedRange where Bound == Double {
    fileprivate func clamp(_ value: Double) -> Double {
        value.isNaN ? lowerBound : Swift.min(Swift.max(value, lowerBound), upperBound)
    }
}

/// Persists `QuitGuardSettings` through the `KeyValueStore` seam, under `quit-guard.*`. A list
/// never saved is the default list; one saved empty stays empty.
public final class QuitGuardSettingsStore {
    private let store: KeyValueStore
    public init(store: KeyValueStore) { self.store = store }

    static let holdKey = "quit-guard.holdSeconds"
    static let neverGuardKey = "quit-guard.neverGuard"

    public func load() -> QuitGuardSettings {
        // Saved as a Float; hundredths undo its rounding (0.6 comes back as 0.6000000238).
        let hold = store.float(forKey: Self.holdKey).map { (Double($0) * 100).rounded() / 100 }
            ?? QuitGuardSettings.defaultHoldSeconds
        let list: [String]
        if let saved = store.string(forKey: Self.neverGuardKey) {
            var seen = Set<String>()   // a hand-edited duplicate would be two rows with one identity
            list = saved.split(separator: "\n").map { String($0).lowercased() }.filter { !$0.isEmpty && seen.insert($0).inserted }
        } else {
            list = QuitGuardSettings.defaultNeverGuard
        }
        return QuitGuardSettings(holdSeconds: hold, neverGuard: list)
    }

    public func save(_ settings: QuitGuardSettings) {
        store.setFloat(Float(settings.holdSeconds), forKey: Self.holdKey)
        var seen = Set<String>()
        let list = settings.neverGuard.map { $0.lowercased() }.filter { !$0.isEmpty && seen.insert($0).inserted }
        store.setString(list.joined(separator: "\n"), forKey: Self.neverGuardKey)
    }
}

/// Which apps Quit Guard leaves alone.
public enum QuitGuardRules {
    /// Never guarded, whatever the list says. Finder has no Quit (⌘Q does nothing there, and a
    /// terminate request would only make it relaunch); the Dock and the login window are the
    /// system's; Tinker itself quits at once, as it does without the toy, because its ⌘Q is in
    /// its own menu and a held key there would be a hold on the app that is showing the hold.
    public static let alwaysPassThrough: Set<String> = [
        "com.apple.finder", "com.apple.dock", "com.apple.loginwindow", "dev.tinker.app",
    ]

    /// True when ⌘Q in this app should be held. An app with no bundle id (a bare executable) is
    /// guarded: it is still an app someone can quit by accident.
    public static func guards(bundleID: String?, neverGuard: [String]) -> Bool {
        guard let id = bundleID?.lowercased() else { return true }
        return !alwaysPassThrough.contains(id) && !neverGuard.contains(id)
    }

    /// True for an app the list cannot change: no point offering to stop guarding it.
    public static func isAlwaysPassThrough(bundleID: String?) -> Bool {
        bundleID.map { alwaysPassThrough.contains($0.lowercased()) } ?? false
    }
}

/// What the hold machine asks the app layer to do next.
public enum QuitGuardStep: Equatable, Sendable {
    /// Nothing to do.
    case none
    /// ⌘Q went down on an app that is guarded: show the hint with an empty bar and start ticking.
    case began(QuitGuardTarget)
    /// Still held: fill the bar to `fraction` (0...1).
    case progress(QuitGuardTarget, fraction: Double)
    /// Held long enough: ask this app to quit.
    case quit(QuitGuardTarget)
    /// The hold ended early and nothing was quit.
    case cancelled(QuitGuardTarget, QuitGuardCancel)
    /// A completed hold is over (key up, ⌘ up, or a safety limit): stop ticking.
    case finished
}

public enum QuitGuardCancel: Equatable, Sendable {
    /// Q came back up first: the quick press the guard exists for.
    case released
    /// ⌘ came up without Q's release being seen (Carbon doesn't promise it).
    case commandReleased
    /// Another app came to the front mid-hold: the hold was for the old one.
    case appChanged
}

/// One ⌘Q hold, from key down to key up. A value type: the toy keeps one and feeds it what happens.
///
/// - Key auto-repeat: a press while a hold is running (or already completed) is ignored, so a
///   repeating key neither restarts the hold nor asks twice. Carbon is not known to repeat hotkey
///   presses at all; this makes it not matter.
/// - A key-up that never arrives (⌘ let go first, a stuck event) is caught by `tick`: it is told
///   whether ⌘ is still down and cancels when it is not, and a completed hold forgets itself after
///   `quitSentTimeout`, so the next ⌘Q is never swallowed by a hold that never ended.
/// - The app changing mid-hold cancels it (a hold is for the app it started on).
public struct QuitGuardHold: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        case holding(QuitGuardTarget, since: TimeInterval)
        /// The quit was asked for; waiting for the key to come up.
        case quitSent(QuitGuardTarget, at: TimeInterval)
    }

    public private(set) var phase: Phase = .idle
    public var holdSeconds: TimeInterval
    /// How long a completed hold waits for the key to come up before forgetting it.
    public static let quitSentTimeout: TimeInterval = 3

    public init(holdSeconds: TimeInterval = QuitGuardSettings.defaultHoldSeconds) {
        self.holdSeconds = holdSeconds
    }

    /// True from `began` until the hold ends: the app layer ticks only while this is true, so Quit
    /// Guard costs nothing at rest.
    public var isActive: Bool { phase != .idle }

    /// ⌘Q went down. `target` is the frontmost app, nil when there is none.
    public mutating func press(target: QuitGuardTarget?, now: TimeInterval) -> QuitGuardStep {
        switch phase {
        case .holding:
            return .none   // auto-repeat
        case .quitSent(_, let at) where now - at <= Self.quitSentTimeout:
            return .none   // auto-repeat after the quit was asked for
        case .quitSent, .idle:
            guard let target else { phase = .idle; return .none }
            phase = .holding(target, since: now)
            return .began(target)
        }
    }

    /// Time passed while the app layer's timer runs. `commandDown` is whether ⌘ is physically
    /// down now; `frontmostPID` the pid of the app in front now.
    public mutating func tick(now: TimeInterval, commandDown: Bool, frontmostPID: Int32?) -> QuitGuardStep {
        switch phase {
        case .idle:
            return .none
        case .holding(let target, let since):
            if frontmostPID != target.pid { phase = .idle; return .cancelled(target, .appChanged) }
            if !commandDown { phase = .idle; return .cancelled(target, .commandReleased) }
            let elapsed = now - since
            if elapsed + 1e-6 >= holdSeconds {   // a monotonic clock's subtraction can land a hair short
                phase = .quitSent(target, at: now)
                return .quit(target)
            }
            return .progress(target, fraction: max(0, min(1, elapsed / holdSeconds)))
        case .quitSent(_, let at):
            if !commandDown || now - at > Self.quitSentTimeout { phase = .idle; return .finished }
            return .none
        }
    }

    /// Q came back up.
    public mutating func release(now: TimeInterval) -> QuitGuardStep {
        switch phase {
        case .idle:
            return .none
        case .holding(let target, _):
            phase = .idle
            return .cancelled(target, .released)
        case .quitSent:
            phase = .idle
            return .finished
        }
    }

    /// Drops whatever is running (the toy is switching off, or the key was handed back).
    public mutating func reset() { phase = .idle }
}

/// The words Quit Guard shows.
public enum QuitGuardText {
    /// The HUD title while ⌘Q is down or was let go too early. ⌘Q is fixed, so it may be named.
    public static func hint(_ appName: String) -> String { "Hold ⌘Q to quit \(appName)" }

    /// The HUD title once the hold completed.
    public static func quitting(_ appName: String) -> String { "Quitting \(appName)" }

    /// The menu row that adds the front app to the never-guard list, or takes it off.
    public static func menuRow(appName: String, isGuarded: Bool) -> String {
        isGuarded ? "Stop Guarding \(appName)" : "Guard \(appName) Again"
    }

    /// "1.0 seconds" is "1 second" to a person.
    public static func seconds(_ value: Double) -> String {
        let text = String(format: "%.1f", value)
        return text == "1.0" ? "1 second" : "\(text) seconds"
    }
}
