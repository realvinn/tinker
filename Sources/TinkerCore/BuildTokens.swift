import Foundation

/// At most one build per key in flight, and at most one more behind it, however many requests
/// arrive. The per-app audio engine keys its tap builds with it, so a slider drag that crosses
/// the "needs a tap" line sixty times a second, or a burst of device notifications, can't queue
/// sixty builds.
///
/// A key moves through three states:
///
///     idle ──request──▶ queued ──begin──▶ running ──finish──▶ idle
///                         ▲                  │ (a request came in while running)
///                         └──────finish──────┘
///
/// - `request` while *queued* does nothing: the queued build hasn't started, so it will read the
///   latest settings anyway.
/// - `request` while *running* books exactly one follow-up, handed out by `finish`, because the
///   running build may have read the settings before they changed.
/// - `reset` (coreaudiod restarted, the engine stopped) makes every outstanding token stale:
///   `begin` refuses it and `finish` ignores it, so a build that completes afterwards can't
///   touch the new state.
///
/// Confined to one context (the engine's queue), like `Coalescer`.
public struct BuildTokens<Key: Hashable> {
    public struct Token: Equatable {
        public let key: Key
        fileprivate let generation: UInt64
    }

    private enum State {
        case queued(UInt64)
        case running(UInt64, again: Bool)

        var generation: UInt64 {
            switch self {
            case .queued(let g), .running(let g, _): return g
            }
        }
    }

    private var states: [Key: State] = [:]
    private var nextGeneration: UInt64 = 0

    public init() {}

    /// Ask for a build of `key`. A token means "start one": `begin` it, build, then `finish` it.
    /// nil means one is already queued or running, and that one covers this request.
    public mutating func request(_ key: Key) -> Token? {
        switch states[key] {
        case nil:
            return queue(key)
        case .queued:
            return nil
        case .running(let g, _):
            states[key] = .running(g, again: true)
            return nil
        }
    }

    /// The queued build is starting now. False for a stale token: don't build.
    public mutating func begin(_ token: Token) -> Bool {
        guard case .queued(let g)? = states[token.key], g == token.generation else { return false }
        states[token.key] = .running(g, again: false)
        return true
    }

    /// The build holding `token` is done. Returns the follow-up token (already queued: `begin` it)
    /// when requests came in while it ran, otherwise nil. A stale token changes nothing.
    public mutating func finish(_ token: Token) -> Token? {
        guard case .running(let g, let again)? = states[token.key], g == token.generation else { return nil }
        if again { return queue(token.key) }
        states[token.key] = nil
        return nil
    }

    /// True while `token` is the key's queued or running build.
    public func isCurrent(_ token: Token) -> Bool {
        states[token.key]?.generation == token.generation
    }

    /// True while a build for `key` is queued or running.
    public func isBusy(_ key: Key) -> Bool { states[key] != nil }

    /// Forget every build: all outstanding tokens go stale.
    public mutating func reset() {
        states = [:]
    }

    private mutating func queue(_ key: Key) -> Token {
        nextGeneration += 1
        states[key] = .queued(nextGeneration)
        return Token(key: key, generation: nextGeneration)
    }
}
