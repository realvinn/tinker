import AppKit
import Darwin
import TinkerCore

/// Facts about a running process read straight from the kernel through libproc: no `ps`, no
/// subprocess. Safe from any thread (Eject Helper, Port Manager and Per-App Audio's engine queue
/// all use it). Every lookup returns nil when the process has exited or
/// the kernel won't say.
enum ProcessLookup {
    /// Full path of the executable. Works for other users' processes too (e.g. root's `mds`).
    static func executablePath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let path = String(cString: buffer)
        return path.isEmpty ? nil : path
    }

    /// The executable's file name, taken from its path (which works for root's daemons too, where
    /// `proc_name` returns nothing), falling back to the kernel's short command name.
    static func name(_ pid: Int32) -> String? {
        if let path = executablePath(pid) { return (path as NSString).lastPathComponent }
        var buffer = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let name = String(cString: buffer)
        return name.isEmpty ? nil : name
    }

    /// Owner uid and parent pid. The short BSD info is readable for every process, unlike
    /// `PROC_PIDTBSDINFO`, which fails with EPERM for other users'.
    private static func shortInfo(_ pid: Int32) -> proc_bsdshortinfo? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return nil }
        return info
    }

    static func ownerUID(_ pid: Int32) -> uid_t? { shortInfo(pid)?.pbsi_uid }

    /// Owned by someone other than the user running Tinker: signalling it would fail with EPERM.
    static func isOtherUsers(_ pid: Int32) -> Bool {
        guard let uid = ownerUID(pid) else { return false }
        return uid != getuid()
    }

    static func parentPID(_ pid: Int32) -> Int32? {
        guard let ppid = shortInfo(pid)?.pbsi_ppid else { return nil }
        return Int32(bitPattern: ppid)
    }

    /// The current working directory. Only readable for the user's own processes, and fails
    /// (ENOENT) once the directory has been deleted.
    static func workingDirectory(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
        }
        return path.isEmpty ? nil : path
    }

    /// `responsibility_get_pid_responsible_for_pid`: the process macOS holds responsible for
    /// `pid` (Terminal for a shell's children, Chrome for its helpers). Private but exported from
    /// libSystem and long used by Activity Monitor; looked up once, and nil if it ever goes away.
    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
    private static let responsibleFn: ResponsibleFn? = {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT
        guard let symbol = dlsym(rtldDefault, "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: ResponsibleFn.self)
    }()

    static func responsiblePID(_ pid: Int32) -> Int32? {
        guard let fn = responsibleFn else { return nil }
        let responsible = fn(pid)
        return responsible > 0 ? responsible : nil
    }

    /// A process with an app identity worth showing: any running app except background-only
    /// (`.prohibited`) ones. Accessory apps (menu-bar extras, Control Centre) count.
    static func runningApp(_ pid: Int32) -> NSRunningApplication? {
        guard let app = NSRunningApplication(processIdentifier: pid),
              app.activationPolicy != .prohibited else { return nil }
        return app
    }

    /// The app `pid` belongs to (see `PortTable.owningAppPID`), or nil for daemons and agents.
    static func owningApp(of pid: Int32) -> NSRunningApplication? {
        let ownerPID = PortTable.owningAppPID(
            of: pid, responsible: responsiblePID, parent: parentPID,
            isRegularApp: { runningApp($0)?.activationPolicy == .regular },
            isApp: { runningApp($0) != nil })
        return ownerPID.flatMap(runningApp)
    }
}
