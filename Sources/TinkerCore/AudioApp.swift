import Foundation

/// An application currently producing audio: one owning app (its helpers folded in), as the
/// mixer rows used it before app groups. `pid` is the owning app's pid and `bundleID` its settings
/// key, so a row keyed by either stays put while helpers come and go.
public struct AudioApp: Equatable {
    public let pid: Int32
    public let bundleID: String
    public let name: String
    public init(pid: Int32, bundleID: String, name: String) {
        self.pid = pid; self.bundleID = bundleID; self.name = name
    }
}

/// Per-app audio preferences, persisted by settings key (the owning app's bundle ID).
public struct AppAudioSettings: Equatable {
    /// The app's volume: 0 silent, 1 its own level, up to 2 boosted (a limiter keeps a boosted
    /// app from clipping).
    public static let volumeRange: ClosedRange<Float> = 0...2

    public var volume: Float
    public var muted: Bool
    public var outputDeviceUID: String?
    /// On the skip list (`AudioBypassList`): never controlled, whatever else is saved. The saved
    /// levels and route stay, unused, and apply again once control is allowed.
    public var bypassed: Bool
    public init(volume: Float = 1, muted: Bool = false, outputDeviceUID: String? = nil, bypassed: Bool = false) {
        self.volume = volume; self.muted = muted; self.outputDeviceUID = outputDeviceUID
        self.bypassed = bypassed
    }

    /// The app plays at its own level: not muted and within the 100% detent.
    public var isUnity: Bool { !muted && abs(volume - 1) < 0.001 }

    /// Everything the mixer's "Reset to Default" puts back: 100%, not muted, no route.
    public var isDefault: Bool { isUnity && outputDeviceUID == nil }

    /// Whether the app is under control at all: turned down or up, muted or routed, and not on
    /// the skip list. An app at 100% with no route gets no tap, no aggregate and no IO thread; the
    /// engine doesn't even follow its run state unless the mixer is open. (A routed app may still
    /// need no tap: see `AudioTapPolicy`.)
    public var needsTap: Bool { !bypassed && !isDefault }

    /// The volume the engine applies: clamped to `volumeRange`, NaN treated as 1.
    public var clampedVolume: Float {
        volume.isNaN ? 1 : min(Self.volumeRange.upperBound, max(Self.volumeRange.lowerBound, volume))
    }
}

/// Whether a controlled app needs a tap right now, kept pure so the no-op rule is testable.
///
/// A tap costs an aggregate device, an IO thread while the app plays, and a re-render of every
/// buffer. One that changes nothing (full volume, not muted, "routed" to the very device the app
/// already plays to) is pure cost: a saved route of "MacBook Pro Speakers" for WhatsApp, or for
/// the alert sounds, used to build a tap for every notification.
public enum AudioTapPolicy {
    /// - `target`: where the tap would render (`AudioTargetResolver`), nil for nowhere.
    /// - `playsTo`: where the app's own output goes: the device it is playing to, or while it is
    ///   idle, where it will play (the default output; the alert device for system sounds).
    public static func needsTap(_ settings: AppAudioSettings, target: String?, playsTo: String?) -> Bool {
        guard target != nil else { return false }   // nowhere to render: the app plays untouched
        guard !settings.bypassed else { return false }   // the skip list: never tapped
        if !settings.isUnity { return true }
        guard settings.outputDeviceUID != nil else { return false }
        return target != playsTo
    }
}

/// Settings keys, and where settings saved under older keys move to.
///
/// A process's audio belongs to the app that owns it (`OwningAppResolver`): Chrome's audio
/// service to Chrome, `com.apple.WebKit.GPU` to Safari or whichever app hosts the web view.
/// Settings are keyed by that app's bundle ID. Before this, keys came from each process's own
/// bundle ID, so every WebKit app shared `com.apple.WebKit.GPU`, raw helper IDs such as
/// `com.hnc.Discord.helper.Renderer` were keys of their own, and a process without a bundle was
/// `pid.N`, which a reused pid inherited.
public enum AudioSettingsKeys {
    /// The settings key for a process.
    /// - `ownerBundleID`: the owning app's bundle ID (the process's own when it owns itself).
    /// - `caBundleID`: Core Audio's bundle ID for the process itself.
    /// - `processName`: the executable's name, for processes with no bundle at all
    ///   (`systemsoundserverd`, a command-line tool): stable across launches, unlike the pid.
    public static func key(ownerBundleID: String?, caBundleID: String?, processName: String?,
                           pid: Int32) -> String {
        if let owner = nonEmpty(ownerBundleID) { return stripHelper(owner) }
        if let own = nonEmpty(caBundleID) { return stripHelper(own) }
        if let name = nonEmpty(processName) { return name }
        return "pid.\(pid)"
    }

    /// Keys this process's settings may still sit under, oldest rules first, without `key`.
    public static func legacyKeys(caBundleID: String?, pid: Int32, key: String) -> [String] {
        var keys: [String] = []
        if let raw = nonEmpty(caBundleID) {
            keys.append(raw)                 // the process's own ID: WebKit.GPU, raw helper IDs
            keys.append(stripHelper(raw))    // the `.helper` rule
        }
        keys.append("pid.\(pid)")
        var seen: Set<String> = [key]
        return keys.filter { seen.insert($0).inserted }
    }

    /// "com.hnc.Discord.helper.Renderer" / "com.google.Chrome.helper" → the app's own ID.
    public static func stripHelper(_ id: String) -> String {
        guard let helper = id.range(of: ".helper", options: [.caseInsensitive]) else { return id }
        let stripped = String(id[..<helper.lowerBound])
        return stripped.isEmpty ? id : stripped
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let s, !s.isEmpty else { return nil }
        return s
    }
}

/// Moves settings saved under a legacy key to the owner-based key, once.
///
/// Reads and writes `KeyValueStore` in `AudioMixerModel`'s layout (`audio.<key>.volume`,
/// `.muted`, `.outputDeviceUID`); the tests pin the two together.
public enum AudioSettingsMigration {
    /// If `key` has nothing stored, copy the first legacy key that holds a non-default setting
    /// into it. The legacy key it came from, and every `pid.N` key (a pid is never the same app
    /// twice), are then reset to defaults, so nothing adopts them again. Returns the key moved
    /// from, if any.
    @discardableResult
    public static func adopt(legacy: [String], into key: String, store: KeyValueStore) -> String? {
        var moved: String?
        if !hasStored(key, store) {
            for old in legacy where old != key {
                guard let settings = nonDefault(old, store) else { continue }
                store.setFloat(settings.volume, forKey: volumeKey(key))
                store.setBool(settings.muted, forKey: mutedKey(key))
                store.setString(settings.outputDeviceUID, forKey: routeKey(key))
                moved = old
                break
            }
        }
        for old in legacy where old != key && (old == moved || old.hasPrefix("pid.")) {
            guard nonDefault(old, store) != nil else { continue }
            store.setFloat(1, forKey: volumeKey(old))
            store.setBool(false, forKey: mutedKey(old))
            store.setString(nil, forKey: routeKey(old))
        }
        return moved
    }

    static func volumeKey(_ key: String) -> String { "audio.\(key).volume" }
    static func mutedKey(_ key: String) -> String { "audio.\(key).muted" }
    static func routeKey(_ key: String) -> String { "audio.\(key).outputDeviceUID" }

    private static func hasStored(_ key: String, _ store: KeyValueStore) -> Bool {
        store.float(forKey: volumeKey(key)) != nil || store.bool(forKey: mutedKey(key)) != nil
            || store.string(forKey: routeKey(key)) != nil
    }

    private static func nonDefault(_ key: String, _ store: KeyValueStore) -> AppAudioSettings? {
        let settings = AppAudioSettings(volume: store.float(forKey: volumeKey(key)) ?? 1,
                                        muted: store.bool(forKey: mutedKey(key)) ?? false,
                                        outputDeviceUID: store.string(forKey: routeKey(key)))
        return settings.needsTap ? settings : nil
    }
}

/// An output device as the mixer offers it: the routing picker's entries.
public struct AudioOutputDevice: Hashable {
    public let uid: String
    public let name: String
    /// How it connects, for the picker row's leading icon (`SoundDevice.symbolName`). Defaults to
    /// `.unknown` for a caller that doesn't have it, rather than making every call site supply one.
    public let transport: SoundDevice.Transport
    public init(uid: String, name: String, transport: SoundDevice.Transport = .unknown) {
        self.uid = uid; self.name = name; self.transport = transport
    }
}

/// One controlled app's tap, as the per-app audio engine last saw it.
public struct AudioTapStatus: Equatable {
    public enum Phase: Equatable {
        /// Rendering to `outputUID` (or ready to, the moment the app plays).
        case live
        /// A replacement tap (a new route or device, or a rebuild) is coming up; the old one
        /// plays until it runs.
        case switching
        /// The last build failed; the engine retries shortly. `outputUID` is set when an older
        /// tap still plays meanwhile.
        case retrying
        /// Builds kept failing, or the tap stopped delivering audio and rebuilding didn't help.
        /// The app plays untouched until something changes: its settings, its devices, or the
        /// app restarting.
        case failed
        /// Tinker may not capture audio (System Audio Recording is off for it). No tap is built,
        /// so the app plays untouched; the user has to allow it in System Settings.
        case permissionDenied
    }

    /// Why a `.failed` tap failed.
    public enum Failure: Equatable {
        /// Building or starting the tap kept failing. `status` is the last failing call's
        /// OSStatus, nil when none said why (the new tap never ran, or had no readable format).
        case setup(status: Int32?)
        /// Its IO kept stalling, and rebuilding didn't help.
        case stalled
    }

    public var phase: Phase
    /// The saved route, nil for "follow the app's own device".
    public var requestedOutputUID: String?
    /// The device the tap renders to; nil when no tap exists.
    public var outputUID: String?
    /// The tap's IO is running: the app is playing, through Tinker. False while the app is idle;
    /// the tap stays, so the app's next sound is controlled from its start.
    public var isRunning: Bool
    /// Set with `.failed`, nil in every other phase.
    public var failure: Failure?

    public init(phase: Phase, requestedOutputUID: String?, outputUID: String?, isRunning: Bool = false,
                failure: Failure? = nil) {
        self.phase = phase; self.requestedOutputUID = requestedOutputUID
        self.outputUID = outputUID; self.isRunning = isRunning
        self.failure = phase == .failed ? failure : nil
    }

    /// The saved route is gone (a listener confirmed it), so the app plays on a fallback.
    public var isFallback: Bool {
        guard let requestedOutputUID, let outputUID else { return false }
        return outputUID != requestedOutputUID
    }
}

/// One owning app and every process of it Core Audio knows: the unit the mixer shows as a row
/// and the engine controls with one tap.
public struct AudioAppGroup: Equatable, Identifiable {
    /// The settings key: the owning app's bundle ID (`AudioSettingsKeys`).
    public let key: String
    public var name: String
    /// The owning app's pid (the first member's owner; stable while the app runs).
    public var ownerPID: Int32
    /// Every member process's pid, sorted: the app itself and its helpers.
    public var pids: [Int32]
    /// Some member is running output right now. Always known for a group that has a tap; for
    /// the rest only while the mixer demand is held (`AudioEngineSnapshot.isComplete`).
    public var isPlaying: Bool
    /// The group's tap, nil when it has none (not controlled, or control would change nothing).
    public var tap: AudioTapStatus?
    /// The app's own level before Tinker's gain (0…1, peak since the last reading), metered only
    /// while the mixer demand is held and the tap's IO runs; 0 otherwise.
    public var peak: Float

    public var id: String { key }

    public init(key: String, name: String, ownerPID: Int32, pids: [Int32], isPlaying: Bool,
                tap: AudioTapStatus? = nil, peak: Float = 0) {
        self.key = key; self.name = name; self.ownerPID = ownerPID; self.pids = pids
        self.isPlaying = isPlaying; self.tap = tap; self.peak = peak
    }
}

/// What the per-app audio engine publishes to the main thread, only when something changed.
public struct AudioEngineSnapshot: Equatable {
    /// Sorted by name. While `isComplete`: every app that is playing, every app with a tap, and
    /// every running app with saved settings that control it (`needsTap`), tap or not (a route to
    /// the device it plays to anyway, or to one that is away, needs none). Otherwise only the apps
    /// with a tap (the engine follows nothing else while the mixer is closed), playing or not.
    public var groups: [AudioAppGroup]
    /// True while something holds the mixer demand, so `groups` lists every playing app.
    public var isComplete: Bool
    /// Output devices in HAL order, Tinker's own tap aggregates left out.
    public var outputDevices: [AudioOutputDevice]
    public var defaultOutputUID: String?
    /// The alert / sound-effects device ("Play sound effects through").
    public var defaultSystemOutputUID: String?

    public init(groups: [AudioAppGroup] = [], isComplete: Bool = false,
                outputDevices: [AudioOutputDevice] = [], defaultOutputUID: String? = nil,
                defaultSystemOutputUID: String? = nil) {
        self.groups = groups; self.isComplete = isComplete; self.outputDevices = outputDevices
        self.defaultOutputUID = defaultOutputUID; self.defaultSystemOutputUID = defaultSystemOutputUID
    }

    public static let empty = AudioEngineSnapshot()

    /// The playing apps as `AudioApp`s (owner pid, settings key, name), sorted by name: the
    /// mixer's rows before app groups.
    public var apps: [AudioApp] {
        groups.filter(\.isPlaying).map { AudioApp(pid: $0.ownerPID, bundleID: $0.key, name: $0.name) }
    }

    /// The group for a settings key.
    public func group(_ key: String) -> AudioAppGroup? { groups.first { $0.key == key } }
}

/// Which device a controlled app's audio should render to, kept pure so the fallback order is
/// testable. The engine feeds it from listener-maintained state.
public enum AudioTargetResolver {
    public enum Reason: Equatable {
        /// The saved route.
        case route
        /// No saved route (or it is gone): the device the app itself plays to.
        case app
        /// Neither: the system default output.
        case systemDefault
    }

    public struct Target: Equatable {
        public let uid: String
        public let reason: Reason
        public init(uid: String, reason: Reason) { self.uid = uid; self.reason = reason }
    }

    /// - `requested`: the saved route, nil for none.
    /// - `appDevices`: the output devices the app itself is using, in the HAL's order (for an
    ///   idle app: where it will play, as the engine predicts it).
    /// - `defaultUID`: the system default output.
    /// - `available`: output devices a listener says exist right now, Tinker's own tap
    ///   aggregates excluded. A route missing from it is gone, and only then does the audio fall
    ///   back: a device that is merely slow to answer is the engine's to retry, not a reason to
    ///   move the audio.
    ///
    /// An app with no route follows its *own* device rather than the default: an app that picked
    /// its output (Zoom, a browser's setSinkId) must not be moved by being turned down.
    public static func target(requested: String?, appDevices: [String], defaultUID: String?,
                              available: Set<String>) -> Target? {
        if let requested, available.contains(requested) { return Target(uid: requested, reason: .route) }
        if let own = appDevices.first(where: { available.contains($0) }) { return Target(uid: own, reason: .app) }
        if let defaultUID, available.contains(defaultUID) { return Target(uid: defaultUID, reason: .systemDefault) }
        return nil
    }
}
