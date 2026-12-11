import AppKit
import Darwin
import TinkerCore

/// One Port Manager scan: rows plus how many processes couldn't be inspected.
struct PortScanResult {
    var rows: [PortRow]
    /// Processes whose descriptors libproc wouldn't list: other users' (root daemons), which
    /// need admin rights to inspect.
    var skippedProcesses: Int
}

/// Lists listening TCP sockets and bound UDP sockets straight from the kernel through libproc
/// (`proc_listallpids` → `PROC_PIDLISTFDS` → `PROC_PIDFDSOCKETINFO`), with no `lsof` or other
/// subprocess: a full pass over ~700 processes takes about 5 ms. It runs only when asked (the
/// Ports pane appearing, or Refresh); nothing polls.
struct PortScanner {
    private static let queue = DispatchQueue(label: "tinker.ports", qos: .userInitiated)

    /// Scans off the main thread and completes on main.
    func scan(completion: @escaping (PortScanResult) -> Void) {
        Self.queue.async {
            let result = Self.scanNow()
            DispatchQueue.main.async { completion(result) }
        }
    }

    private static func scanNow() -> PortScanResult {
        var sockets: [PortSocket] = []
        var skipped = 0
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: 256)
        for pid in allPIDs() where pid > 0 {
            guard let count = listDescriptors(pid, into: &descriptors) else {
                skipped += 1
                continue
            }
            for fd in descriptors.prefix(count) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
                if let socket = listeningSocket(pid: pid, fd: fd.proc_fd) { sockets.append(socket) }
            }
        }
        let pids = Set(sockets.map(\.pid))
        var processes: [Int32: PortProcess] = [:]
        for pid in pids { processes[pid] = describe(pid) }
        return PortScanResult(rows: PortTable.rows(sockets: sockets, processes: processes),
                              skippedProcesses: skipped)
    }

    private static func allPIDs() -> [pid_t] {
        // The first call sizes the buffer; leave headroom for processes spawned in between.
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBufferPointer { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count * MemoryLayout<pid_t>.size))
        }
        return count > 0 ? Array(pids.prefix(Int(count))) : []
    }

    /// Fills `buffer` with `pid`'s descriptors, growing it when needed, and returns how many
    /// there are; nil when the kernel refuses (another user's process) or the process is gone.
    private static func listDescriptors(_ pid: pid_t, into buffer: inout [proc_fdinfo]) -> Int? {
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return nil }
        let stride = MemoryLayout<proc_fdinfo>.stride
        if buffer.count * stride < Int(needed) {
            buffer = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 32)
        }
        let filled = buffer.withUnsafeMutableBytes { raw in
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, raw.baseAddress, Int32(raw.count))
        }
        return filled > 0 ? Int(filled) / stride : nil
    }

    /// The socket behind `fd` when the Port Manager lists it (see `PortTable.socket`).
    private static func listeningSocket(pid: pid_t, fd: Int32) -> PortSocket? {
        var info = socket_fdinfo()
        let size = Int32(MemoryLayout<socket_fdinfo>.size)
        guard proc_pidfdinfo(pid, fd, PROC_PIDFDSOCKETINFO, &info, size) == size else { return nil }
        return PortTable.socket(pid: pid, info: info.psi)
    }

    /// Name, path, working folder, start time (for the pid-reuse guard) and owning app.
    private static func describe(_ pid: pid_t) -> PortProcess {
        let path = ProcessLookup.executablePath(pid)
        let owner = ProcessLookup.owningApp(of: pid).map { app in
            PortOwner(pid: app.processIdentifier, name: app.localizedName ?? "PID \(app.processIdentifier)",
                      bundleID: app.bundleIdentifier)
        }
        let name = path.map { ($0 as NSString).lastPathComponent } ?? ProcessLookup.name(pid) ?? "PID \(pid)"
        return PortProcess(pid: pid, name: name, path: path,
                           workingDirectory: ProcessLookup.workingDirectory(pid),
                           startedAt: ProcessKiller.processStartTime(pid), owner: owner)
    }
}
