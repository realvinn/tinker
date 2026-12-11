import Foundation

/// How fast an Always On Top mirror captures its window. The panel floats above everything, so it
/// is rarely covered, but it goes unseen whenever the display sleeps, the screen locks, or another
/// screen-saver-level window sits over it. Capturing at full rate then only burns ScreenCaptureKit
/// and WindowServer time. A slow trickle, rather than stopping, keeps the stream alive: nothing has
/// to restart (and possibly fail) when the panel shows again, and the mirror is at most one frame
/// stale when it does.
public enum MirrorCaptureRate: Equatable {
    /// The panel can be seen: full rate.
    case live
    /// Nobody can see the panel: a keep-alive trickle.
    case throttled

    /// Live only while the panel is at least partly on screen and someone could be looking at it.
    public static func forPanel(visible: Bool, userPresent: Bool) -> MirrorCaptureRate {
        visible && userPresent ? .live : .throttled
    }

    /// The cap handed to `SCStreamConfiguration.minimumFrameInterval` (as 1/fps). Window capture
    /// only delivers frames when the window changes, so this is a ceiling, not a steady cost.
    public var framesPerSecond: Int32 {
        switch self {
        case .live: return 30
        case .throttled: return 1
        }
    }
}

/// Serialises rate changes for one capture stream: `SCStream.updateConfiguration` is async, and
/// occlusion can flap while a window is dragged, so at most one update is in flight and the newest
/// wanted rate wins once it lands. A failed update is not retried by itself (a stream that refuses
/// one update will likely refuse the next); the next change of wanted rate tries again.
public struct MirrorCaptureRateReconciler: Equatable {
    /// The rate the stream is known to run at.
    public private(set) var applied: MirrorCaptureRate
    /// The rate of the update currently in flight, if any.
    public private(set) var inFlight: MirrorCaptureRate?
    /// The rate the panel's current state calls for.
    public private(set) var wanted: MirrorCaptureRate

    /// `initial` is the rate the stream was configured with.
    public init(initial: MirrorCaptureRate = .live) {
        applied = initial
        wanted = initial
    }

    /// Records the rate the panel now calls for. Returns the rate to send to the stream now, or
    /// nil when it already runs at that rate or an update is in flight (`finished` picks it up).
    public mutating func want(_ rate: MirrorCaptureRate) -> MirrorCaptureRate? {
        wanted = rate
        guard inFlight == nil, rate != applied else { return nil }
        inFlight = rate
        return rate
    }

    /// Call when the in-flight update completes. Returns the next rate to send if the wanted rate
    /// moved on meanwhile, or nil. After a failure it only sends a rate other than the one that
    /// just failed.
    public mutating func finished(success: Bool) -> MirrorCaptureRate? {
        guard let sent = inFlight else { return nil }
        inFlight = nil
        if success { applied = sent }
        guard wanted != applied, success || wanted != sent else { return nil }
        inFlight = wanted
        return wanted
    }
}
