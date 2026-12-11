import Darwin
import Foundation

/// Sends termination signals to blocking processes so a volume can be ejected.
enum ProcessKiller {
    enum Sig {
        case term
        case kill
    }

    /// Sends the given signal to `pid`. Returns true if the kill(2) call succeeded
    /// (i.e. the signal was delivered) — this does not wait for the process to exit.
    @discardableResult
    static func send(_ sig: Sig, to pid: Int32) -> Bool {
        Darwin.kill(pid, sig == .term ? SIGTERM : SIGKILL) == 0
    }

    /// The process's start time as seconds-since-epoch (fractional), read from the
    /// kernel. Works for any process regardless of owner. Nil if `pid` is gone or
    /// the sysctl fails.
    ///
    /// A gone pid doesn't fail the sysctl: it succeeds and copies nothing (size 0, the record
    /// left zeroed; measured on macOS 27.0), so only the size and the record's own pid tell.
    /// Reading the zeroed record gave 0.0, which then "matched" itself on every rescan and
    /// kept a process that had exited listed with Quit buttons.
    static func processStartTime(_ pid: Int32) -> Double? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0,
              size >= MemoryLayout<kinfo_proc>.size, info.kp_proc.p_pid == pid else { return nil }
        let t = info.kp_proc.p_starttime
        return Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000
    }

    /// Guard against signalling a recycled PID: the blocker list can be minutes old
    /// when the user clicks, and if the scanned process exited in between, macOS may
    /// have handed its PID to an unrelated process — SIGKILL does not ask questions.
    ///
    /// With a scan-time stamp, identity means "same start time", which a recycled PID
    /// cannot fake.
    ///
    /// Without one we refuse. A nil stamp means `processStartTime` failed at scan time,
    /// which happens precisely when the process was ALREADY GONE — the exact case where
    /// the kernel is most likely to have handed that PID to someone else since. A liveness
    /// probe here answers "is this PID in use?", not "is this the process I scanned?", so it
    /// succeeds against the new occupant and we SIGKILL an unrelated program. Failing closed
    /// costs the user a rescan; failing open costs them whatever now holds the PID.
    static func targetsSameProcess(pid: Int32, startedAt: Double?) -> Bool {
        guard let startedAt else { return false }
        return processStartTime(pid) == startedAt
    }
}
