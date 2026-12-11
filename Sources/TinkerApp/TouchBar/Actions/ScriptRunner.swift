import AppKit
import os
import Synchronization
import TouchBarCore

enum ScriptRunner {
    private static let shellQueue = DispatchQueue(label: "dev.tinker.touchbar.shell")
    private static let appleScriptQueue = DispatchQueue(label: "dev.tinker.touchbar.applescript")
    /// The one serial thread every now-playing script runs on: the Spotify/Music read, the browser
    /// read, and every play/pause/skip/seek sent to either. Serial on purpose: a command queued
    /// behind a read lands after it (so a follow-up read sees the command's effect), reads can't
    /// pile up, and if an in-process `NSAppleScript` path is ever added for these it must run here
    /// and nowhere else. AppleScript's compiler keeps process-global state and segfaulted when two
    /// scripts compiled at once on two queues (see `runAppleScript`).
    static let mediaQueue = DispatchQueue(label: "dev.tinker.touchbar.nowplaying.scripts", qos: .utility)
    /// A play/pause/skip/seek on `mediaQueue` gives up after this long, so a hung player or browser
    /// can't hold every other now-playing script behind it for the default 15 s. A healthy one
    /// answers in well under a second.
    static let mediaCommandTimeout: TimeInterval = 4
    /// Bumped by `cancelMediaReads`; a `MediaReadTicket` from before the bump is cancelled.
    fileprivate static let readGeneration = Atomic<UInt64>(0)
    /// The cancellable read osascript running now (at most one: `mediaQueue` is serial).
    private static let runningRead = Mutex<Process?>(nil)
    /// Every osascript launch is logged at debug level with its label and a running count, so a
    /// live check can see exactly what ran and why:
    /// `log stream --level debug --predicate 'subsystem == "dev.tinker.app" AND category == "scripts"'`.
    private static let log = Logger(subsystem: "dev.tinker.app", category: "scripts")
    private static let launches = Atomic<Int>(0)
    /// The watchdog MUST NOT run on `shellQueue`: that queue is serial, and when
    /// `runShellDetached` occupies it, a watchdog scheduled there could never fire —
    /// a hung script would then never be killed.
    private static let watchdogQueue = DispatchQueue.global(qos: .utility)

    /// Runs a shell command synchronously and returns its trimmed stdout.
    /// Kills the process after `timeout` seconds so a hung script cannot wedge a widget.
    /// Call this from a background queue — never from the main thread.
    static func runShell(_ source: ScriptSource, timeout: TimeInterval = 30) -> String {
        let command: String
        switch source {
        case .inline(let script): command = script
        case .file(let path): command = path
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: loginShell())
        process.arguments = ["-c", command]

        let pipe = Pipe()
        process.standardOutput = pipe
        // Discard stderr down /dev/null. An unread Pipe() would fill its ~64KB buffer and
        // block the child forever, so stdout never reaches EOF and readDataToEndOfFile
        // below would hang until the watchdog fired.
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return "error"
        }

        // Watchdog: terminate if it outlives its refresh interval.
        let watchdog = DispatchWorkItem { [weak process] in
            if process?.isRunning == true { process?.terminate() }
        }
        watchdogQueue.asyncAfter(deadline: .now() + timeout, execute: watchdog)

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()

        let output = String(data: data, encoding: .utf8) ?? ""
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && process.terminationStatus != 0 { return "error" }
        return trimmed
    }

    /// Runs `path` with `arguments` directly (no shell, no login-shell startup files) and returns
    /// its exit status and stdout, or nil if it couldn't be started. stderr is discarded. Killed
    /// after `timeout`, like `runShell`. Call from a background queue, never main.
    static func runProgram(_ path: String, _ arguments: [String],
                           timeout: TimeInterval = 15) -> (status: Int32, output: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let watchdog = DispatchWorkItem { [weak process] in
            if process?.isRunning == true { process?.terminate() }
        }
        watchdogQueue.asyncAfter(deadline: .now() + timeout, execute: watchdog)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// Fire-and-forget shell command, for button taps where output is irrelevant.
    static func runShellDetached(_ source: ScriptSource) {
        shellQueue.async { _ = runShell(source) }
    }

    /// Fire-and-forget AppleScript. Targeting another app triggers a one-time
    /// Automation permission prompt (see NSAppleEventsUsageDescription in Info.plist).
    static func runAppleScriptDetached(_ source: ScriptSource) {
        appleScriptQueue.async {
            switch source {
            case .inline(let text): _ = runAppleScript(text)
            case .file(let path): _ = runAppleScriptFile(path)
            }
        }
    }

    /// A ticket for a now-playing read about to be queued on `mediaQueue`: pass it to
    /// `runAppleScript` so `cancelMediaReads` can cut the read short.
    static func mediaReadTicket() -> MediaReadTicket {
        MediaReadTicket(generation: readGeneration.load(ordering: .acquiring))
    }

    /// Called by every now-playing command before it queues: kills the read osascript running on
    /// `mediaQueue` and makes every read ticketed before now return nil without launching, so the
    /// command runs next instead of waiting (a Chrome background-tab sweep can take seconds). Its
    /// result would predate the command anyway; the reader sees `isCancelled` and reads again.
    static func cancelMediaReads() {
        readGeneration.add(1, ordering: .acquiringAndReleasing)
        runningRead.withLock { slot in
            if let process = slot, process.isRunning { process.terminate() }
            slot = nil
        }
    }

    /// Runs AppleScript **source text** via a separate `/usr/bin/osascript` process and returns
    /// its trimmed stdout, or nil on failure/timeout. We deliberately do NOT use in-process
    /// `NSAppleScript`: Apple's AppleScript component keeps process-global, thread-unsafe state,
    /// so compiling/executing it from more than one background queue at once segfaults deep in the
    /// compiler (the media poller crashed exactly this way). A subprocess puts each script in its
    /// own address space — concurrent reads can't corrupt each other, and if AppleScript itself
    /// crashes it takes down only the child, never us. Call from a background queue, never main.
    ///
    /// `label` names the caller in the debug log (see `log`). With a `ticket` the run is a
    /// now-playing read that `cancelMediaReads` can kill; a cancelled one returns nil.
    static func runAppleScript(_ source: String, timeout: TimeInterval = 15,
                               label: String = "script", ticket: MediaReadTicket? = nil) -> String? {
        // `-` makes osascript read the script from stdin, so no argument-escaping is needed.
        runOSA(arguments: ["-"], stdin: source, timeout: timeout, label: label, ticket: ticket)
    }

    /// Like `runAppleScript`, but runs a script **file** (osascript handles both compiled `.scpt`
    /// and plain-text `.applescript`). Used by button actions that point at a saved script.
    static func runAppleScriptFile(_ path: String, timeout: TimeInterval = 15) -> String? {
        runOSA(arguments: [path], stdin: nil, timeout: timeout, label: "file", ticket: nil)
    }

    private static func runOSA(arguments: [String], stdin: String?, timeout: TimeInterval,
                               label: String, ticket: MediaReadTicket?) -> String? {
        if ticket?.isCancelled == true { return nil }
        let count = launches.add(1, ordering: .relaxed).newValue
        log.debug("osascript #\(count, privacy: .public) \(label, privacy: .public)")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = arguments

        let outPipe = Pipe()
        let inPipe: Pipe? = stdin == nil ? nil : Pipe()
        if let inPipe {
            process.standardInput = inPipe
            // A write to the stdin of a child that already died (killed by `cancelMediaReads` or
            // the watchdog before its script was written, or crashed) raises SIGPIPE, which kills
            // Tinker: nothing ignores it, and FileHandle's throwing write doesn't prevent it
            // (measured: exit 141). With this the write fails with EPIPE instead.
            _ = fcntl(inPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        }
        process.standardOutput = outPipe
        // stderr used to go to /dev/null, which made every AppleScript failure invisible: when
        // macOS refuses an Apple Event (-1743, "Not authorized to send Apple events to Terminal")
        // the caller just saw nil and the feature silently did nothing — indistinguishable from a
        // bug. The Terminal colour sliders were dead for exactly this reason, with no diagnostic
        // anywhere. Captured and logged on failure now.
        //
        // Drained on a background queue rather than read after `waitUntilExit`: a child that filled
        // the ~64KB stderr buffer would block forever while we blocked reading stdout — the
        // deadlock the old /dev/null sidestepped by discarding the output entirely.
        let errPipe = Pipe()
        process.standardError = errPipe
        var errData = Data()
        let errDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            errDone.signal()
        }

        do {
            try process.run()
        } catch {
            return nil
        }
        if let ticket {
            // Checked under the lock `cancelMediaReads` kills under, so a cancel either finds this
            // process there or is seen here.
            let registered = runningRead.withLock { slot -> Bool in
                guard !ticket.isCancelled else { return false }
                slot = process
                return true
            }
            if !registered { process.terminate() }
        }

        // Watchdog: a hung osascript (an unresponsive target app, a modal auth prompt) must not
        // pin the calling queue forever — kill it after `timeout`. Mirrors runShell's watchdog.
        let watchdog = DispatchWorkItem { [weak process] in
            if process?.isRunning == true { process?.terminate() }
        }
        watchdogQueue.asyncAfter(deadline: .now() + timeout, execute: watchdog)

        if let inPipe, let stdin {
            // Throwing variant so a closed pipe (child already exited) surfaces as an error we
            // swallow rather than an NSException; F_SETNOSIGPIPE above keeps it from being a
            // SIGPIPE. Scripts are < 64KB so this single write never blocks on a full pipe buffer.
            try? inPipe.fileHandleForWriting.write(contentsOf: Data(stdin.utf8))
            try? inPipe.fileHandleForWriting.close()
        }

        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        if let ticket {
            runningRead.withLock { slot in
                if slot === process { slot = nil }
            }
            if ticket.isCancelled {
                log.debug("osascript #\(count, privacy: .public) \(label, privacy: .public) cancelled")
                return nil
            }
        }

        // Bounded wait: the child has exited, so its stderr is already closed and the drain
        // returns immediately. The timeout only guards against a stuck reader.
        _ = errDone.wait(timeout: .now() + 2)
        let message = String(decoding: errData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else {
            if !message.isEmpty {
                let hint = message.contains("-1743")
                    ? "  → Automation permission is missing. Grant it in System Settings ▸ Privacy & Security ▸ Automation ▸ Tinker."
                    : ""
                FileHandle.standardError.write(Data("AppleScript failed: \(message)\(hint)\n".utf8))
            }
            return nil
        }
        let output = String(decoding: data, as: UTF8.self)
        // osascript appends a single trailing newline to the result; drop just that, so a value
        // that legitimately ends in whitespace (or is empty) survives intact.
        let trimmedOutput = output.hasSuffix("\n") ? String(output.dropLast()) : output
        if !message.isEmpty {
            // Forward stderr even on a CLEAN exit: the media-read scripts catch expected
            // AppleScript errors (`log …`) and exit 0 so one failing player can't kill the
            // fallback path. Without this, those caught-but-real errors would be invisible.
            FileHandle.standardError.write(Data((message + "\n").utf8))
        }
        return trimmedOutput
    }

    private static func loginShell() -> String {
        if let shell = ProcessInfo.processInfo.environment["SHELL"], !shell.isEmpty {
            return shell
        }
        return "/bin/zsh"
    }
}

/// A now-playing read that a command may cancel (`ScriptRunner.cancelMediaReads`).
struct MediaReadTicket: Sendable {
    fileprivate let generation: UInt64

    /// A command has been sent since this ticket was taken.
    var isCancelled: Bool {
        ScriptRunner.readGeneration.load(ordering: .acquiring) != generation
    }
}
