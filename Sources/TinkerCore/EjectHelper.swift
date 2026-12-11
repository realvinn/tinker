import Foundation

/// How a process is using a volume, from lsof's descriptor (`f`) field for the first record
/// it had there.
public enum BlockerUsage: Equatable, Sendable {
    /// `cwd`: its working directory is on the volume, e.g. a shell `cd`'d there or a dev
    /// server started inside a project. The directory may since have been deleted: that still
    /// holds the volume, and only a mount-point scan can find it (a tree walk can't).
    case workingDirectory
    /// `rtd`: its root directory (chroot) is on the volume.
    case rootDirectory
    /// `txt`: it runs a program or library stored on the volume.
    case program
    /// A numbered descriptor: a file, folder or device node it holds open.
    case openFile
    /// Any other lsof descriptor name, kept verbatim.
    case other(String)

    public init(lsofDescriptor fd: String) {
        switch fd {
        case "cwd": self = .workingDirectory
        case "rtd": self = .rootDirectory
        case "txt": self = .program
        default: self = !fd.isEmpty && fd.allSatisfy(\.isNumber) ? .openFile : .other(fd)
        }
    }
}

/// A process keeping a volume from ejecting: holding files open on it (found by lsof), or
/// refusing the unmount itself (named by DiskArbitration).
public struct BlockingProcess: Equatable, Identifiable {
    public let pid: Int32
    public var name: String
    /// The first path lsof listed for it on the volume; empty when only DiskArbitration named it.
    public var openPath: String
    /// How `openPath` is used. Nil when only DiskArbitration named the process.
    public var usage: BlockerUsage?
    /// How many of its open files (including cwd/txt records) are on the volume.
    public var fileCount: Int
    /// The process's kernel start time when it was scanned, used to detect a recycled
    /// PID before signalling (see `ProcessKiller.targetsSameProcess`). Nil = unknown.
    public var startedAt: Double?
    /// Owned by another user (root daemons such as Spotlight's `mds`): Tinker can't signal it.
    public var isOtherUser: Bool
    /// `openPath` no longer exists: typically a working directory inside a deleted folder.
    public var isPathMissing: Bool
    /// DiskArbitration named it as the process that refused the unmount.
    public var refusedUnmount: Bool
    /// The refusing process's own explanation, when it gave one.
    public var refusalMessage: String?
    /// Tinker itself: listed when it runs from the volume (a disk image, an external drive).
    public var isSelf: Bool
    /// A service macOS runs as the user (Spotlight's and Quick Look's workers, fileproviderd):
    /// see `isSystemService(executablePath:isRegularApp:)`.
    public var isSystem: Bool
    public var id: Int32 { pid }

    public init(pid: Int32, name: String, openPath: String, usage: BlockerUsage? = .openFile,
                fileCount: Int = 1, startedAt: Double? = nil, isOtherUser: Bool = false,
                isPathMissing: Bool = false, refusedUnmount: Bool = false,
                refusalMessage: String? = nil, isSelf: Bool = false, isSystem: Bool = false) {
        self.pid = pid
        self.name = name
        self.openPath = openPath
        self.usage = usage
        self.fileCount = fileCount
        self.startedAt = startedAt
        self.isOtherUser = isOtherUser
        self.isPathMissing = isPathMissing
        self.refusedUnmount = refusedUnmount
        self.refusalMessage = refusalMessage
        self.isSelf = isSelf
        self.isSystem = isSystem
    }

    /// Whether Tinker may offer Quit / Force Quit (and include it in Quit All): not another
    /// user's process (it would only fail), not Tinker itself, and not a macOS service, which
    /// lets go on its own and which the row's note says to wait for.
    public var canSignal: Bool { !isOtherUser && !isSelf && !isSystem }

    /// A process macOS ships and runs for the user, which Eject Helper leaves alone: an executable
    /// under the system's folders (`PortKill.isSystemExecutable`), except a command-line tool
    /// people run themselves (a shell `cd`'d onto the volume, vim, python: `/usr/bin`, `/bin`) and
    /// an app with a Dock icon (Preview, TextEdit and QuickTime Player live in /System/Applications).
    public static func isSystemService(executablePath path: String, isRegularApp: Bool) -> Bool {
        PortKill.isSystemExecutable(path) && !PortKill.isCommandLineTool(path) && !isRegularApp
    }
}

/// Parses lsof field output (`lsof -F pcfn`, optionally NUL-terminated with `-F 0pcfn`).
public enum LSOFParser {
    /// One BlockingProcess per PID, in lsof's order. Each keeps its command name, its first
    /// path with that record's descriptor kind, and the number of files it has open there.
    ///
    /// With `0` in the field list every field ends in NUL and every process or file set also
    /// ends in a newline, so a path containing a newline survives. Without it, fields are
    /// split on newlines.
    public static func parse(_ output: String) -> [BlockingProcess] {
        var order: [Int32] = []
        var byPID: [Int32: BlockingProcess] = [:]
        var currentPID: Int32?
        var currentUsage: BlockerUsage = .openFile

        for field in fields(of: output) {
            guard let tag = field.first else { continue }
            let value = String(field.dropFirst())

            switch tag {
            case "p":
                currentUsage = .openFile
                if let pid = Int32(value) {
                    currentPID = pid
                    if byPID[pid] == nil {
                        order.append(pid)
                        byPID[pid] = BlockingProcess(pid: pid, name: "", openPath: "", fileCount: 0)
                    }
                } else {
                    currentPID = nil
                }
            case "c":
                if let pid = currentPID { byPID[pid]?.name = value }
            case "f":
                currentUsage = BlockerUsage(lsofDescriptor: value)
            case "n":
                guard let pid = currentPID, var process = byPID[pid] else { continue }
                process.fileCount += 1
                if process.openPath.isEmpty {
                    process.openPath = value
                    process.usage = currentUsage
                }
                byPID[pid] = process
            default:
                continue
            }
        }

        return order.compactMap { byPID[$0] }
    }

    /// The raw fields, each starting with its one-letter tag.
    static func fields(of output: String) -> [Substring] {
        guard output.contains("\0") else {
            return output.split(separator: "\n", omittingEmptySubsequences: true)
        }
        // NUL mode: a set's closing newline lands at the front of the next field.
        return output.split(separator: "\0", omittingEmptySubsequences: true)
            .map { $0.drop(while: { $0 == "\n" }) }
            .filter { !$0.isEmpty }
    }
}

/// Combines what DiskArbitration and lsof each found into the list the window shows.
public enum BlockerList {
    /// The refusing process goes first: it is the one that actually said no. When lsof saw it
    /// too, its lsof row moves to the front with the refusal folded in, so each PID shows once.
    public static func merge(refusing: BlockingProcess?, scanned: [BlockingProcess]) -> [BlockingProcess] {
        guard var refusing else { return scanned }
        refusing.refusedUnmount = true
        guard let index = scanned.firstIndex(where: { $0.pid == refusing.pid }) else {
            return [refusing] + scanned
        }
        var rest = scanned
        var row = rest.remove(at: index)
        row.refusedUnmount = true
        row.refusalMessage = refusing.refusalMessage ?? row.refusalMessage
        row.isOtherUser = row.isOtherUser || refusing.isOtherUser
        row.isSelf = row.isSelf || refusing.isSelf
        row.isSystem = row.isSystem || refusing.isSystem
        return [row] + rest
    }

    /// The rows Quit All may signal.
    public static func signallable(_ blockers: [BlockingProcess]) -> [BlockingProcess] {
        blockers.filter(\.canSignal)
    }
}

/// Plain-language text for a blocker row.
public enum BlockerAdvice {
    /// What the process is doing with the volume, for the row's subtitle.
    public static func usageLabel(for blocker: BlockingProcess) -> String {
        switch blocker.usage {
        case .workingDirectory?:
            return blocker.isPathMissing ? "Working folder (deleted)" : "Working folder"
        case .rootDirectory?: return "Root folder"
        case .program?: return "Running from the volume"
        case .openFile?: return blocker.isPathMissing ? "Open file (deleted)" : "Open file"
        case .other(let fd)?: return "Open (\(fd))"
        case nil: return blocker.refusedUnmount ? "Refused the unmount" : "Using the volume"
        }
    }

    /// A note for blockers that need more than a Quit button, or nil. Tinker itself says how to
    /// eject it, known system daemons get a specific explanation, and any other user's process or
    /// macOS service a generic one.
    public static func note(for blocker: BlockingProcess) -> String? {
        if blocker.isSelf {
            return "Tinker is running from this volume. Quit Tinker, then eject the volume in Finder."
        }
        switch blocker.name {
        case "mds", "mds_stores", "mdworker", "mdworker_shared", "mdsync":
            return "Spotlight is indexing this volume. Wait for it to finish, or add the volume to "
                + "Spotlight's privacy list in System Settings."
        case "backupd", "backupd-helper":
            return "Time Machine is using this volume. Stop the backup, then eject again."
        case "fseventsd":
            return "macOS is still recording file changes on this volume. Try again in a moment."
        default:
            break
        }
        if blocker.isOtherUser {
            return "Owned by another user (a system service), so Tinker can't stop it without "
                + "admin rights. It often lets go on its own within a few seconds."
        }
        if blocker.isSystem {
            return "A macOS service, so Tinker leaves it running. It usually lets go on its own "
                + "within a few seconds; try the eject again then."
        }
        if blocker.usage == .workingDirectory && blocker.isPathMissing {
            return "It was started in a folder that has since been deleted, which still holds "
                + "the volume. Quit it (often a shell or a dev server)."
        }
        return nil
    }
}

/// What to tell the user when an eject only partly worked.
public enum EjectAdvice {
    /// The physical disk under a volume, given the whole-media flag and BSD name of every
    /// IOMedia from the volume up through its IOKit ancestors. The outermost whole disk: an
    /// APFS volume (disk5s1) sits on a synthesized container disk (disk5) that is itself
    /// carved from a partition (disk4s2) of the real drive (disk4), and every volume on that
    /// drive has to be unmounted before it is safe to unplug. Nil when no media is whole.
    public static func physicalDisk(mediaChain: [(bsdName: String?, isWhole: Bool)]) -> String? {
        mediaChain.last(where: { $0.isWhole && $0.bsdName != nil })?.bsdName
    }

    /// The status after the whole-device eject failed but unmounting this one volume worked.
    /// `otherVolumes` names the device's volumes still mounted (nil when Tinker couldn't tell):
    /// only with none left is the drive safe to unplug. A disk image has nothing to unplug.
    public static func unmountedOnlyMessage(volume: String, otherVolumes: [String]?, isDiskImage: Bool) -> String {
        let device = isDiskImage ? "disk image" : "drive"
        guard let otherVolumes else {
            return isDiskImage
                ? "Unmounted \(volume), but the disk image itself wasn't ejected."
                : "Unmounted \(volume), but the drive itself wasn't ejected. If it has other "
                    + "volumes, eject those too before unplugging it."
        }
        guard !otherVolumes.isEmpty else {
            return isDiskImage
                ? "Unmounted \(volume). Nothing else from the disk image is mounted, though macOS "
                    + "didn't eject the image itself."
                : "Unmounted \(volume). Nothing else on the drive is mounted, so it's safe to "
                    + "unplug, though macOS didn't eject the drive itself."
        }
        let names = otherVolumes.count == 1 ? otherVolumes[0]
            : otherVolumes.dropLast().joined(separator: ", ") + " and " + otherVolumes[otherVolumes.count - 1]
        let verb = otherVolumes.count == 1 ? "is" : "are"
        let pronoun = otherVolumes.count == 1 ? "it" : "them"
        var message = "Unmounted \(volume), but the \(device) wasn't ejected: \(names) on it \(verb) still mounted."
        if !isDiskImage { message += " Eject \(pronoun) too before unplugging the drive." }
        return message
    }
}
