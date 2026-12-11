import Foundation

/// The Touch Bar's kill-port button, decided apart from libproc, signals and AppKit so it can be
/// tested: which processes listening on a TCP port may be quit, what to ask first, and what to
/// say afterwards. The app side scans with `PortScanner`, signals with `ProcessKiller` and shows
/// the result in the Glass HUD.
public enum PortKill {
    /// Why a process listening on the port is left alone, whatever the button says.
    public enum Spared: Equatable, Sendable {
        /// Tinker itself.
        case tinker
        /// Owned by root or another user: not ours to stop (and the kernel would refuse).
        case otherUser
        /// Part of macOS: it runs from /System, /usr, /bin, /sbin or /Library/Apple, like Control
        /// Centre's AirPlay Receiver on 5000 and 7000 or rapportd. It runs as the user, so only
        /// its path tells it apart. A /usr/bin or /bin tool the user started from an app (an
        /// `ssh -L 3000:…` tunnel or `nc -l` in Terminal) is theirs, though.
        case system
        /// One of an app's own processes (Spotify, or OrbStack's helper, which holds every
        /// published container port): quitting it takes the app down, and whatever runs in it,
        /// not a server the user started. Spared only when the button doesn't ask first;
        /// otherwise it is a target and the question says so. The app's name.
        case app(String)
        /// Its owner, executable or start time couldn't be read, so neither "not a system process"
        /// nor "not a recycled pid" can be checked.
        case unverifiable
    }

    public struct SparedProcess: Equatable, Sendable {
        public let process: PortProcess
        public let reason: Spared
        public init(process: PortProcess, reason: Spared) { self.process = process; self.reason = reason }
    }

    /// The processes listening on `port` over TCP, split into those the button may signal and
    /// those it leaves alone. A process appears once however many sockets it holds there.
    public struct Plan: Equatable, Sendable {
        public let port: UInt16
        public var targets: [PortProcess]
        public var spared: [SparedProcess]
        /// Targets that are an app's own processes (see `Spared.app`), by pid: the app's name.
        /// Only ever filled when asking first, and the question warns about each.
        public var apps: [Int32: String]

        public init(port: UInt16, targets: [PortProcess] = [], spared: [SparedProcess] = [],
                    apps: [Int32: String] = [:]) {
            self.port = port; self.targets = targets; self.spared = spared; self.apps = apps
        }
    }

    /// Splits the TCP listeners on `port` in `rows` (a `PortScanner` pass) into targets and spared
    /// processes, in row order. `ownerUID` reads a process's owner; nil counts as unverifiable.
    /// `bundlePath` is where the app with that pid is installed (its .app), to tell an app's own
    /// processes from servers started from one. `asking`: the button asks before signalling, so
    /// an app's process may be a target (in `apps`); without asking it is spared.
    /// UDP sockets are ignored: the button is for servers, which listen on TCP.
    public static func plan(port: UInt16, rows: [PortRow], ownPID: Int32, ownUID: UInt32,
                            ownerUID: (Int32) -> UInt32?, bundlePath: (Int32) -> String?,
                            asking: Bool) -> Plan {
        var plan = Plan(port: port)
        var seen: Set<Int32> = []
        for row in rows where row.port == port && row.proto == .tcp && seen.insert(row.pid).inserted {
            let process = row.process
            if let reason = spareReason(process, ownPID: ownPID, ownUID: ownUID, ownerUID: ownerUID) {
                plan.spared.append(SparedProcess(process: process, reason: reason))
            } else if let app = appName(of: process, bundlePath: bundlePath) {
                if asking {
                    plan.targets.append(process)
                    plan.apps[process.pid] = app
                } else {
                    plan.spared.append(SparedProcess(process: process, reason: .app(app)))
                }
            } else {
                plan.targets.append(process)
            }
        }
        return plan
    }

    private static func spareReason(_ process: PortProcess, ownPID: Int32, ownUID: UInt32,
                                    ownerUID: (Int32) -> UInt32?) -> Spared? {
        if process.pid == ownPID { return .tinker }
        // pid 0 is the kernel and 1 launchd: never signal either, whoever owns them.
        if process.pid <= 1 { return .system }
        guard let uid = ownerUID(process.pid) else { return .unverifiable }
        if uid != ownUID { return .otherUser }
        guard let path = process.path else { return .unverifiable }
        if isSystemExecutable(path), !(isCommandLineTool(path) && startedFromAnotherApp(process)) {
            return .system
        }
        // Without a start time `ProcessKiller.targetsSameProcess` refuses anyway; say so up front.
        if process.startedAt == nil { return .unverifiable }
        return nil
    }

    /// An executable macOS ships: under /System, /usr (but not /usr/local), /bin, /sbin or
    /// /Library/Apple. Homebrew (/opt/homebrew, /usr/local), apps and anything in a home folder
    /// are the user's.
    public static func isSystemExecutable(_ path: String) -> Bool {
        let resolved = withoutPrivate(path)
        if resolved.hasPrefix("/usr/local/") { return false }
        return ["/System/", "/usr/", "/bin/", "/sbin/", "/Library/Apple/"].contains { resolved.hasPrefix($0) }
    }

    /// A command-line tool macOS ships for people to run (/usr/bin, /bin: nc, ssh, ruby), as
    /// opposed to its daemons and agents (/usr/libexec, /usr/sbin, /sbin, /System), which are
    /// never the user's to quit.
    public static func isCommandLineTool(_ path: String) -> Bool {
        let resolved = withoutPrivate(path)
        return resolved.hasPrefix("/usr/bin/") || resolved.hasPrefix("/bin/")
    }

    /// Started from an app other than itself: Terminal or an IDE for a shell's children. Control
    /// Centre is its own app and rapportd belongs to none, so neither counts.
    private static func startedFromAnotherApp(_ process: PortProcess) -> Bool {
        process.owner.map { $0.pid != process.pid } == true
    }

    /// The app whose own process this is, by name (see `Spared.app`), or nil for anything else.
    /// Its executable lives inside an app bundle, and either inside the bundle of the app that
    /// owns it (Spotify itself; OrbStack Helper under OrbStack) or it has no other owning app
    /// (a helper running on its own). One started from another app is the user's: Python.app
    /// run from Terminal is a dev server, not an app.
    public static func appName(of process: PortProcess, bundlePath: (Int32) -> String?) -> String? {
        guard let path = process.path, let bundleEnd = path.range(of: ".app/") else { return nil }
        if let owner = process.owner {
            if let bundle = bundlePath(owner.pid), !bundle.isEmpty,
               path.hasPrefix(bundle.hasSuffix("/") ? bundle : bundle + "/") {
                return owner.name
            }
            if owner.pid != process.pid { return nil }
        }
        // The outermost bundle: OrbStack for .../OrbStack.app/Contents/Frameworks/OrbStack Helper.app/...
        let name = (String(path[..<bundleEnd.lowerBound]) as NSString).lastPathComponent
        return name.isEmpty ? process.name : name
    }

    private static func withoutPrivate(_ path: String) -> String {
        path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
    }

    // MARK: Asking first

    public struct Confirmation: Equatable, Sendable {
        public let message: String
        public let detail: String
        /// Whether Return may confirm a plain Quit. Not when an app would be quit: a reflexive
        /// Return mustn't take Spotify or OrbStack (and its containers) down, so that takes a click.
        public let returnQuits: Bool
    }

    /// The question before signalling, e.g. "Quit node on port 3000?" with one line per process
    /// ("node (PID 4242) in ~/dev/app, started from Terminal"), a warning for each app's own
    /// process and a line naming any spared ones. `home` abbreviates working folders to `~`.
    public static func confirmation(_ plan: Plan, force: Bool, home: String = NSHomeDirectory()) -> Confirmation {
        let verb = force ? "Force quit" : "Quit"
        let what = plan.targets.count == 1 ? plan.targets[0].name : "\(plan.targets.count) processes"
        // One paragraph for the processes, one for what quitting an app means, one for any
        // spared, one for what the button does.
        var paragraphs = [plan.targets.map { describe($0, home: home) }.joined(separator: "\n")]
        let warnings = plan.targets.compactMap { process in
            plan.apps[process.pid].map { appWarning(process, app: $0) }
        }
        if !warnings.isEmpty { paragraphs.append(warnings.joined(separator: "\n")) }
        if !plan.spared.isEmpty {
            paragraphs.append("Left alone: " + plan.spared.map { "\($0.process.name) (\(phrase($0)))" }
                .joined(separator: ", ") + ".")
        }
        paragraphs.append(force
            ? "Force quitting stops it at once, without letting it save or clean up."
            : "It's asked to quit, so it can clean up first.")
        return Confirmation(message: "\(verb) \(what) on port \(plan.port)?",
                            detail: paragraphs.joined(separator: "\n\n"),
                            returnQuits: warnings.isEmpty)
    }

    /// What quitting an app's own process really does.
    private static func appWarning(_ process: PortProcess, app: String) -> String {
        process.name == app
            ? "\(app) is an app, not a server you started: quitting it quits \(app)."
            : "\(process.name) is part of \(app), not a server you started: quitting it can take \(app) down, with anything running in it."
    }

    private static func describe(_ process: PortProcess, home: String) -> String {
        var text = "\(process.name) (PID \(process.pid))"
        if let folder = process.workingDirectory, folder != "/" {
            text += " in " + abbreviate(folder, home: home)
        }
        if let owner = process.owner, owner.pid != process.pid {
            text += ", started from \(owner.name)"
        }
        return text
    }

    private static func abbreviate(_ path: String, home: String) -> String {
        guard !home.isEmpty, home != "/" else { return path }
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    private static func phrase(_ spared: SparedProcess) -> String {
        switch spared.reason {
        case .tinker: return "that's Tinker"
        case .otherUser: return "another user's"
        case .system: return "part of macOS"
        case .app(let app): return spared.process.name == app ? "an app" : "part of \(app)"
        case .unverifiable: return "couldn't be checked"
        }
    }

    // MARK: Afterwards

    /// How a press ended.
    public enum Outcome: Equatable, Sendable {
        /// Nothing of the user's listens on the port, and a connection to it over loopback is
        /// refused: it is free.
        case nothingListening
        /// Nothing of the user's listens on the port, yet a connection to it over loopback is
        /// accepted: a process Tinker can't inspect holds it, another user's such as root's.
        case heldByAnotherUser
        /// Nothing of the user's listens on the port; whether a process Tinker can't inspect does
        /// couldn't be told.
        case nothingOfYours
        /// Something listens, but only processes the button never signals.
        case onlySpared([SparedProcess])
        /// The kernel refused the signal for these.
        case signalFailed([PortProcess])
        /// Every signalled process let go of the port, and nothing else took it.
        case freed([PortProcess])
        /// Some signalled processes (these) still listen.
        case stillListening([PortProcess])
        /// The signalled processes are gone but others listen now, e.g. a watcher that restarted
        /// the server.
        case takenAgain([PortProcess])
    }

    /// The outcome when the scan found no process on the port at all: the scan only sees the
    /// user's own processes, so a loopback connection (`loopbackAccepts`, nil when it couldn't be
    /// told) says whether the port is really free.
    public static func emptyPortOutcome(loopbackAccepts: Bool?) -> Outcome {
        switch loopbackAccepts {
        case false?: return .nothingListening
        case true?: return .heldByAnotherUser
        case nil: return .nothingOfYours
        }
    }

    /// The outcome once `signalled` were sent their signal and the port was scanned again
    /// (`rowsAfter`). A process counts as the same one only with the same pid and start time.
    public static func outcome(signalled: [PortProcess], port: UInt16, rowsAfter: [PortRow]) -> Outcome {
        var listeners: [PortProcess] = []
        var seen: Set<Int32> = []
        for row in rowsAfter where row.port == port && row.proto == .tcp && seen.insert(row.pid).inserted {
            listeners.append(row.process)
        }
        let still = signalled.filter { old in
            listeners.contains { $0.pid == old.pid && $0.startedAt == old.startedAt }
        }
        if !still.isEmpty { return .stillListening(still) }
        let newcomers = listeners.filter { new in
            !signalled.contains { $0.pid == new.pid && $0.startedAt == new.startedAt }
        }
        return newcomers.isEmpty ? .freed(signalled) : .takenAgain(newcomers)
    }

    /// What the Glass HUD shows. Its title and subtitle are one line each in a 280 pt capsule, so
    /// the title stays short ("Port 3000 is free") and the process goes in the subtitle.
    public struct Feedback: Equatable, Sendable {
        public let symbol: String
        public let title: String
        public let subtitle: String?
    }

    /// Shown the moment the signal is sent, until the rescans say how it went.
    public static func progress(_ targets: [PortProcess], port: UInt16, forced: Bool) -> Feedback {
        Feedback(symbol: "stop.circle", title: "Freeing port \(port)",
                 subtitle: "\(forced ? "Force quitting" : "Quitting") \(names(targets))")
    }

    public static func feedback(_ outcome: Outcome, port: UInt16, forced: Bool) -> Feedback {
        switch outcome {
        case .nothingListening:
            return Feedback(symbol: "checkmark.circle", title: "Port \(port) is free",
                            subtitle: "Nothing listens on it")
        case .heldByAnotherUser:
            return Feedback(symbol: "lock.circle", title: "Port \(port) is in use",
                            subtitle: "Another user's process holds it")
        case .nothingOfYours:
            return Feedback(symbol: "questionmark.circle", title: "Nothing to quit on \(port)",
                            subtitle: "Nothing of yours listens on it")
        case .onlySpared(let spared):
            let first = spared.first.map { "\($0.process.name) is \(phrase($0))" } ?? ""
            return Feedback(symbol: "hand.raised.fill", title: "Port \(port) left alone",
                            subtitle: first + (spared.count > 1 ? " (+\(spared.count - 1))" : ""))
        case .signalFailed(let processes):
            return Feedback(symbol: "exclamationmark.triangle.fill", title: "Couldn't free port \(port)",
                            subtitle: "macOS refused to stop \(shortNames(processes))")
        case .freed(let processes):
            return Feedback(symbol: "checkmark.circle.fill", title: "Port \(port) is free",
                            subtitle: "\(forced ? "Force quit" : "Quit") \(names(processes))")
        case .stillListening(let processes):
            let who = shortNames(processes)
            return Feedback(symbol: "exclamationmark.triangle.fill", title: "Port \(port) is still in use",
                            // The hint first: a long process name is what gets truncated.
                            subtitle: forced ? "\(who) didn't exit" : "Try Force Quit: \(who) didn't quit")
        case .takenAgain(let processes):
            return Feedback(symbol: "arrow.clockwise.circle", title: "Port \(port) is in use again",
                            subtitle: "\(names(processes)) took it")
        }
    }

    /// "node (PID 4242)", or "node and 2 more".
    private static func names(_ processes: [PortProcess]) -> String {
        guard let first = processes.first else { return "nothing" }
        if processes.count == 1 { return "\(first.name) (PID \(first.pid))" }
        return "\(first.name) and \(processes.count - 1) more"
    }

    /// "node", or "node and 2 more": for subtitles that need room for more words.
    private static func shortNames(_ processes: [PortProcess]) -> String {
        guard let first = processes.first else { return "nothing" }
        return processes.count == 1 ? first.name : "\(first.name) and \(processes.count - 1) more"
    }
}
