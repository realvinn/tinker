import AppKit
import Darwin
import TinkerCore

/// The busiest apps, measured once when the CPU detail opens and never on a timer: two reads of
/// every process's cumulative CPU time (libproc, `PROC_PIDTASKINFO`) a fraction of a second apart,
/// the difference over the wall time, summed per owning app (`OwningApp`, so Chrome's helpers count
/// as Chrome). Only processes this user owns can be read, which is what "apps" means here.
///
/// All the libproc work is on a private utility queue; the result comes back on main. Cancelling
/// the returned handle (the submenu closed) drops the result and, if the second read has not
/// happened yet, skips it.
enum TopAppsCollector {
    /// What a row shows.
    struct Row {
        let ownerPID: Int32
        let name: String
        let percentText: String
        let icon: NSImage?
    }

    /// How long the two reads are apart. Long enough that a busy process shows, short enough that
    /// the detail does not feel stuck.
    static let window: TimeInterval = 0.6

    private static let queue = DispatchQueue(label: "dev.tinker.system-monitor.top-apps", qos: .utility)

    @MainActor
    static func measure(limit: Int = TopApps.defaultLimit,
                        completion: @escaping @MainActor ([Row]) -> Void) -> CancelHandle {
        let cancelled = Flag()
        queue.async {
            guard !cancelled.value else { return }
            let before = cpuNanoseconds()
            let started = DispatchTime.now().uptimeNanoseconds
            queue.asyncAfter(deadline: .now() + window) {
                guard !cancelled.value else { return }
                let after = cpuNanoseconds()
                let wall = DispatchTime.now().uptimeNanoseconds - started
                let usage = TopApps.usage(before: before, after: after, wallNanoseconds: wall,
                                          ownerOf: { OwningApp.resolver.owner(of: $0) }, limit: limit)
                // Names that need no AppKit are resolved here; the icon and the localised name,
                // which come from NSRunningApplication, on main.
                let fallbackNames = Dictionary(uniqueKeysWithValues: usage.map { ($0.ownerPID, processName($0.ownerPID)) })
                DispatchQueue.main.async {
                    guard !cancelled.value else { return }
                    MainActor.assumeIsolated {
                        completion(usage.map { row($0, fallback: fallbackNames[$0.ownerPID] ?? "") })
                    }
                }
            }
        }
        return CancelHandle { cancelled.value = true }
    }

    @MainActor
    private static func row(_ usage: AppCPUUsage, fallback: String) -> Row {
        let app = NSRunningApplication(processIdentifier: usage.ownerPID)
        let icon = app?.icon?.copy() as? NSImage
        icon?.size = NSSize(width: 16, height: 16)
        let name = app?.localizedName ?? (fallback.isEmpty ? "Process \(usage.ownerPID)" : fallback)
        return Row(ownerPID: usage.ownerPID, name: name, percentText: usage.text, icon: icon)
    }

    /// Cumulative CPU time (user plus system) per readable process, in nanoseconds. `proc_taskinfo`
    /// counts in mach absolute time, which on Apple Silicon is not nanoseconds (125/3 here).
    private static func cpuNanoseconds() -> [Int32: UInt64] {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [:] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard filled > 0 else { return [:] }
        var result: [Int32: UInt64] = [:]
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        for pid in pids.prefix(Int(filled)) where pid > 0 {
            var info = proc_taskinfo()
            guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { continue }
            let ticks = info.pti_total_user &+ info.pti_total_system
            result[pid] = ticks &* UInt64(timebase.numer) / UInt64(max(1, timebase.denom))
        }
        return result
    }

    private static func processName(_ pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return "" }
        return String(cString: buffer)
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        var value: Bool {
            get { lock.lock(); defer { lock.unlock() }; return flag }
            set { lock.lock(); flag = newValue; lock.unlock() }
        }
    }
}
