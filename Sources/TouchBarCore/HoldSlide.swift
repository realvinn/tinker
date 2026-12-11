import CoreGraphics
import Foundation

/// The state behind "hold the mute button, then slide to set the volume" — Apple's Control Strip
/// behaviour. Pure: the interpreter (`PanContainerView`) delivers a hold's begin / change / end,
/// the app layer reads and writes CoreAudio off the main thread, and this decides what the level
/// is and what to show. Nothing here touches a device, a view or a clock.
///
/// The mapping is RELATIVE, so the level never jumps when the hold fires:
///
///     level = clamp(startLevel + (x − anchorX) / trackWidth, 0…1)
///
/// `anchorX` is the finger's x at its FIRST change after the hold began (the hold hook carries no
/// x, and a still finger reports none), `startLevel` is what the device held when the hold began.
/// The two arrive separately — the level from a HAL read on a background queue, the x from the
/// touch stream — in either order, so neither is assumed first. It is absolute against the
/// anchor, not accumulated: after dragging past either end, the level comes back the moment the
/// finger crosses back over the anchor-relative position, like a real slider.
///
/// One session is `begin()` … `end()`. A session that was cancelled (a second finger landed, the
/// bar was rebuilt, the toy switched off) ends the same way; the level it had reached stays, since
/// the overlay and the HUD showed it.
public struct HoldSlide: Equatable {
    /// Points of finger travel from silence to full volume. The overlay draws its track exactly
    /// this wide, so the knob moves as far as the finger does.
    public static let trackWidth: CGFloat = 200

    public enum Phase: Equatable {
        /// No hold in progress.
        case idle
        /// The hold fired; the device has not reported its level yet.
        case opening
        /// The device reported a level; moves change it.
        case sliding
        /// The device has no settable volume: nothing to slide, the HUD says so.
        case unavailable
    }

    /// What a hold-and-slide drives. The state machine is the same for all of them (a level on a
    /// 0...1 track, relative to where the hold began); only the glyph and the scale the app layer
    /// maps the level onto differ.
    public enum Style: Equatable {
        /// The default output's volume.
        case volume
        /// An app's Per-App Audio volume, 0...200%: the track covers the whole range, so 100% sits
        /// in the middle (`fullScale` is what a full track means).
        case appVolume
        /// The built-in display's backlight, or an external monitor's over DDC.
        case brightness
        /// The keyboard backlight.
        case keyboardLight

        /// The device value a full track stands for: the app layer writes `level * fullScale`.
        public var fullScale: Float { self == .appVolume ? 2 : 1 }
    }

    /// What the overlay draws and the HUD shows. Nil until the device has reported.
    public struct Display: Equatable {
        public var level: Float
        public var muted: Bool
        public var style: Style
        /// The bundled lucide glyph for this state: a speaker (`volume-x`, `volume-1`, `volume-2`),
        /// a sun (`sun-dim`, `sun`) or the keyboard.
        public var glyph: String { HoldSlide.glyph(style: style, level: level, muted: muted) }

        public init(level: Float, muted: Bool, style: Style = .volume) {
            self.level = level; self.muted = muted; self.style = style
        }
    }

    /// A change to push to the device. `unmute` is set on the first write made while the finger
    /// moves right over a muted device: clear mute first, then set the level — the hardware key's
    /// rule, and the same one the two-finger pan follows. That holds at full volume too, where the
    /// level has nowhere to go: the write then carries the unchanged level and the unmute.
    public struct Write: Equatable {
        public var level: Float
        public var unmute: Bool

        public init(level: Float, unmute: Bool) { self.level = level; self.unmute = unmute }

        /// Two writes that never reached the device, as one: the newer level, and an unmute if
        /// either asked for one (a coalesced drag must not swallow the unmute).
        public func merged(with newer: Write) -> Write {
            Write(level: newer.level, unmute: unmute || newer.unmute)
        }
    }

    public let trackWidth: CGFloat
    public let style: Style
    public private(set) var phase: Phase = .idle
    public private(set) var display: Display?
    /// True once a write was issued this session: what `end()` reports.
    public private(set) var changed = false

    private var startLevel: Float = 0
    private var anchorX: CGFloat?
    private var latestX: CGFloat?
    private var applied: Float = 0
    /// Where the finger last was, as an unclamped level: it keeps moving past either end of the
    /// track, which is how a slide to the right is still seen once the level is pinned at 1.
    private var lastTravel: Float = 0
    private var muted = false

    public init(trackWidth: CGFloat = HoldSlide.trackWidth, style: Style = .volume) {
        self.trackWidth = max(1, trackWidth)
        self.style = style
    }

    /// The hold fired. Drops anything left from an earlier session.
    public mutating func begin() {
        self = HoldSlide(trackWidth: trackWidth, style: style)
        phase = .opening
    }

    /// The device's state, read when the hold began. `level` is nil when it has no settable
    /// volume. If the finger already moved, that travel counts from its anchor.
    public mutating func deviceReported(level: Float?, muted: Bool) -> Write? {
        guard phase == .opening else { return nil }
        guard let level, level.isFinite else {
            phase = .unavailable
            return nil
        }
        startLevel = Self.clamp(level)
        applied = startLevel
        lastTravel = startLevel
        self.muted = muted
        phase = .sliding
        display = Display(level: startLevel, muted: muted, style: style)
        return recompute()
    }

    /// The finger's x while the hold is active, in the bar's coordinates. The first one anchors.
    public mutating func move(x: CGFloat) -> Write? {
        guard phase != .idle, x.isFinite else { return nil }
        latestX = x
        if anchorX == nil { anchorX = x }
        return phase == .sliding ? recompute() : nil
    }

    /// The hold is over — finger lifted or taken away. True if it changed the level.
    @discardableResult
    public mutating func end() -> Bool {
        let didChange = changed
        self = HoldSlide(trackWidth: trackWidth, style: style)
        return didChange
    }

    private mutating func recompute() -> Write? {
        guard let anchorX, let latestX else { return nil }
        let travel = startLevel + Float((latestX - anchorX) / trackWidth)
        let level = Self.clamp(travel)
        // Sub-0.1% wobble from a resting fingertip is not worth a coreaudiod round trip; the
        // ends are exempt so a slide to the edge lands exactly on 0 or 1.
        let significant = abs(level - applied) >= 0.001 || (level != applied && (level == 0 || level == 1))
        // The direction comes from the finger, not the level: muted at full volume, a slide to
        // the right cannot raise the level but must still unmute. Same wobble threshold.
        var movedRight = false
        if abs(travel - lastTravel) >= 0.001 {
            movedRight = travel > lastTravel
            lastTravel = travel
        }
        let unmute = muted && (movedRight || level > applied)
        guard significant || unmute else { return nil }
        applied = level
        if unmute { muted = false }
        display = Display(level: level, muted: muted, style: style)
        changed = true
        return Write(level: level, unmute: unmute)
    }

    private static func clamp(_ value: Float) -> Float { min(1, max(0, value)) }

    /// The speaker glyph for the overlay: crossed out when muted or silent, one wave up to half
    /// volume, two above. (The bundled set has no zero-wave `volume`; `volume-x` serves silence.)
    public static func glyph(level: Float, muted: Bool) -> String {
        if muted || level <= 0 { return "volume-x" }
        return level <= 0.5 ? "volume-1" : "volume-2"
    }

    /// The overlay's glyph for a style: the speaker above, a dim or full sun for a display (the
    /// bundled set has no sun-off), the keyboard for its backlight.
    public static func glyph(style: Style, level: Float, muted: Bool) -> String {
        switch style {
        case .volume, .appVolume: return glyph(level: level, muted: muted)
        case .brightness: return level <= 0.5 ? "sun-dim" : "sun"
        case .keyboardLight: return "keyboard"
        }
    }
}

/// A one-slot, last-writer-wins mailbox between the main thread (which posts a new level on every
/// touch sample) and a background queue (which writes it to the device). A fast drag makes samples
/// far faster than coreaudiod answers; queueing each would play stale levels after the finger
/// stopped. `post` replaces anything unsent (merging, so a pending unmute survives); the first
/// post after a drain returns true — the caller then schedules ONE drain, which loops on `take()`
/// until it returns nil. Safe from any thread.
public final class LatestValueMailbox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: Value?
    private var draining = false

    public init() {}

    /// Stores `value`; `merging` combines it with an unsent older one (default: newest wins).
    /// Returns true when the caller must schedule a drain (none is running).
    public func post(_ value: Value, merging: (Value, Value) -> Value = { _, newer in newer }) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        pending = pending.map { merging($0, value) } ?? value
        if draining { return false }
        draining = true
        return true
    }

    /// The next value to send, or nil — which also ends the drain, so the next `post` asks for a
    /// new one.
    public func take() -> Value? {
        lock.lock()
        defer { lock.unlock() }
        if let value = pending {
            pending = nil
            return value
        }
        draining = false
        return nil
    }
}
