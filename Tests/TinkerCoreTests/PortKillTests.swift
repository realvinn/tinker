import Testing
@testable import TinkerCore

private let me: UInt32 = 501
private let tinkerPID: Int32 = 4000

private func process(_ pid: Int32, _ name: String, path: String? = nil, folder: String? = nil,
                     started: Double? = 1000, owner: PortOwner? = nil) -> PortProcess {
    PortProcess(pid: pid, name: name, path: path ?? "/opt/homebrew/bin/\(name)", workingDirectory: folder,
                startedAt: started, owner: owner)
}

private func row(_ process: PortProcess, _ port: UInt16, _ proto: PortProtocol = .tcp) -> PortRow {
    PortRow(pid: process.pid, proto: proto, port: port, families: .ipv4, addresses: ["*"], process: process)
}

private let node = process(4242, "node", folder: "/Users/me/dev/app",
                           owner: PortOwner(pid: 600, name: "Terminal", bundleID: "com.apple.Terminal"))
private let controlCenter = process(700, "ControlCenter",
                                    path: "/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter")

private func owners(_ table: [Int32: UInt32]) -> (Int32) -> UInt32? { { table[$0] ?? me } }
private let noBundles: (Int32) -> String? = { _ in nil }

@Test func onlyTheUsersOwnNonSystemTCPListenersOnThatPortAreTargets() {
    let python = process(5000, "python3.13")
    let rows = [row(node, 3000), row(node, 3000), row(python, 3000, .udp), row(python, 8000)]
    let plan = PortKill.plan(port: 3000, rows: rows, ownPID: tinkerPID, ownUID: me, ownerUID: owners([:]),
                             bundlePath: noBundles, asking: false)
    #expect(plan.targets == [node])          // once, though it holds two sockets
    #expect(plan.spared.isEmpty)             // UDP and other ports don't count at all
}

@Test func tinkerSystemOtherUsersAndUnverifiableProcessesAreSpared() {
    let tinker = process(tinkerPID, "Tinker", path: "/Applications/Tinker.app/Contents/MacOS/Tinker")
    let daemon = process(90, "httpd", path: "/usr/sbin/httpd")
    let rootOwned = process(91, "nginx")
    var noPath = process(92, "mystery")
    noPath.path = nil
    let noStart = process(93, "deno", started: nil)
    let launchd = process(1, "launchd", path: "/sbin/launchd")
    let rows = [tinker, controlCenter, daemon, rootOwned, noPath, noStart, launchd, node].map { row($0, 7000) }
    let plan = PortKill.plan(port: 7000, rows: rows, ownPID: tinkerPID, ownUID: me,
                             ownerUID: { $0 == 91 ? 0 : me }, bundlePath: noBundles, asking: true)
    #expect(plan.targets == [node])
    #expect(plan.spared.map(\.reason) == [.tinker, .system, .system, .otherUser, .unverifiable, .unverifiable, .system])
}

@Test func anUnreadableOwnerIsUnverifiable() {
    let plan = PortKill.plan(port: 3000, rows: [row(node, 3000)], ownPID: tinkerPID, ownUID: me,
                             ownerUID: { _ in nil }, bundlePath: noBundles, asking: true)
    #expect(plan.targets.isEmpty)
    #expect(plan.spared == [PortKill.SparedProcess(process: node, reason: .unverifiable)])
}

// The apps listening on this Mac when the dry run was taken (2026-09-25).
private let spotify = process(5584, "Spotify", path: "/Applications/Spotify.app/Contents/MacOS/Spotify",
                              owner: PortOwner(pid: 5584, name: "Spotify", bundleID: "com.spotify.client"))
private let orbStackHelper = process(18457, "OrbStack Helper",
    path: "/Applications/OrbStack.app/Contents/Frameworks/OrbStack Helper.app/Contents/MacOS/OrbStack Helper",
    owner: PortOwner(pid: 18400, name: "OrbStack", bundleID: "dev.kdrag0n.MacVirt"))
private let bundles: (Int32) -> String? = {
    [5584: "/Applications/Spotify.app", 18400: "/Applications/OrbStack.app",
     600: "/System/Applications/Utilities/Terminal.app"][$0]
}
/// `python3 -m http.server` from Terminal: Command Line Tools' Python runs from inside a Python.app.
private let pythonServer = process(6100, "Python",
    path: "/Library/Developer/CommandLineTools/Library/Frameworks/Python3.framework/Versions/3.9/Resources/Python.app/Contents/MacOS/Python",
    folder: "/Users/me/site", owner: PortOwner(pid: 600, name: "Terminal", bundleID: "com.apple.Terminal"))

@Test func anAppsOwnProcessIsSparedUnlessTheButtonAsks() {
    let rows = [row(spotify, 57622), row(orbStackHelper, 57622), row(pythonServer, 57622), row(node, 57622)]
    let quiet = PortKill.plan(port: 57622, rows: rows, ownPID: tinkerPID, ownUID: me, ownerUID: owners([:]),
                              bundlePath: bundles, asking: false)
    #expect(quiet.targets == [pythonServer, node])     // started from Terminal: the user's servers
    #expect(quiet.spared.map(\.reason) == [.app("Spotify"), .app("OrbStack")])
    #expect(quiet.apps.isEmpty)

    let asking = PortKill.plan(port: 57622, rows: rows, ownPID: tinkerPID, ownUID: me, ownerUID: owners([:]),
                               bundlePath: bundles, asking: true)
    #expect(asking.targets == [spotify, orbStackHelper, pythonServer, node])
    #expect(asking.spared.isEmpty)
    #expect(asking.apps == [5584: "Spotify", 18457: "OrbStack"])
}

@Test func anAppIsFoundByItsBundleOrElseItsPath() {
    // Owned by the app whose bundle holds it: the owner's name (Docker Desktop, not "Docker").
    let backend = process(700, "com.docker.backend", path: "/Applications/Docker.app/Contents/MacOS/com.docker.backend",
                          owner: PortOwner(pid: 650, name: "Docker Desktop", bundleID: "com.docker.docker"))
    #expect(PortKill.appName(of: backend, bundlePath: { $0 == 650 ? "/Applications/Docker.app" : nil }) == "Docker Desktop")
    // A helper running with no owning app: the outermost bundle in its path.
    var loose = orbStackHelper
    loose.owner = nil
    #expect(PortKill.appName(of: loose, bundlePath: noBundles) == "OrbStack")
    // Started from another app whose bundle doesn't hold it: the user's.
    #expect(PortKill.appName(of: pythonServer, bundlePath: bundles) == nil)
    // Not in a bundle at all.
    #expect(PortKill.appName(of: node, bundlePath: bundles) == nil)
    // A bundle path that merely starts the same doesn't count: /Applications/Spot isn't Spotify's.
    #expect(PortKill.appName(of: spotify, bundlePath: { _ in "/Applications/Spot" }) == "Spotify")   // falls back to its path
}

@Test func aCommandLineToolTheUserStartedIsTheirs() {
    let terminal = PortOwner(pid: 600, name: "Terminal", bundleID: "com.apple.Terminal")
    let nc = process(7100, "nc", path: "/usr/bin/nc", owner: terminal)
    let tunnel = process(7101, "ssh", path: "/usr/bin/ssh", owner: terminal)
    let orphanNC = process(7102, "nc", path: "/usr/bin/nc")                    // no owning app: a launchd job
    let rapportd = process(984, "rapportd", path: "/usr/libexec/rapportd")
    let daemonFromTerminal = process(7103, "sshd", path: "/usr/sbin/sshd", owner: terminal)
    let rows = [nc, tunnel, orphanNC, rapportd, daemonFromTerminal, controlCenter].map { row($0, 3000) }
    let plan = PortKill.plan(port: 3000, rows: rows, ownPID: tinkerPID, ownUID: me, ownerUID: owners([:]),
                             bundlePath: bundles, asking: true)
    #expect(plan.targets == [nc, tunnel])
    #expect(plan.spared.map(\.process.pid) == [7102, 984, 7103, 700])
    #expect(plan.spared.allSatisfy { $0.reason == .system })
    // Control Centre is its own app, which isn't "started from another app".
    var ownApp = controlCenter
    ownApp.owner = PortOwner(pid: 700, name: "Control Center", bundleID: "com.apple.controlcenter")
    #expect(PortKill.plan(port: 7000, rows: [row(ownApp, 7000)], ownPID: tinkerPID, ownUID: me, ownerUID: owners([:]),
                          bundlePath: bundles, asking: true).spared.map(\.reason) == [.system])
    #expect(PortKill.isCommandLineTool("/usr/bin/ruby"))
    #expect(PortKill.isCommandLineTool("/bin/sh"))
    #expect(PortKill.isCommandLineTool("/private/usr/bin/nc"))
    #expect(!PortKill.isCommandLineTool("/usr/libexec/rapportd"))
    #expect(!PortKill.isCommandLineTool("/usr/sbin/sshd"))
    #expect(!PortKill.isCommandLineTool("/usr/local/bin/node"))
}

@Test func systemExecutablesAreThoseMacOSShips() {
    #expect(PortKill.isSystemExecutable("/System/Library/CoreServices/ControlCenter.app/Contents/MacOS/ControlCenter"))
    #expect(PortKill.isSystemExecutable("/usr/libexec/rapportd"))
    #expect(PortKill.isSystemExecutable("/usr/sbin/cupsd"))
    #expect(PortKill.isSystemExecutable("/sbin/launchd"))
    #expect(PortKill.isSystemExecutable("/bin/sh"))
    #expect(PortKill.isSystemExecutable("/Library/Apple/System/Library/CoreServices/XProtect.app/Contents/MacOS/XProtect"))
    #expect(PortKill.isSystemExecutable("/private/usr/libexec/something"))
    #expect(!PortKill.isSystemExecutable("/usr/local/bin/node"))
    #expect(!PortKill.isSystemExecutable("/opt/homebrew/bin/postgres"))
    #expect(!PortKill.isSystemExecutable("/Applications/Docker.app/Contents/MacOS/com.docker.backend"))
    #expect(!PortKill.isSystemExecutable("/Users/me/.nvm/versions/node/v22/bin/node"))
    #expect(!PortKill.isSystemExecutable("/usrlocal/node"))
}

@Test func confirmationNamesTheProcessItsFolderAndApp() {
    let plan = PortKill.Plan(port: 3000, targets: [node],
                             spared: [PortKill.SparedProcess(process: controlCenter, reason: .system)])
    let text = PortKill.confirmation(plan, force: false, home: "/Users/me")
    #expect(text.message == "Quit node on port 3000?")
    #expect(text.detail.contains("node (PID 4242) in ~/dev/app, started from Terminal"))
    #expect(text.detail.contains("Left alone: ControlCenter (part of macOS)."))
    #expect(text.detail.contains("asked to quit"))

    let two = PortKill.Plan(port: 3000, targets: [node, process(5000, "bun", folder: "/")])
    let forced = PortKill.confirmation(two, force: true, home: "/Users/me")
    #expect(forced.message == "Force quit 2 processes on port 3000?")
    #expect(forced.detail.contains("bun (PID 5000)\n"))        // `/` isn't worth naming
    #expect(forced.detail.contains("without letting it save"))
}

@Test func theQuestionWarnsBeforeQuittingAnAppAndThenTakesAClick() {
    let plan = PortKill.plan(port: 55432, rows: [row(orbStackHelper, 55432), row(spotify, 55432)], ownPID: tinkerPID,
                             ownUID: me, ownerUID: owners([:]), bundlePath: bundles, asking: true)
    let text = PortKill.confirmation(plan, force: false, home: "/Users/me")
    #expect(text.message == "Quit 2 processes on port 55432?")
    #expect(text.detail.contains("OrbStack Helper is part of OrbStack, not a server you started: quitting it can take OrbStack down, with anything running in it."))
    #expect(text.detail.contains("Spotify is an app, not a server you started: quitting it quits Spotify."))
    #expect(!text.returnQuits)
    // A server of the user's alone: Return quits it.
    #expect(PortKill.confirmation(PortKill.Plan(port: 3000, targets: [node]), force: false).returnQuits)
}

@Test func anEmptyScanIsCheckedOverLoopback() {
    #expect(PortKill.emptyPortOutcome(loopbackAccepts: false) == .nothingListening)
    #expect(PortKill.emptyPortOutcome(loopbackAccepts: true) == .heldByAnotherUser)
    #expect(PortKill.emptyPortOutcome(loopbackAccepts: nil) == .nothingOfYours)
    #expect(PortKill.feedback(.heldByAnotherUser, port: 80, forced: false)
        == PortKill.Feedback(symbol: "lock.circle", title: "Port 80 is in use", subtitle: "Another user's process holds it"))
    #expect(PortKill.feedback(.nothingOfYours, port: 3000, forced: false)
        == PortKill.Feedback(symbol: "questionmark.circle", title: "Nothing to quit on 3000",
                             subtitle: "Nothing of yours listens on it"))
}

@Test func theOutcomeComparesPidAndStartTime() {
    // Gone: freed.
    #expect(PortKill.outcome(signalled: [node], port: 3000, rowsAfter: []) == .freed([node]))
    // Same pid and start: still there.
    #expect(PortKill.outcome(signalled: [node], port: 3000, rowsAfter: [row(node, 3000)]) == .stillListening([node]))
    // A restarted server (new pid, or the old pid recycled with a new start time) took it again.
    let restarted = process(4243, "node")
    #expect(PortKill.outcome(signalled: [node], port: 3000, rowsAfter: [row(restarted, 3000)]) == .takenAgain([restarted]))
    let recycled = process(4242, "node", started: 2000)
    #expect(PortKill.outcome(signalled: [node], port: 3000, rowsAfter: [row(recycled, 3000)]) == .takenAgain([recycled]))
    // Listeners on other ports or on UDP don't matter.
    #expect(PortKill.outcome(signalled: [node], port: 3000, rowsAfter: [row(node, 3001), row(node, 3000, .udp)]) == .freed([node]))
}

@Test func feedbackSaysWhatHappenedInShortLines() {
    #expect(PortKill.feedback(.nothingListening, port: 3000, forced: false)
        == PortKill.Feedback(symbol: "checkmark.circle", title: "Port 3000 is free", subtitle: "Nothing listens on it"))
    #expect(PortKill.progress([node], port: 3000, forced: false)
        == PortKill.Feedback(symbol: "stop.circle", title: "Freeing port 3000", subtitle: "Quitting node (PID 4242)"))
    #expect(PortKill.progress([node, controlCenter], port: 3000, forced: true).subtitle == "Force quitting node and 1 more")
    #expect(PortKill.feedback(.freed([node]), port: 3000, forced: false).subtitle == "Quit node (PID 4242)")
    #expect(PortKill.feedback(.freed([node, controlCenter]), port: 3000, forced: true).subtitle == "Force quit node and 1 more")
    let still = PortKill.feedback(.stillListening([node]), port: 3000, forced: false)
    #expect(still.title == "Port 3000 is still in use")
    #expect(still.subtitle == "Try Force Quit: node didn't quit")
    #expect(PortKill.feedback(.stillListening([node]), port: 3000, forced: true).subtitle == "node didn't exit")
    let spared = PortKill.feedback(.onlySpared([PortKill.SparedProcess(process: controlCenter, reason: .system)]),
                                   port: 7000, forced: false)
    #expect(spared.title == "Port 7000 left alone")
    #expect(spared.subtitle == "ControlCenter is part of macOS")
    #expect(PortKill.feedback(.onlySpared([PortKill.SparedProcess(process: orbStackHelper, reason: .app("OrbStack"))]),
                              port: 55432, forced: false).subtitle == "OrbStack Helper is part of OrbStack")
    #expect(PortKill.feedback(.onlySpared([PortKill.SparedProcess(process: spotify, reason: .app("Spotify")),
                                           PortKill.SparedProcess(process: controlCenter, reason: .system)]),
                              port: 57622, forced: false).subtitle == "Spotify is an app (+1)")
    #expect(PortKill.feedback(.signalFailed([node]), port: 3000, forced: true)
        == PortKill.Feedback(symbol: "exclamationmark.triangle.fill", title: "Couldn't free port 3000",
                             subtitle: "macOS refused to stop node"))
    #expect(PortKill.feedback(.takenAgain([node]), port: 3000, forced: false).subtitle == "node (PID 4242) took it")
    // Titles fit the HUD's one line: a five-digit port included, none is longer than 27 characters.
    let outcomes: [PortKill.Outcome] = [.nothingListening, .heldByAnotherUser, .nothingOfYours, .onlySpared([]),
                                        .signalFailed([node]), .freed([node]), .stillListening([node]), .takenAgain([node])]
    for outcome in outcomes {
        #expect(PortKill.feedback(outcome, port: 65535, forced: true).title.count <= 27)
    }
}
