import Foundation

/// Whether Tinker may record other apps' audio: macOS's "System Audio Recording" permission (TCC
/// service `kTCCServiceAudioCapture`), which per-app volume needs because it re-renders each app.
public enum AudioCaptureAccess: Equatable {
    /// Not asked yet, or nothing to go on. The permission can't be requested up front: the
    /// prompt comes from the first tap start, so this must never stop a toy from trying.
    case unknown
    case granted
    case denied
}

/// How the engine's latest attempt to start a process tap ended. Reported from the engine's
/// error paths, so the mixer can say why nothing happens instead of leaving it to the log.
public struct TapStartReport: Equatable {
    public enum Stage: Equatable {
        case createTap          // AudioHardwareCreateProcessTap
        case createAggregate    // AudioHardwareCreateAggregateDevice
        case createIOProc       // AudioDeviceCreateIOProcID
        case startDevice        // AudioDeviceStart, where the permission prompt fires
        case started            // every step succeeded
    }

    public let stage: Stage
    /// The failing call's OSStatus; 0 for `.started`.
    public let status: Int32

    public init(stage: Stage, status: Int32) { self.stage = stage; self.status = status }

    public static let started = TapStartReport(stage: .started, status: 0)

    public var failed: Bool { stage != .started }

    /// A failure that can be the permission: tap creation or device start refused, for any reason
    /// other than the process having exited in between (`kAudioHardwareBadObjectError`, '!obj').
    /// The aggregate and IOProc steps don't consult TCC.
    public var couldBeRefusal: Bool {
        (stage == .createTap || stage == .startDevice) && status != Self.badObject
    }

    /// `kAudioHardwareBadObjectError`, spelled out: TinkerCore doesn't link Core Audio.
    static let badObject: Int32 = 0x216F_626A   // '!obj'
}

/// What Tinker knows about audio-capture access, from two sources:
/// - `preflight`: the TCC database's answer, nil when that lookup isn't available;
/// - `lastFailure`: the latest tap start that failed, cleared by the next one that works.
///
/// The TCC answer wins whenever it has one. A denial can't be told from a tap result alone:
/// with the permission missing, macOS reportedly still creates and starts taps and just feeds
/// them silence (AudioCap's README and others; not measured here). A failed start is only
/// evidence when there is no TCC answer at all.
public struct AudioCaptureState: Equatable {
    public var preflight: AudioCaptureAccess?
    public private(set) var lastFailure: TapStartReport?

    public init(preflight: AudioCaptureAccess? = nil, lastFailure: TapStartReport? = nil) {
        self.preflight = preflight
        self.lastFailure = lastFailure
    }

    /// Keeps a failure until a start succeeds. A tap whose process exited mid-build ('!obj') is
    /// expected churn that says nothing about capture either way, so it changes nothing.
    public mutating func record(_ report: TapStartReport) {
        guard report.status != TapStartReport.badObject else { return }
        lastFailure = report.failed ? report : nil
    }

    public var access: AudioCaptureAccess {
        switch preflight {
        case .granted?: return .granted
        case .denied?: return .denied
        case .unknown?: return .unknown   // not answered: the prompt may still be up, so a failure isn't a no
        case nil: return lastFailure?.couldBeRefusal == true ? .denied : .unknown
        }
    }

    /// TCC's preflight result code. Verified on macOS 27.0 against AVFoundation and AX: 0 is
    /// granted, 1 is denied, 2 is not yet asked. Anything else is treated as not asked.
    public static func access(preflightCode code: Int) -> AudioCaptureAccess {
        switch code {
        case 0: return .granted
        case 1: return .denied
        default: return .unknown
        }
    }
}

/// What the mixer tells the user about capture access, if anything.
public enum AudioCaptureNotice: Equatable {
    /// The permission is off: nothing Tinker does to an app's audio can work.
    case denied
    /// A tap wouldn't start and the permission isn't known to be off: show the error.
    case failed(status: Int32)

    public static func notice(for state: AudioCaptureState) -> AudioCaptureNotice? {
        switch state.access {
        case .denied: return .denied
        case .granted: return nil   // a failure then is not about permission; the engine logs it
        case .unknown: return state.lastFailure.map { .failed(status: $0.status) }
        }
    }

    /// An OSStatus the way the log and Apple's headers spell it: a four-character code in quotes
    /// ('nope') when all four bytes are printable, otherwise the signed number (-50), never the
    /// unsigned bit pattern (4294967246).
    public static func statusText(_ status: Int32) -> String {
        let value = UInt32(bitPattern: status)
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> UInt32($0)) }
        guard bytes.allSatisfy({ (0x20..<0x7f).contains($0) }) else { return String(status) }
        return "'" + String(decoding: bytes, as: UTF8.self) + "'"
    }
}
