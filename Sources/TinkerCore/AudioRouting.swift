import Foundation

/// The §3 rule for which output devices earn their own volume slider, kept pure
/// over plain arrays so it is testable without Core Audio.
public enum AudioRouting {
    /// UID prefix of the private aggregate each process tap renders through (`ProcessTap`:
    /// "tinker.tap.<uuid>").
    public static let tapAggregateUIDPrefix = "tinker.tap."

    /// Tinker's own tap aggregates. Private ones stay out of other apps' device lists but not out
    /// of their creator's, and they carry the output device's channels, so they look like any
    /// other output here. They are never a route or a slider, and they come and go with every
    /// tap build.
    public static func isTapAggregate(uid: String) -> Bool { uid.hasPrefix(tapAggregateUIDPrefix) }

    /// Devices that warrant their own volume slider: deduped in first-seen
    /// order, excluding nil routes, the system default, and anything no
    /// longer connected.
    public static func sliderDeviceUIDs(routes: [String?],
                                        defaultUID: String?,
                                        available: [String]) -> [String] {
        // Set lookup: `available` grows with every connected device, and this
        // runs on every app-list change.
        let connected = Set(available)
        var seen = Set<String>()
        var result: [String] = []
        for case let uid? in routes where uid != defaultUID && connected.contains(uid) {
            if seen.insert(uid).inserted { result.append(uid) }
        }
        return result
    }

    /// Whether Tinker's own software gain may be applied to audio bound for
    /// `uid` — the §3 row rule again, minus "some app is routed here" (the
    /// caller only asks about devices it renders to).
    ///
    /// The gain and its slider have to appear and disappear together. A device
    /// that stops earning a row — unplugged, promoted to system default, or
    /// found to have a real volume control after all — keeps no attenuation,
    /// because the mixer would show nothing the user could raise it back with.
    public static func carriesSoftwareGain(uid: String,
                                           defaultUID: String?,
                                           connected: [String],
                                           hasHardwareVolume: Bool) -> Bool {
        uid != defaultUID && connected.contains(uid) && !hasHardwareVolume
    }

    /// The route picker's entry for a saved route whose device isn't connected now (switched
    /// off, out of range, unplugged), or nil when there is nothing to add: no saved route, or its
    /// device is connected. The app plays on a fallback meanwhile, but the route stays saved and
    /// comes back with the device, so the picker keeps showing it; with no entry for its
    /// selection the picker drew blank. `knownName` is the device's name if it was seen since
    /// launch.
    public static func disconnectedRouteLabel(saved: String?, connected: [String],
                                              knownName: String?) -> String? {
        guard let saved, !connected.contains(saved) else { return nil }
        return "\(knownName ?? "Saved device") (disconnected)"
    }
}
