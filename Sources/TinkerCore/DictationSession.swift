import Foundation

// Dictation's session as a pure state machine: what a shortcut press, a key release, Esc and the
// recogniser's reports do in each phase, and which effects the app layer must carry out. The toy
// feeds it events and performs what it returns, so the order of things (a release before the
// recogniser is ready, Esc while finishing, a failure mid-way) is decided here and tested, not
// scattered over callbacks.

/// Why a dictation could not run or produced nothing. `title` and `detail` are the pill's two
/// lines, `symbol` its icon.
public enum DictationFailure: Equatable, Sendable {
    case microphoneDenied
    case microphoneMuted
    case noMicrophone
    /// The recognition stopped for a reason that isn't one of the server's own.
    case recognizerFailed
    case nothingHeard
    /// The dictation server didn't answer: no address set, a wrong one, or the server is down.
    case serverUnreachable(ServerProblem)
    /// The server answered and refused, or failed mid-dictation; its own words.
    case serverError(String)

    public enum ServerProblem: Equatable, Sendable {
        case noAddress
        case unreachable
        /// TLS failed: the certificate is for another name (a short name for a host whose
        /// certificate carries its full one).
        case certificate
    }

    public var title: String {
        switch self {
        case .microphoneDenied: return "Microphone is off for Tinker"
        case .microphoneMuted: return "Microphone is muted"
        case .noMicrophone: return "No microphone found"
        case .recognizerFailed: return "Dictation stopped"
        case .nothingHeard: return "Didn't hear anything"
        case .serverUnreachable(.noAddress): return "No dictation server set"
        case .serverUnreachable(.certificate): return "Can't reach the dictation server"
        case .serverUnreachable: return "The dictation server is down"
        case .serverError: return "The dictation server stopped"
        }
    }

    public var detail: String {
        switch self {
        case .microphoneDenied: return "Allow it in System Settings, under Privacy & Security"
        case .microphoneMuted: return "Unmute it, then try again"
        case .noMicrophone: return "Connect one, then try again"
        case .recognizerFailed: return "Try again"
        case .nothingHeard: return "Speak once the pill says Listening"
        case .serverUnreachable(.noAddress): return "Add its address in Dictation's Settings"
        case .serverUnreachable(.unreachable): return "Start it, or check its address in Settings"
        case .serverUnreachable(.certificate): return "Use the server's full name in Settings"
        case .serverError(let message): return message
        }
    }

    public var symbol: String {
        switch self {
        case .microphoneMuted: return "mic.slash.fill"
        case .nothingHeard: return "waveform.badge.magnifyingglass"
        case .serverUnreachable: return "network.slash"
        default: return "exclamationmark.triangle.fill"
        }
    }
}

public enum DictationPhase: Equatable, Sendable {
    case idle
    /// The microphone is already filling a buffer; the recogniser is connecting to the server.
    case preparing
    case listening
    /// Input has stopped; the recogniser is settling its last words.
    case finishing
    case failed(DictationFailure)
}

/// How a session was started, which decides what ends it: a second press for a toggle, the key
/// coming back up for hold-to-talk.
public enum DictationTrigger: Equatable, Sendable {
    case toggle, hold
}

public enum DictationEvent: Equatable, Sendable {
    case togglePressed
    case holdPressed
    case holdReleased
    /// Esc, or anything else that means "never mind".
    case cancelRequested
    /// The server has answered and is taking audio.
    case ready
    /// The recogniser has settled everything; `text` may be empty.
    case finished(text: String)
    case failed(DictationFailure)
    /// The error pill timed out.
    case errorDismissed
    /// `DictationLimits.maxDuration` passed.
    case limitReached
}

public enum DictationEffect: Equatable, Sendable {
    /// Open the microphone and connect to the speech server.
    case begin(DictationTrigger)
    /// Close the microphone, let the recogniser settle, then report `.finished`.
    case finish
    /// Tear everything down without waiting for or inserting anything.
    case abort
    case insert(String)
    case showError(DictationFailure)
    /// Take the pill down.
    case hide
}

public struct DictationSession: Equatable, Sendable {
    public private(set) var phase: DictationPhase = .idle
    public private(set) var trigger: DictationTrigger?
    /// A stop that arrived before the recogniser was ready: honoured the moment it is.
    private var stopWhenReady = false

    public init() {}

    /// True from the start press until the session is back to idle or failed: the microphone may be
    /// open, and Esc is claimed.
    public var isActive: Bool {
        switch phase {
        case .preparing, .listening, .finishing: return true
        case .idle, .failed: return false
        }
    }

    public mutating func handle(_ event: DictationEvent) -> [DictationEffect] {
        switch event {
        case .togglePressed:
            return press(.toggle)
        case .holdPressed:
            // A key already down while a session runs is a repeat or a stray second press: ignored.
            return isActive ? [] : press(.hold)
        case .holdReleased:
            guard isActive, trigger == .hold else { return [] }
            return stop()
        case .limitReached:
            return isActive ? stop() : []
        case .cancelRequested:
            switch phase {
            case .idle: return []
            case .failed: return dismiss()
            case .preparing, .listening, .finishing:
                reset()
                return [.abort, .hide]
            }
        case .ready:
            guard phase == .preparing else { return [] }
            if stopWhenReady {
                stopWhenReady = false
                phase = .finishing
                return [.finish]
            }
            phase = .listening
            return []
        case .finished(let text):
            guard isActive else { return [] }
            reset()
            if DictationText.normalised(text).isEmpty {
                phase = .failed(.nothingHeard)
                return [.abort, .showError(.nothingHeard)]
            }
            return [.insert(text), .hide]
        case .failed(let failure):
            guard isActive else { return [] }
            reset()
            phase = .failed(failure)
            return [.abort, .showError(failure)]
        case .errorDismissed:
            guard case .failed = phase else { return [] }
            return dismiss()
        }
    }

    // MARK: Transitions

    private mutating func press(_ kind: DictationTrigger) -> [DictationEffect] {
        switch phase {
        case .idle, .failed:
            phase = .preparing
            trigger = kind
            stopWhenReady = false
            return [.begin(kind)]
        case .preparing, .listening:
            // A second toggle press ends the session. The hold key's press is handled by the caller
            // before this point, so only a toggle reaches here while active.
            return kind == .toggle ? stop() : []
        case .finishing:
            return []
        }
    }

    /// The stop for any trigger: straight to finishing, or remembered until the recogniser is ready.
    private mutating func stop() -> [DictationEffect] {
        switch phase {
        case .preparing:
            stopWhenReady = true
            return []
        case .listening:
            phase = .finishing
            return [.finish]
        default:
            return []
        }
    }

    private mutating func dismiss() -> [DictationEffect] {
        reset()
        return [.hide]
    }

    private mutating func reset() {
        phase = .idle
        trigger = nil
        stopWhenReady = false
    }
}
