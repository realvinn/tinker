import CoreGraphics
import Foundation

// The pure half of the app's transient hotkey HUD (`GlassHUD`): the level bar's geometry, where
// the capsule goes, and when it appears, fades, leaves the screen and frees its view.

/// A HUD level bar: `value` on a track that runs from 0 to `maxLevel`. A track longer than 1
/// (a 0–200% boost) carries a tick where 1.0 sits.
public struct HUDLevel: Equatable, Sendable {
    /// Clamped to 0…maxLevel.
    public let value: Double
    /// At least 1, so a plain 0–1 level needs no argument.
    public let maxLevel: Double

    /// Nil when there is no level to show (nil or not a number). A non-finite or sub-1 `maxLevel`
    /// becomes 1.
    public init?(_ level: Double?, maxLevel: Double = 1) {
        guard let level, !level.isNaN else { return nil }
        let top = maxLevel.isFinite ? Swift.max(1, maxLevel) : 1
        self.value = Swift.min(Swift.max(level, 0), top)
        self.maxLevel = top
    }

    /// How much of the track is filled, 0…1.
    public var fraction: Double { value / maxLevel }

    /// Where 1.0 sits along the track (0…1), or nil when the track ends at 1.
    public var unityFraction: Double? { maxLevel > 1 ? 1 / maxLevel : nil }

    /// True above 1.0: the part of the fill past the tick is boost.
    public var isBoosted: Bool { value > 1 }

    /// The value as a whole percentage (1.5 → 150), for VoiceOver.
    public var percent: Int { Int((value * 100).rounded()) }
}

/// Where the HUD goes: the top-right corner of the screen the pointer is on, like the system's
/// own volume and brightness HUD on macOS 26.
public enum HUDLayout {
    /// Gap between the capsule and the visible frame's top and right edges (below the menu bar,
    /// clear of the screen edge).
    public static let inset = CGSize(width: 16, height: 12)

    /// The screen whose frame contains `point` (edges included; the first listed wins on a shared
    /// edge), else the nearest one. Nil only for no screens. Frames are global AppKit coordinates.
    public static func screenIndex(containing point: CGPoint, in frames: [CGRect]) -> Int? {
        if let inside = frames.firstIndex(where: { contains($0, point) }) { return inside }
        return frames.indices.min { distance(point, frames[$0]) < distance(point, frames[$1]) }
    }

    /// The capsule's frame: its top-right corner `inset` from the visible frame's, pulled back
    /// inside the visible frame when it is too big for it.
    public static func frame(size: CGSize, in visible: CGRect, inset: CGSize = inset) -> CGRect {
        var x = visible.maxX - inset.width - size.width
        var y = visible.maxY - inset.height - size.height
        x = Swift.max(visible.minX, x)
        y = Swift.max(visible.minY, y)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    /// The capsule's frame with another overlay already in that corner (the Auto Clicker's
    /// "Clicking" pill, placed by `frame(size:in:)` too): just below it, `gap` apart, so glass never
    /// stacks on glass and the pill stays readable. An `occupied` frame outside `visible` (another
    /// screen) changes nothing.
    public static func frame(size: CGSize, in visible: CGRect, below occupied: CGRect?, gap: CGFloat = 8) -> CGRect {
        guard let occupied, visible.intersects(occupied) else { return frame(size: size, in: visible) }
        let top = Swift.max(inset.height, visible.maxY - occupied.minY + gap)
        return frame(size: size, in: visible, inset: CGSize(width: inset.width, height: top))
    }

    private static func contains(_ rect: CGRect, _ p: CGPoint) -> Bool {
        p.x >= rect.minX && p.x <= rect.maxX && p.y >= rect.minY && p.y <= rect.maxY
    }

    private static func distance(_ p: CGPoint, _ rect: CGRect) -> CGFloat {
        let dx = Swift.max(rect.minX - p.x, 0, p.x - rect.maxX)
        let dy = Swift.max(rect.minY - p.y, 0, p.y - rect.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }
}

/// When the HUD shows and goes: each `show()` keeps it up `holdDuration` longer; then it fades
/// over `fadeDuration` (or leaves at once when `animatesFade` says no), is ordered out, and
/// `releaseAfter` later its view is freed. A `show()` at any point brings it straight back.
/// Nothing is scheduled once it is released, so a HUD nobody uses costs nothing.
///
/// Drives the app through `perform`; the app does the drawing. Confined to the scheduler's
/// context, like `Coalescer`.
public final class HUDTimeline {
    public enum Phase: Equatable, Sendable {
        /// No window content: never shown, or released.
        case hidden
        /// On screen at full opacity; a hide is booked.
        case visible
        /// Fading out; the order-out is booked.
        case fading
        /// Ordered out, view kept for a quick return; the release is booked.
        case parked
    }

    public enum Step: Equatable, Sendable {
        /// Put it on screen at full opacity: build the view if released, position, order front.
        case appear
        /// A fade was running: back to full opacity (it is still on screen).
        case cancelFade
        /// Start fading to transparent over this many seconds.
        case fadeOut(TimeInterval)
        /// Take it off screen, keeping the view.
        case orderOut
        /// Free the view (and window).
        case release
    }

    public let holdDuration: TimeInterval
    public let fadeDuration: TimeInterval
    public let releaseAfter: TimeInterval
    /// Asked when the hold ends. False (Reduce Motion) orders it out with no fade.
    public var animatesFade: () -> Bool = { true }

    public private(set) var phase: Phase = .hidden

    private let scheduler: DelayScheduler
    private let perform: (Step) -> Void
    private var pending: ScheduledWork?

    public init(holdDuration: TimeInterval = 1.2, fadeDuration: TimeInterval = 0.25,
                releaseAfter: TimeInterval = 10, scheduler: DelayScheduler,
                perform: @escaping (Step) -> Void) {
        self.holdDuration = holdDuration
        self.fadeDuration = fadeDuration
        self.releaseAfter = releaseAfter
        self.scheduler = scheduler
        self.perform = perform
    }

    /// Shows the HUD, or keeps it up: the hide moves to `holdDuration` from now.
    public func show() {
        let previous = phase
        book(after: holdDuration) { [weak self] in self?.hide() }
        phase = .visible
        switch previous {
        case .hidden, .parked: perform(.appear)
        case .fading: perform(.cancelFade)
        case .visible: break
        }
    }

    /// Hides it now: with a fade from full view (unless `animated` is false or `animatesFade`
    /// says no), at once from a fade already running. Idempotent.
    public func hide(animated: Bool = true) {
        switch phase {
        case .visible:
            if animated, fadeDuration > 0, animatesFade() {
                phase = .fading
                book(after: fadeDuration) { [weak self] in self?.orderOut() }
                perform(.fadeOut(fadeDuration))
            } else {
                orderOut()
            }
        case .fading:
            if !animated { orderOut() }
        case .hidden, .parked:
            break
        }
    }

    private func orderOut() {
        phase = .parked
        book(after: releaseAfter) { [weak self] in self?.release() }
        perform(.orderOut)
    }

    private func release() {
        pending = nil
        phase = .hidden
        perform(.release)
    }

    /// One booking at a time: every phase has exactly one next step.
    private func book(after delay: TimeInterval, _ action: @escaping () -> Void) {
        pending?.cancel()
        pending = scheduler.schedule(after: delay, action)
    }
}
