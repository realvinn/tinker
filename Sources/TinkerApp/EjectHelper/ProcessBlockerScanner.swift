import AppKit
import TinkerCore

/// Finds which processes hold a volume open (and so block its eject) with a mount-point
/// `lsof`, then names each one and stamps what a later kill needs to stay safe.
struct ProcessBlockerScanner {
    private static let queue = DispatchQueue(label: "tinker.lsof", qos: .userInitiated)

    /// Scans off the main thread and completes on main. `refusing` is the process
    /// DiskArbitration named when it refused the unmount: it is looked up and listed first,
    /// even when lsof can't see it (another user's process, such as Spotlight's `mds`).
    func blockers(forMountPath path: String, refusing: UnmountRefusal? = nil,
                  completion: @escaping ([BlockingProcess]) -> Void) {
        Self.queue.async {
            let scanned = LSOFParser.parse(Self.runLSOF(mountPath: path)).map(Self.enrich)
            let refuser = refusing.flatMap(Self.refusingProcess)
            let merged = BlockerList.merge(refusing: refuser, scanned: scanned)
            DispatchQueue.main.async {
                completion(merged)
            }
        }
    }

    /// Runs `lsof -F 0pcfn -- <mount point>` and returns whatever stdout it produced.
    ///
    /// Naming the mount point makes lsof list every open file on that file system by device,
    /// in about half a second. `+D <path>` instead walked the whole tree: 47 s on a 1 TB volume
    /// (past the watchdog), and it can never find a working directory inside a folder that was
    /// deleted, which still blocks the eject (0 found there vs 38 by mount point).
    ///
    /// `lsof` often exits 1 when some files can't be read; that isn't failure, so stdout is
    /// parsed whatever the status. A 15 s watchdog guards against an unresponsive mount (e.g. a
    /// stalled network share): past the deadline lsof is terminated and its output so far used.
    private static func runLSOF(mountPath: String) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        // 0: NUL-terminated fields, so a path with a newline can't split a record.
        // f: the descriptor (cwd/txt/number) that says how the path is used.
        process.arguments = ["-F", "0pcfn", "--", mountPath]

        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = Pipe() // discard; don't let a full stderr pipe stall lsof

        do {
            try process.run()
        } catch {
            return ""
        }

        let watchdog = DispatchWorkItem {
            if process.isRunning {
                process.terminate()
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: watchdog)

        // Read stdout fully (this also drains the pipe as lsof writes, avoiding a
        // deadlock if output exceeds the pipe's kernel buffer). Terminating the
        // process above closes its end of the pipe, which unblocks this read even
        // if lsof was hung.
        let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        watchdog.cancel()
        process.waitUntilExit()

        guard !data.isEmpty else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Prefers a running app's localized name, then the executable's file name (lsof's command
    /// name is cut at 15 characters), then leaves lsof's untouched. Also stamps the kernel start
    /// time so a kill can later verify the PID was not recycled in the meantime (see
    /// `ProcessKiller.targetsSameProcess`), whether another user owns it, and whether its path
    /// still exists (a deleted working folder keeps its old name in lsof's output), and whether it
    /// is Tinker or a macOS service, which get a note instead of Quit buttons.
    private static func enrich(_ process: BlockingProcess) -> BlockingProcess {
        var enriched = process
        if let name = displayName(process.pid) { enriched.name = name }
        enriched.startedAt = ProcessKiller.processStartTime(process.pid)
        enriched.isOtherUser = ProcessLookup.isOtherUsers(process.pid)
        enriched.isSelf = process.pid == getpid()
        enriched.isSystem = isSystemService(process.pid)
        if !process.openPath.isEmpty {
            enriched.isPathMissing = !FileManager.default.fileExists(atPath: process.openPath)
        }
        return enriched
    }

    /// The process DiskArbitration named, or nil when it named none or has already exited.
    private static func refusingProcess(_ refusal: UnmountRefusal) -> BlockingProcess? {
        guard let pid = refusal.pid, let startedAt = ProcessKiller.processStartTime(pid) else { return nil }
        return BlockingProcess(pid: pid, name: displayName(pid) ?? "PID \(pid)", openPath: "", usage: nil,
                               fileCount: 0, startedAt: startedAt,
                               isOtherUser: ProcessLookup.isOtherUsers(pid), refusedUnmount: true,
                               refusalMessage: refusal.message, isSelf: pid == getpid(),
                               isSystem: isSystemService(pid))
    }

    /// Spotlight's and Quick Look's workers, fileproviderd and the like run as the user, so owning
    /// them isn't the test (see `BlockingProcess.isSystemService`). Unknown path: not a service.
    private static func isSystemService(_ pid: Int32) -> Bool {
        guard let path = ProcessLookup.executablePath(pid) else { return false }
        let isRegularApp = NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular
        return BlockingProcess.isSystemService(executablePath: path, isRegularApp: isRegularApp)
    }

    private static func displayName(_ pid: Int32) -> String? {
        NSRunningApplication(processIdentifier: pid)?.localizedName ?? ProcessLookup.name(pid)
    }
}
