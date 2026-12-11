import AppKit
import DiskArbitration
import Foundation
import IOKit
import TinkerCore

/// Why DiskArbitration refused to unmount a volume, and who refused.
struct UnmountRefusal {
    /// The `DAReturn` status, e.g. `kDAReturnBusy`.
    let status: DAReturn
    /// The process that dissented, or nil when DiskArbitration didn't name one Tinker can trust
    /// (see `Ejector.dissenterPID`).
    let pid: Int32?
    /// The dissenting process's own explanation, when it gave one.
    let message: String?

    var statusDescription: String {
        // A BSD error, encoded by `unix_err()` as (3 << 14) | errno: what a busy volume
        // actually reports (0xC010, EBUSY; measured).
        let bits = UInt32(bitPattern: status)
        if bits & 0xFFFF_C000 == 0xC000 {
            let code = Int32(bits & 0x3FFF)
            return code == EBUSY ? "the volume is in use" : String(cString: strerror(code)).lowercased()
        }
        switch Int(status) {
        case kDAReturnBusy: return "the volume is in use"
        case kDAReturnExclusiveAccess: return "another process has exclusive access"
        case kDAReturnNotPermitted, kDAReturnNotPrivileged: return "the unmount was not permitted"
        case kDAReturnNotReady: return "the disk isn't ready"
        case kDAReturnUnsupported: return "the disk doesn't support it"
        default: return String(format: "DiskArbitration error 0x%08X", UInt32(bitPattern: status))
        }
    }
}

/// What is left of a device after `EjectOutcome.unmountedOnly`.
struct DeviceRemainder {
    /// The device's other volumes still mounted, by name; nil when Tinker couldn't tell (no
    /// IOKit disk to compare, as for a network share).
    let otherVolumes: [String]?
    let isDiskImage: Bool
}

enum EjectOutcome {
    case ejected
    /// The eject failed, but this volume is unmounted: NSWorkspace got it before another volume
    /// of the same device refused, or the diagnostic unmount that followed went through
    /// (whatever held it let go in between, or the refusal was another volume's). `remainder`
    /// says which of the device's volumes are still mounted: only with none is it safe to unplug.
    case unmountedOnly(Error, remainder: DeviceRemainder)
    /// `refusal` is nil when the diagnosis couldn't run (e.g. no DiskArbitration disk for a
    /// network share) or DiskArbitration never answered.
    case failed(Error, refusal: UnmountRefusal?)
}

/// Ejects a mounted volume, and when that fails asks DiskArbitration who refused.
///
/// The eject itself stays `NSWorkspace.unmountAndEjectDevice`: it unmounts every volume on the
/// device and ejects it, which covers APFS containers (whose physical store is a different
/// disk), disk images and network shares, and its error says nothing about who blocked it.
/// Only after it fails does Tinker try `DADiskUnmount` on that one volume to learn the
/// dissenter: its pid names processes lsof can't see as the user (root daemons such as
/// Spotlight's `mds`, which also veto unmounts through DiskArbitration's approval callbacks).
/// So the diagnosis only ever runs on a user-initiated eject that already failed.
enum Ejector {
    private static let queue = DispatchQueue(label: "tinker.eject", qos: .userInitiated)
    /// How long to wait for DiskArbitration's answer before giving up on naming the dissenter.
    private static let diagnosisTimeout: TimeInterval = 20

    /// Ejects off the main thread (DiskArbitration's approval round can take seconds) and
    /// completes on main.
    static func eject(_ url: URL, completion: @escaping (EjectOutcome) -> Void) {
        queue.async {
            let finish = { (outcome: EjectOutcome) in DispatchQueue.main.async { completion(outcome) } }
            // Noted while the volume is mounted: if the eject fails partway, what else on the
            // same drive is still mounted decides whether it is safe to unplug.
            let device = deviceFacts(url)
            let remainder = {
                DeviceRemainder(otherVolumes: device.drive.flatMap { otherMountedVolumes(onDisk: $0, excluding: url) },
                                isDiskImage: device.isDiskImage)
            }
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: url)
                finish(.ejected)
            } catch {
                // NSWorkspace unmounts the device's volumes one by one, so when another volume
                // on it refuses, this one may be unmounted already (measured on a two-volume
                // disk image: OSStatus -47 with the unbusy volume gone). Nothing to diagnose then.
                guard isMountPoint(url) else { return finish(.unmountedOnly(error, remainder: remainder())) }
                diagnoseUnmount(url) { result in
                    switch result {
                    case .unmounted: finish(.unmountedOnly(error, remainder: remainder()))
                    case .refused(let refusal): finish(.failed(error, refusal: refusal))
                    case .unknown: finish(.failed(error, refusal: nil))
                    }
                }
            }
        }
    }

    private enum Diagnosis {
        case unmounted
        case refused(UnmountRefusal)
        case unknown
    }

    /// Carries the completion through DiskArbitration's C callback. Only touched on `queue`,
    /// where both the callback and the timeout run, so `done` needs no lock.
    private final class Pending {
        let session: DASession
        let completion: (Diagnosis) -> Void
        var done = false
        init(session: DASession, completion: @escaping (Diagnosis) -> Void) {
            self.session = session; self.completion = completion
        }
        func finish(_ result: Diagnosis) {
            guard !done else { return }
            done = true
            DASessionSetDispatchQueue(session, nil)
            completion(result)
        }
    }

    /// Asks DiskArbitration to unmount just this volume (no force) and reports the dissent.
    /// Runs on `queue`.
    private static func diagnoseUnmount(_ url: URL, completion: @escaping (Diagnosis) -> Void) {
        guard let session = DASessionCreate(kCFAllocatorDefault) else { return completion(.unknown) }
        guard let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL) else {
            return completion(.unknown)
        }
        DASessionSetDispatchQueue(session, queue)
        let pending = Pending(session: session, completion: completion)
        // The callback consumes this retain. If DiskArbitration never calls back, the timeout
        // below still completes, and the box leaks: a few bytes, only on a wedged daemon.
        let context = Unmanaged.passRetained(pending).toOpaque()
        DADiskUnmount(disk, DADiskUnmountOptions(kDADiskUnmountOptionDefault), { _, dissenter, context in
            guard let context else { return }
            let pending = Unmanaged<Pending>.fromOpaque(context).takeRetainedValue()
            guard let dissenter else { return pending.finish(.unmounted) }
            let refusal = UnmountRefusal(status: DADissenterGetStatus(dissenter),
                                         pid: Ejector.dissenterPID(dissenter),
                                         message: DADissenterGetStatusString(dissenter) as String?)
            pending.finish(.refused(refusal))
        }, context)
        queue.asyncAfter(deadline: .now() + diagnosisTimeout) { pending.finish(.unknown) }
    }

    /// Whether a file system is still mounted at `url` (not just an empty folder left behind).
    private static func isMountPoint(_ url: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().path
        var info = statfs()
        guard statfs(path, &info) == 0 else { return false }
        let mountedOn = withUnsafeBytes(of: info.f_mntonname) { raw in
            String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
        }
        return mountedOn == path
    }

    /// The drive a mounted volume lives on (nil for a network share) and whether it is a disk
    /// image.
    private static func deviceFacts(_ url: URL) -> (drive: String?, isDiskImage: Bool) {
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL) else {
            return (nil, false)
        }
        let model = (DADiskCopyDescription(disk) as? [String: Any])?[kDADiskDescriptionDeviceModelKey as String]
        return (physicalDisk(of: disk), model as? String == "Disk Image")
    }

    /// The BSD name of the drive under `disk` (see `EjectAdvice.physicalDisk`), from the IOMedia
    /// objects on its IOKit path; nil when it has none (a network share).
    private static func physicalDisk(of disk: DADisk) -> String? {
        var entry = DADiskCopyIOMedia(disk)
        var chain: [(bsdName: String?, isWhole: Bool)] = []
        // A real path is about 25 entries deep (volume → … → platform expert); the bound only
        // guards against a malformed registry.
        var hops = 0
        while entry != 0 && hops < 64 {
            hops += 1
            if IOObjectConformsTo(entry, "IOMedia") != 0 {
                let bsdName = IORegistryEntryCreateCFProperty(entry, "BSD Name" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? String
                let isWhole = IORegistryEntryCreateCFProperty(entry, "Whole" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? Bool ?? false
                chain.append((bsdName, isWhole))
            }
            var parent: io_registry_entry_t = 0
            let result = IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent)
            IOObjectRelease(entry)
            entry = result == KERN_SUCCESS ? parent : 0
        }
        if entry != 0 { IOObjectRelease(entry) }
        return EjectAdvice.physicalDisk(mediaChain: chain)
    }

    /// Names of the mounted volumes (hidden ones included) that live on drive `bsdName`, other
    /// than the one at `excluding`; nil when the mounts can't be listed.
    private static func otherMountedVolumes(onDisk bsdName: String, excluding url: URL) -> [String]? {
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeNameKey],
                                                                  options: []) else { return nil }
        return mounted.compactMap { volume in
            guard volume.standardizedFileURL.path != url.standardizedFileURL.path,
                  let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, volume as CFURL),
                  physicalDisk(of: disk) == bsdName else { return nil }
            return (try? volume.resourceValues(forKeys: [.volumeNameKey]))?.volumeName ?? volume.lastPathComponent
        }
    }

    /// `DADissenterGetProcessID`: exported by DiskArbitration but missing from its public
    /// headers. Looked up once; nil if a future macOS drops it.
    private typealias DissenterPIDFn = @convention(c) (DADissenter) -> pid_t
    private static let dissenterPIDFn: DissenterPIDFn? = {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT
        guard let symbol = dlsym(rtldDefault, "DADissenterGetProcessID") else { return nil }
        return unsafeBitCast(symbol, to: DissenterPIDFn.self)
    }()

    /// The pid recorded in a dissenter: the process that created it. Nil when it can't name a
    /// real blocker: the symbol is gone, the pid is 0 or 1 (kernel, launchd), or it is Tinker
    /// itself (the client library makes its own dissenters for local errors) or
    /// diskarbitrationd (which dissents on the kernel's behalf, e.g. for EBUSY).
    static func dissenterPID(_ dissenter: DADissenter) -> Int32? {
        guard let fn = dissenterPIDFn else { return nil }
        let pid = fn(dissenter)
        guard pid > 1, pid != getpid(), ProcessLookup.name(pid) != "diskarbitrationd" else { return nil }
        return pid
    }
}
