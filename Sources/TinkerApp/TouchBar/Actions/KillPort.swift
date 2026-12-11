import AppKit
import os
import TinkerCore

private let log = Logger(subsystem: "dev.tinker.app", category: "ports")

/// The Touch Bar's kill-port button (`{"type":"killPort","port":3000}`): quits whatever of the
/// user's own is listening on a TCP port, such as a dev server left running.
///
/// One press: a libproc scan (`PortScanner`, a few ms off the main thread), `PortKill.plan` to
/// spare Tinker, macOS's own and other users' processes (and apps', unless it asks first), a
/// confirmation unless the config turns it off, the signal through `ProcessKiller` after its
/// pid-reuse check, then a rescan or two to tell whether the port is free. The Glass HUD shows
/// how it went. Nothing runs between presses.
@MainActor
enum KillPort {
    /// Ports with a press still in progress (scan, dialog or follow-up); another press on one is
    /// ignored rather than stacking a second dialog or signal.
    private static var busy: Set<UInt16> = []
    /// A confirmation is on screen. A press on another port meanwhile is turned away rather than
    /// stacking a second modal alert inside the first. Reachable because the alert's modal loop
    /// doesn't hold the main queue (see `decide`): that press's scan completes during it.
    private static var asking = false
    /// When to look again after signalling: most servers close their socket within half a second,
    /// and a slower shutdown gets one more look before it counts as still listening.
    private static let followUps: [TimeInterval] = [0.5, 1.5]

    static func run(port: UInt16, confirm: Bool, force: Bool) {
        guard busy.insert(port).inserted else {
            log.info("port \(port, privacy: .public): a press is already in progress")
            return
        }
        PortScanner().scan { result in
            decide(port: port, confirm: confirm, force: force, rows: result.rows)
        }
    }

    /// Runs in `PortScanner`'s completion, a main-queue block.
    private static func decide(port: UInt16, confirm: Bool, force: Bool, rows: [PortRow]) {
        let plan = PortKill.plan(port: port, rows: rows, ownPID: getpid(), ownUID: getuid(),
                                 ownerUID: ProcessLookup.ownerUID,
                                 bundlePath: { NSRunningApplication(processIdentifier: $0)?.bundleURL?.path },
                                 asking: confirm)
        for spared in plan.spared {
            log.info("port \(port, privacy: .public): leaving \(spared.process.name, privacy: .public) (\(spared.process.pid, privacy: .public)) alone: \(String(describing: spared.reason), privacy: .public)")
        }
        guard !plan.targets.isEmpty else {
            if plan.spared.isEmpty {
                finishEmpty(port, forced: force)
            } else {
                finish(port, .onlySpared(plan.spared), forced: force)
            }
            return
        }
        guard confirm else {
            signal(plan, forced: force)
            return
        }
        // Not from this main-queue block: libdispatch doesn't drain the main queue again while
        // one of its blocks runs, so a modal loop in here would hold every main-queue delivery
        // in Tinker (Per-App Audio's process and device updates, notification observers,
        // @MainActor tasks, the HUD) for as long as the alert stays up, however long that is
        // (measured: a main-queue asyncAfter meant to close an alert never ran). From a run-loop
        // block the modal loop services the main queue like any other run loop pass.
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated {
                switch ask(plan, force: force) {
                case .quit: signal(plan, forced: false)
                case .forceQuit: signal(plan, forced: true)
                case .cancel:
                    log.info("port \(port, privacy: .public): cancelled")
                    busy.remove(port)
                }
            }
        }
    }

    // MARK: Asking first

    private enum Choice { case quit, forceQuit, cancel }

    /// A modal alert: the configured way (Quit, or Force Quit with `force`) comes first, the other
    /// one click away, and Cancel answers Esc. Force Quit is marked destructive, which (on 27)
    /// also takes Return away from it, so Return only ever confirms a plain Quit, and not even
    /// that when an app's own process would be quit (`returnQuits`). Tinker is a menu-bar app,
    /// so it comes forward for the alert and then hands focus back to the app the user was in.
    private static func ask(_ plan: PortKill.Plan, force: Bool) -> Choice {
        guard !asking else {
            log.info("port \(plan.port, privacy: .public): another confirmation is up")
            return .cancel
        }
        asking = true
        defer { asking = false }
        let text = PortKill.confirmation(plan, force: force)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = text.message
        alert.informativeText = text.detail
        for title in force ? ["Force Quit", "Quit"] : ["Quit", "Force Quit"] {
            let button = alert.addButton(withTitle: title)
            button.hasDestructiveAction = title == "Force Quit"
            // Cleared after adding (NSAlert gives the first button Return); it stays cleared
            // through layout and the modal loop (checked on 27).
            if !text.returnQuits { button.keyEquivalent = "" }
        }
        alert.addButton(withTitle: "Cancel")

        let previous = NSWorkspace.shared.frontmostApplication
        ActivationPolicyCoordinator.shared.activate()
        let response = alert.runModal()
        if let previous, previous != NSRunningApplication.current, !previous.isTerminated {
            NSApp.yieldActivation(to: previous)
            previous.activate(from: .current)
        }
        switch response {
        case .alertFirstButtonReturn: return force ? .forceQuit : .quit
        case .alertSecondButtonReturn: return force ? .quit : .forceQuit
        default: return .cancel
        }
    }

    // MARK: Signalling

    private static func signal(_ plan: PortKill.Plan, forced: Bool) {
        let port = plan.port
        var refused: [PortProcess] = []
        for process in plan.targets {
            // The dialog may have sat open a while: the process may have exited and its pid been
            // reused. Then it isn't signalled, and the rescan tells whether the port is free.
            guard ProcessKiller.targetsSameProcess(pid: process.pid, startedAt: process.startedAt) else {
                log.info("port \(port, privacy: .public): \(process.name, privacy: .public) (\(process.pid, privacy: .public)) already exited")
                continue
            }
            if ProcessKiller.send(forced ? .kill : .term, to: process.pid) {
                log.notice("port \(port, privacy: .public): sent \(forced ? "SIGKILL" : "SIGTERM", privacy: .public) to \(process.name, privacy: .public) (\(process.pid, privacy: .public))")
            } else if ProcessKiller.targetsSameProcess(pid: process.pid, startedAt: process.startedAt) {
                // Still there, so the kernel said no rather than "no such process".
                log.error("port \(port, privacy: .public): \(process.name, privacy: .public) (\(process.pid, privacy: .public)) refused the signal")
                refused.append(process)
            }
        }
        if refused.count == plan.targets.count {
            finish(port, .signalFailed(refused), forced: forced)
            return
        }
        let progress = PortKill.progress(plan.targets, port: port, forced: forced)
        GlassHUD.shared.show(symbol: progress.symbol, title: progress.title, subtitle: progress.subtitle)
        followUp(port: port, signalled: plan.targets, forced: forced, delays: followUps[...])
    }

    /// Scans again after each delay until the signalled processes let go of the port, or the
    /// delays run out.
    private static func followUp(port: UInt16, signalled: [PortProcess], forced: Bool,
                                 delays: ArraySlice<TimeInterval>) {
        guard let delay = delays.first else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            PortScanner().scan { result in
                let outcome = PortKill.outcome(signalled: signalled, port: port, rowsAfter: result.rows)
                if case .stillListening = outcome, delays.count > 1 {
                    followUp(port: port, signalled: signalled, forced: forced, delays: delays.dropFirst())
                } else {
                    finish(port, outcome, forced: forced)
                }
            }
        }
    }

    /// The scan found nothing on the port. It only sees the user's own processes, so a loopback
    /// connection, off the main thread, tells a free port from one another user's process holds.
    private static func finishEmpty(_ port: UInt16, forced: Bool) {
        DispatchQueue.global(qos: .userInitiated).async {
            let accepts = loopbackAccepts(port: port)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    finish(port, PortKill.emptyPortOutcome(loopbackAccepts: accepts), forced: forced)
                }
            }
        }
    }

    private static func finish(_ port: UInt16, _ outcome: PortKill.Outcome, forced: Bool) {
        busy.remove(port)
        let feedback = PortKill.feedback(outcome, port: port, forced: forced)
        log.notice("port \(port, privacy: .public): \(feedback.title, privacy: .public) (\(feedback.subtitle ?? "", privacy: .public))")
        GlassHUD.shared.show(symbol: feedback.symbol, title: feedback.title, subtitle: feedback.subtitle)
    }

    // MARK: Loopback probe

    /// Whether something accepts a TCP connection on `port` at 127.0.0.1 or ::1: true when either
    /// does, false when both refuse (or IPv6 loopback isn't there), nil when that couldn't be told
    /// within a fifth of a second each. The connection is closed as soon as it opens, nothing is
    /// sent, and loopback never needs Local Network access. Blocking: call off the main thread.
    nonisolated private static func loopbackAccepts(port: UInt16) -> Bool? {
        var answers: [Bool?] = []
        for family in [AF_INET, AF_INET6] {
            let answer = connects(family: family, port: port)
            if answer == true { return true }
            answers.append(answer)
        }
        return answers.contains { $0 == nil } ? nil : false
    }

    nonisolated private static func connects(family: Int32, port: UInt16) -> Bool? {
        let fd = socket(family, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        guard fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) == 0 else { return nil }

        let started: Int32
        if family == AF_INET {
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian   // 127.0.0.1
            started = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        } else {
            var address = sockaddr_in6()
            address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            address.sin6_family = sa_family_t(AF_INET6)
            address.sin6_port = port.bigEndian
            address.sin6_addr = in6addr_loopback
            started = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
        }
        if started == 0 { return true }
        switch errno {
        case EINPROGRESS: break
        case ECONNREFUSED: return false
        // No such loopback address (IPv6 switched off): nothing can listen there.
        case EADDRNOTAVAIL, EAFNOSUPPORT, ENETUNREACH: return false
        default: return nil
        }
        var waiting = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&waiting, 1, 200) == 1 else { return nil }
        var error: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0 else { return nil }
        if error == 0 { return true }
        return error == ECONNREFUSED ? false : nil
    }
}
