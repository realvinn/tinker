import Foundation

/// The skip list: apps per-app audio never controls, by settings key (the owning app's bundle ID).
///
/// A tap re-renders an app's output through an aggregate device. That is harmless for a music
/// player and wrong for two kinds of app:
/// - calls: Zoom, Teams, FaceTime and Webex cancel echo against what they play, and their audio
///   stack expects to own the output it chose. Re-rendered, possibly on another device and a
///   buffer later, the far end can hear itself;
/// - pro audio: Logic, GarageBand, Live, MainStage, Pro Tools and REAPER run at small buffers
///   with latency compensation, which a tap's extra hop throws off.
/// So these are on the list out of the box. The user can take any of them off, and put any other
/// app on; what they changed is stored as two short lists (`added`, `removed`) rather than a
/// copy of the whole list, so a default added in a later version still reaches them.
///
/// Keys match without regard to case: bundle IDs are case-insensitive, and Core Audio and
/// LaunchServices don't always spell one alike.
public struct AudioBypassList: Equatable {
    public struct Entry: Equatable {
        public let key: String
        public let name: String
        public init(key: String, name: String) { self.key = key; self.name = name }
    }

    /// Checked on macOS 27.0 (installed apps' Info.plist, and Core Audio's process list for
    /// `avconferenced`) or against published MDM / crash-report identifiers.
    public static let defaults: [Entry] = [
        Entry(key: "us.zoom.xos", name: "Zoom"),
        Entry(key: "com.microsoft.teams2", name: "Microsoft Teams"),
        Entry(key: "com.microsoft.teams", name: "Microsoft Teams (classic)"),
        Entry(key: "com.apple.FaceTime", name: "FaceTime"),
        // FaceTime's calls (and Continuity phone calls) play from this daemon, not the app.
        Entry(key: "com.apple.avconferenced", name: "FaceTime calls"),
        Entry(key: "Cisco-Systems.Spark", name: "Webex"),
        Entry(key: "com.webex.meetingmanager", name: "Webex Meetings"),
        Entry(key: "com.apple.logic10", name: "Logic Pro"),
        Entry(key: "com.apple.garageband10", name: "GarageBand"),
        Entry(key: "com.apple.mainstage3", name: "MainStage"),
        Entry(key: "com.ableton.live", name: "Ableton Live"),
        Entry(key: "com.avid.ProTools", name: "Pro Tools"),
        Entry(key: "com.cockos.reaper", name: "REAPER"),
    ]

    /// Keys the user put on the list, in the order they did.
    public private(set) var added: [String]
    /// Defaults the user took off.
    public private(set) var removed: [String]

    public init(added: [String] = [], removed: [String] = []) {
        self.added = added
        self.removed = removed
    }

    /// The list in force: the defaults still on it, then the user's own additions.
    public var keys: [String] {
        let off = Set(removed.map(Self.fold))
        let defaults = Self.defaults.map(\.key).filter { !off.contains(Self.fold($0)) }
        let known = Set(Self.defaults.map { Self.fold($0.key) })
        return defaults + added.filter { !known.contains(Self.fold($0)) }
    }

    /// Nothing changed from the defaults.
    public var isDefault: Bool { keys == Self.defaults.map(\.key) }

    public func contains(_ key: String) -> Bool {
        let folded = Self.fold(key)
        return keys.contains { Self.fold($0) == folded }
    }

    /// Put `key` on the list or take it off. A default is taken off by remembering it in
    /// `removed`; any other key comes and goes from `added`.
    public mutating func set(_ on: Bool, for key: String) {
        let folded = Self.fold(key)
        let isDefault = Self.defaults.contains { Self.fold($0.key) == folded }
        added.removeAll { Self.fold($0) == folded }
        removed.removeAll { Self.fold($0) == folded }
        if isDefault {
            if !on { removed.append(key) }
        } else if on {
            added.append(key)
        }
    }

    /// The name a default entry goes by, for an app that isn't installed.
    public static func defaultName(for key: String) -> String? {
        let folded = fold(key)
        return defaults.first { fold($0.key) == folded }?.name
    }

    private static func fold(_ key: String) -> String { key.lowercased() }
}

/// A list of keys as one stored string: one key per line. Settings keys are bundle IDs or
/// executable names, which never hold a line break.
public enum StoredKeyList {
    public static func decode(_ stored: String?) -> [String] {
        guard let stored else { return [] }
        return stored.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    /// nil for an empty list, so nothing is left behind in the store.
    public static func encode(_ keys: [String]) -> String? {
        keys.isEmpty ? nil : keys.joined(separator: "\n")
    }
}
