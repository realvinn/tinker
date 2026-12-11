import Foundation

/// The now-playing title's marquee, as pure state: scroll to the end once, pause so the end can be
/// read, fade out, jump back while invisible, fade in, pause, repeat. A title that fits sits
/// centred and never moves. Times are monotonic seconds passed in by the caller, so the rules are
/// testable without a timer.
public struct Marquee: Equatable {
    /// What the widget shows. The cycle restarts only when this changes. The now-playing
    /// controller republishes on every poll (the position moves while playing), and restarting on
    /// every publish snapped long titles back before they ever reached the end.
    public struct Text: Equatable {
        public var title: String
        public var subtitle: String
        public var source: String

        public init(title: String, subtitle: String, source: String) {
            self.title = title
            self.subtitle = subtitle
            self.source = source
        }
    }

    public enum Phase: Equatable {
        case fits
        case pausedAtStart
        case scrolling
        case pausedAtEnd
        case fadingOut
        case fadingIn
    }

    /// When the owner next needs to call `tick(now:)`.
    public enum Wake: Equatable {
        /// Nothing moves (the text fits): no timer at all.
        case never
        /// The title is moving: tick every frame.
        case frames
        /// Paused until this time: one wake-up then, not a frame timer.
        case at(Double)
    }

    public static let pointsPerSecond = 24.0
    public static let startPause = 1.0
    public static let endPause = 1.5
    public static let fadeDuration = 0.35

    public private(set) var text: Text?
    public private(set) var textWidth = 0.0
    public private(set) var containerWidth = 0.0
    public private(set) var phase: Phase = .fits
    /// The title's leading offset in its field: centred when it fits, 0 → -maxOffset while scrolling.
    public private(set) var offset = 0.0
    public private(set) var alpha = 1.0
    /// When the current phase began.
    private var phaseStart = 0.0

    public init() {}

    public var maxOffset: Double { max(0, textWidth - containerWidth) }
    public var overflows: Bool { maxOffset > 0 }

    public var wake: Wake {
        switch phase {
        case .fits: return .never
        case .pausedAtStart: return .at(phaseStart + Self.startPause)
        case .pausedAtEnd: return .at(phaseStart + Self.endPause)
        case .scrolling, .fadingOut, .fadingIn: return .frames
        }
    }

    /// One full scroll → pause → fade → pause cycle.
    public var cycleDuration: Double {
        Self.startPause + maxOffset / Self.pointsPerSecond + Self.endPause + 2 * Self.fadeDuration
    }

    /// Feeds the shown text and its measured size. Restarts the cycle only when the text or either
    /// width actually changed; the same text republished leaves a running scroll alone. Widths
    /// within half a point count as unchanged (layout rounding). Returns whether it restarted.
    @discardableResult
    public mutating func update(text: Text, textWidth: Double, containerWidth: Double, now: Double) -> Bool {
        guard text != self.text
            || !Self.same(textWidth, self.textWidth)
            || !Self.same(containerWidth, self.containerWidth) else { return false }
        self.text = text
        self.textWidth = textWidth
        self.containerWidth = containerWidth
        restart(now: now)
        return true
    }

    /// Back to the start of the cycle (centred, if the text fits). For resuming after a pause
    /// long enough that catching up would be meaningless.
    public mutating func restart(now: Double) {
        alpha = 1
        if overflows {
            phase = .pausedAtStart
            offset = 0
            phaseStart = now
        } else {
            phase = .fits
            offset = (containerWidth - textWidth) / 2
        }
    }

    /// Advances to `now`. Movement is computed from elapsed time, not counted in ticks, so a late
    /// or coalesced timer never slows the scroll; a tick that lands past a phase's end carries on
    /// into the next phase from the exact boundary.
    public mutating func tick(now: Double) {
        guard phase != .fits else { return }
        if now - phaseStart > cycleDuration {
            restart(now: now)   // slept through whole cycles: start over rather than replay them
            return
        }
        let fade = Self.fadeDuration
        while true {
            let elapsed = now - phaseStart
            switch phase {
            case .fits:
                return
            case .pausedAtStart:
                guard elapsed >= Self.startPause else { return }
                enter(.scrolling, at: phaseStart + Self.startPause)
            case .scrolling:
                let duration = maxOffset / Self.pointsPerSecond
                guard elapsed >= duration else {
                    offset = -Self.pointsPerSecond * elapsed
                    return
                }
                offset = -maxOffset
                enter(.pausedAtEnd, at: phaseStart + duration)
            case .pausedAtEnd:
                guard elapsed >= Self.endPause else { return }
                enter(.fadingOut, at: phaseStart + Self.endPause)
            case .fadingOut:
                guard elapsed >= fade else {
                    alpha = max(0, 1 - elapsed / fade)
                    return
                }
                alpha = 0
                offset = 0   // jump back to the beginning while invisible
                enter(.fadingIn, at: phaseStart + fade)
            case .fadingIn:
                guard elapsed >= fade else {
                    alpha = min(1, elapsed / fade)
                    return
                }
                alpha = 1
                enter(.pausedAtStart, at: phaseStart + fade)
            }
        }
    }

    private mutating func enter(_ next: Phase, at time: Double) {
        phase = next
        phaseStart = time
    }

    private static func same(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.5 }
}
