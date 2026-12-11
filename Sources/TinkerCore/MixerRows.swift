import Foundation

/// One app in the mixer: an owning app (`AudioAppGroup.key`, its helpers folded in) and the levels
/// the user sees for it. A row can outlive the app's playing (see `MixerRows` for which apps get
/// one).
public struct MixerRow: Identifiable, Equatable {
    /// The settings key: the owning app's bundle ID (`AudioSettingsKeys`).
    public let key: String
    public var name: String
    /// The owning app's pid while the engine lists the app; nil otherwise (a pinned or recent app
    /// that is idle, or has quit). Only for its icon: the key says who it is.
    public var ownerPID: Int32?
    public var isPlaying: Bool
    public var volume: Float
    public var muted: Bool
    public var outputDeviceUID: String?
    public var isPinned: Bool
    public var isHidden: Bool
    /// On the skip list: never controlled. The row keeps its saved levels, shown disabled.
    public var isBypassed: Bool
    /// The app's tap as the engine last reported it; nil when it has none.
    public var tap: AudioTapStatus?

    public var id: String { key }

    public init(key: String, name: String, ownerPID: Int32? = nil, isPlaying: Bool = false,
                settings: AppAudioSettings = AppAudioSettings(), isPinned: Bool = false, isHidden: Bool = false,
                tap: AudioTapStatus? = nil) {
        self.key = key
        self.name = name
        self.ownerPID = ownerPID
        self.isPlaying = isPlaying
        volume = settings.volume
        muted = settings.muted
        outputDeviceUID = settings.outputDeviceUID
        self.isPinned = isPinned
        self.isHidden = isHidden
        isBypassed = settings.bypassed
        self.tap = tap
    }

    /// The row's values as saved settings.
    public var settings: AppAudioSettings {
        AppAudioSettings(volume: volume, muted: muted, outputDeviceUID: outputDeviceUID, bypassed: isBypassed)
    }
}

/// A setting the user just changed on a row, for the caller to persist and hand to the engine.
public enum MixerEdit: Equatable {
    case volume(Float)
    case muted(Bool)
    case route(String?)
    case pinned(Bool)
    case hidden(Bool)
    /// Onto the skip list (true) or off it.
    case bypassed(Bool)
}

/// What a row edit asks the caller to do: persist `edits` under `key`, then apply them.
public struct MixerChange: Equatable {
    public let key: String
    public let edits: [MixerEdit]

    public init(key: String, edits: [MixerEdit]) { self.key = key; self.edits = edits }

    /// Whether the engine has to re-read the app's settings: its levels, route or skip-list
    /// standing changed. Pinning and hiding are the mixer's own business.
    public var affectsEngine: Bool {
        edits.contains { edit in
            switch edit {
            case .pinned, .hidden: return false
            case .volume, .muted, .route, .bypassed: return true
            }
        }
    }

    /// Whether the app was muted or unmuted, which ends a timed mute on it (`TimedMutes`): the user
    /// has decided again.
    public var changesMute: Bool {
        edits.contains { edit in
            if case .muted = edit { return true }
            return false
        }
    }

    /// Whether the app went onto the skip list or off it, which Settings' Never Controlled list
    /// shows too.
    public var changesBypass: Bool {
        edits.contains { edit in
            if case .bypassed = edit { return true }
            return false
        }
    }

    /// Whether the app's route changed (or whether it counts: the skip list takes a route out of
    /// force or back), which may add or empty a device row.
    public var reroutes: Bool {
        edits.contains { edit in
            switch edit {
            case .route, .bypassed: return true
            case .volume, .muted, .pinned, .hidden: return false
            }
        }
    }
}

/// The user's lists, as the mixer applies them.
public struct MixerPrefs: Equatable {
    /// Always listed, playing or not.
    public var pinned: Set<String>
    /// Left out unless `showHidden`.
    public var hidden: Set<String>
    /// Never controlled.
    public var bypass: AudioBypassList
    /// List hidden apps too, so they can be unhidden.
    public var showHidden: Bool

    public init(pinned: Set<String> = [], hidden: Set<String> = [], bypass: AudioBypassList = AudioBypassList(),
                showHidden: Bool = false) {
        self.pinned = pinned; self.hidden = hidden; self.bypass = bypass; self.showHidden = showHidden
    }
}

/// The mixer's app rows, kept pure so the merge, stay and edit rules are testable without SwiftUI
/// or Core Audio. Every mutation reports whether it changed anything, so the view state publishes
/// only real changes: a published assignment redraws the whole mixer even when the value is equal.
///
/// **Which apps get a row.** Every app in the engine's snapshot (while the mixer is open: every
/// app playing, and every running app the user controls), plus every pinned app, plus every app
/// that played within the last minute (`recentWindow`, on the caller's clock), so pausing a song
/// doesn't pull its row from under the pointer. Hidden apps are left out and counted
/// (`hiddenCount`) unless `showHidden`. "Recent" is what the mixer saw: while it is closed the
/// engine follows only controlled apps, so an app that fell out of view then counts from that
/// moment.
///
/// **Sticky values.** A row already shown keeps its live values: the engine's snapshot says who
/// plays, never what the user set, and re-reading settings on every snapshot would fight a drag in
/// progress. A new row loads the saved settings; `reload` takes up a change made elsewhere.
///
/// **Order.** Pinned apps first, then by name, then key: stable from one snapshot to the next.
public struct MixerRows: Equatable {
    /// How long an app that stopped playing keeps its row.
    public static let recentWindow: TimeInterval = 60

    /// The rows on show, in order.
    public private(set) var rows: [MixerRow] = []
    /// Apps that have a row but are hidden and not shown: the count on "Show Hidden".
    public private(set) var hiddenCount = 0
    public private(set) var prefs: MixerPrefs

    /// Every app that earns a row, hidden or not, with its live values.
    private var entries: [String: MixerRow] = [:]
    /// All of `entries` in row order, hidden ones included.
    private var ordered: [MixerRow] = []
    /// When each app was last heard (sync clock), and who played at the last sync.
    private var lastPlayed: [String: TimeInterval] = [:]
    private var playing: Set<String> = []
    /// The keys in the latest snapshot.
    private var present: Set<String> = []

    public init(prefs: MixerPrefs = MixerPrefs()) { self.prefs = prefs }

    /// Every row's route that is in force, in row order, hidden rows included (a hidden app still
    /// plays where it is routed): the input to `AudioRouting.sliderDeviceUIDs`. A skipped app's
    /// saved route isn't in force.
    public var routes: [String?] { ordered.map { $0.isBypassed ? nil : $0.outputDeviceUID } }

    public func row(key: String) -> MixerRow? { entries[key] }

    /// Some app's tap was refused for want of the capture permission (the engine's own reading).
    public var anyPermissionDenied: Bool { entries.values.contains { $0.tap?.phase == .permissionDenied } }

    /// When the next row kept only because its app played recently runs out (sync clock), nil if
    /// none. The caller syncs again then, and only while the mixer is open.
    public var nextExpiry: TimeInterval? {
        entries.keys.filter { !present.contains($0) && !prefs.pinned.contains($0) }
            .compactMap { lastPlayed[$0] }.min().map { $0 + Self.recentWindow }
    }

    /// Syncs to the engine's snapshot at `now` (monotonic seconds) and returns whether the rows
    /// changed. `settings` loads a new row's saved settings; `name` names an app that isn't in the
    /// snapshot (a pinned app that isn't running).
    @discardableResult
    public mutating func sync(groups: [AudioAppGroup], now: TimeInterval, prefs: MixerPrefs,
                              settings: (String) -> AppAudioSettings, name: (String) -> String) -> Bool {
        self.prefs = prefs
        var byKey: [String: AudioAppGroup] = [:]
        for group in groups where byKey[group.key] == nil { byKey[group.key] = group }
        let nowPlaying = Set(groups.lazy.filter(\.isPlaying).map(\.key))
        // Playing now, or played until just now: heard as of this sync either way.
        for key in nowPlaying.union(playing) { lastPlayed[key] = now }
        playing = nowPlaying
        lastPlayed = lastPlayed.filter { now - $0.value < Self.recentWindow }
        present = Set(byKey.keys)

        var next: [String: MixerRow] = [:]
        for key in present.union(prefs.pinned).union(lastPlayed.keys) {
            let group = byKey[key]
            var row = entries[key]
                ?? MixerRow(key: key, name: group?.name ?? name(key), settings: settings(key))
            if let group { row.name = group.name }
            row.ownerPID = group?.ownerPID
            row.isPlaying = group?.isPlaying ?? false
            row.tap = group?.tap
            next[key] = row
        }
        entries = next
        return layout()
    }

    /// The lists changed (Settings' skip list, or a toggle of `showHidden`).
    @discardableResult
    public mutating func setPrefs(_ prefs: MixerPrefs) -> Bool {
        guard prefs != self.prefs else { return false }
        self.prefs = prefs
        return layout()
    }

    /// The app's saved settings changed elsewhere: take them up (its skip-list standing comes
    /// from `prefs`).
    @discardableResult
    public mutating func reload(key: String, settings: AppAudioSettings) -> Bool {
        guard var row = entries[key] else { return false }
        row.volume = settings.volume
        row.muted = settings.muted
        row.outputDeviceUID = settings.outputDeviceUID
        entries[key] = row
        return layout()
    }

    // MARK: Edits

    /// The volume slider moved to `volume` (clamped to 0…2). A muted app is unmuted by any level
    /// above zero: the row stops reading as muted, and the unmute is returned as an edit, because
    /// a row that only looked unmuted left the saved mute in place and the engine kept
    /// re-applying it (the app stayed silent under a slider that said otherwise). Nil when nothing
    /// changed (a drag straight up or past either end repeats the same value dozens of times a
    /// second), and for a skipped app, whose controls are disabled.
    public mutating func setVolume(_ volume: Float, key: String) -> MixerChange? {
        guard let row = entries[key], !row.isBypassed else { return nil }
        let volume = AppAudioSettings(volume: volume).clampedVolume
        var edits: [MixerEdit] = []
        if row.volume != volume { edits.append(.volume(volume)) }
        if row.muted, volume > 0 { edits.append(.muted(false)) }
        return apply(edits, to: key)
    }

    public mutating func toggleMute(key: String) -> MixerChange? {
        guard let row = entries[key], !row.isBypassed else { return nil }
        return apply([.muted(!row.muted)], to: key)
    }

    /// Mutes or unmutes (a timed mute from the row's menu). Nil when it already is.
    public mutating func setMuted(_ muted: Bool, key: String) -> MixerChange? {
        guard let row = entries[key], !row.isBypassed, row.muted != muted else { return nil }
        return apply([.muted(muted)], to: key)
    }

    public mutating func setRoute(_ uid: String?, key: String) -> MixerChange? {
        guard let row = entries[key], !row.isBypassed, row.outputDeviceUID != uid else { return nil }
        return apply([.route(uid)], to: key)
    }

    /// "Reset to Default": 100%, not muted, the app's own device. Nil when it is there already.
    public mutating func reset(key: String) -> MixerChange? {
        guard let row = entries[key] else { return nil }
        var edits: [MixerEdit] = []
        if row.volume != 1 { edits.append(.volume(1)) }
        if row.muted { edits.append(.muted(false)) }
        if row.outputDeviceUID != nil { edits.append(.route(nil)) }
        return apply(edits, to: key)
    }

    /// Pinning also unhides (as `AudioMixerModel.setPinned` does).
    public mutating func setPinned(_ on: Bool, key: String) -> MixerChange? {
        guard entries[key] != nil, prefs.pinned.contains(key) != on else { return nil }
        if on {
            prefs.pinned.insert(key)
            prefs.hidden.remove(key)
        } else {
            prefs.pinned.remove(key)
        }
        return apply([.pinned(on)], to: key)
    }

    /// Hiding also unpins (as `AudioMixerModel.setHidden` does).
    public mutating func setHidden(_ on: Bool, key: String) -> MixerChange? {
        guard entries[key] != nil, prefs.hidden.contains(key) != on else { return nil }
        if on {
            prefs.hidden.insert(key)
            prefs.pinned.remove(key)
        } else {
            prefs.hidden.remove(key)
        }
        return apply([.hidden(on)], to: key)
    }

    /// Onto the skip list ("Never Control") or off it.
    public mutating func setBypassed(_ on: Bool, key: String) -> MixerChange? {
        guard entries[key] != nil, prefs.bypass.contains(key) != on else { return nil }
        prefs.bypass.set(on, for: key)
        return apply([.bypassed(on)], to: key)
    }

    public mutating func setShowHidden(_ show: Bool) -> Bool {
        guard prefs.showHidden != show else { return false }
        prefs.showHidden = show
        return layout()
    }

    private mutating func apply(_ edits: [MixerEdit], to key: String) -> MixerChange? {
        guard !edits.isEmpty, var row = entries[key] else { return nil }
        for edit in edits {
            switch edit {
            case .volume(let v): row.volume = v
            case .muted(let m): row.muted = m
            case .route(let uid): row.outputDeviceUID = uid
            case .pinned, .hidden, .bypassed: break   // in `prefs`; `layout` applies them
            }
        }
        entries[key] = row
        layout()
        return MixerChange(key: key, edits: edits)
    }

    /// Drops rows nothing keeps any more (an app unpinned while idle), sets the flags from
    /// `prefs`, then lays out the shown rows in order.
    @discardableResult
    private mutating func layout() -> Bool {
        let bypassed = Set(prefs.bypass.keys.map { $0.lowercased() })
        var all: [MixerRow] = []
        for key in entries.keys {
            guard present.contains(key) || prefs.pinned.contains(key) || lastPlayed[key] != nil else {
                entries[key] = nil
                continue
            }
            guard var row = entries[key] else { continue }
            row.isPinned = prefs.pinned.contains(key)
            row.isHidden = prefs.hidden.contains(key)
            row.isBypassed = bypassed.contains(key.lowercased())
            entries[key] = row
            all.append(row)
        }
        all.sort { a, b in
            if a.isPinned != b.isPinned { return a.isPinned }
            switch a.name.localizedCaseInsensitiveCompare(b.name) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: return a.key < b.key
            }
        }
        ordered = all
        let shown = prefs.showHidden ? all : all.filter { !$0.isHidden }
        let hidden = all.count - shown.count
        guard shown != rows || hidden != hiddenCount else { return false }
        rows = shown
        hiddenCount = hidden
        return true
    }
}

extension AudioMixerModel {
    /// Persists a row change. The engine reads the saved settings when it applies them, so this
    /// must run before `applySettings`.
    public func apply(_ change: MixerChange) {
        for edit in change.edits {
            switch edit {
            case .volume(let v): setVolume(v, for: change.key)
            case .muted(let m): setMuted(m, for: change.key)
            case .route(let uid): setOutputDevice(uid, for: change.key)
            case .pinned(let on): setPinned(on, for: change.key)
            case .hidden(let on): setHidden(on, for: change.key)
            case .bypassed(let on): setBypassed(on, for: change.key)
            }
        }
    }

    /// The saved lists, as the mixer applies them.
    public func prefs(showHidden: Bool) -> MixerPrefs {
        MixerPrefs(pinned: pinned, hidden: hidden, bypass: bypassList, showHidden: showHidden)
    }
}

// MARK: - What a row says

/// The line under a row's controls, when there is something to say. Most rows say nothing.
public enum MixerRowStatus: Equatable {
    /// On the skip list.
    case notControlled
    /// The engine found the capture permission missing and built no tap.
    case permissionDenied
    case failed(AudioTapStatus.Failure?)
    /// A replacement tap (new route, new device, a rebuild) is coming up.
    case switching
    /// The last build failed; another try is due shortly.
    case retrying
    /// The saved route's device is away. The app plays on `fallback` meanwhile, or on its own
    /// device when that is nil (no tap: nothing else to change about it). The route stays saved
    /// and comes back with the device.
    case disconnected(device: String, fallback: String?)

    /// `connected`: the output devices present now. `names`: every output's name seen since
    /// launch, so a device that went away still has one.
    public static func of(_ row: MixerRow, connected: Set<String>, names: [String: String]) -> MixerRowStatus? {
        if row.isBypassed { return .notControlled }
        switch row.tap?.phase {
        case .permissionDenied?: return .permissionDenied
        case .failed?: return .failed(row.tap?.failure)
        case .switching?: return .switching
        case .retrying?: return .retrying
        case .live?, nil: break
        }
        if let route = row.outputDeviceUID, !connected.contains(route) {
            let fallback = row.tap?.outputUID.flatMap { $0 == route ? nil : (names[$0] ?? "another device") }
            return .disconnected(device: names[route] ?? "Its saved device", fallback: fallback)
        }
        return nil
    }

    public var text: String {
        switch self {
        case .notControlled:
            return "Not controlled"
        case .permissionDenied:
            return "Not controlled: System Audio Recording is off"
        case .failed(.stalled?):
            return "Couldn't keep control (its audio kept stalling). Playing untouched."
        case .failed(.setup(let status?)?):
            return "Couldn't take control (error \(AudioCaptureNotice.statusText(status))). Playing untouched."
        case .failed:
            return "Couldn't take control. Playing untouched."
        case .switching:
            return "Switching output…"
        case .retrying:
            return "Couldn't take control yet. Retrying…"
        case .disconnected(let device, let fallback):
            return "\(device) is disconnected. Playing on \(fallback ?? "its own device") meanwhile."
        }
    }

    /// Something the user may want to act on (marked with a warning symbol), rather than a state.
    public var isProblem: Bool {
        switch self {
        case .permissionDenied, .failed, .disconnected: return true
        case .notControlled, .switching, .retrying: return false
        }
    }
}

extension AudioCaptureNotice {
    /// The mixer's one banner: the permission lookup's notice, or `.denied` as soon as any app's
    /// tap reports it (the engine asked TCC itself before building).
    public static func banner(capture: AudioCaptureNotice?, anyTapDenied: Bool) -> AudioCaptureNotice? {
        anyTapDenied ? .denied : capture
    }
}

// MARK: - Levels and the volume bar

/// The row's level meter.
///
/// The engine meters an app's own level, before Tinker's gain (`AudioAppGroup.peak`), and only
/// for an app with a tap (an uncontrolled app has nothing to meter). The meter shows what comes
/// out after the gain: × the row's volume, nothing while muted, a boost held at the limiter's
/// ceiling. So it answers "what am I hearing from this app", moves with the slider, and reads
/// empty for a muted app, whose mute button already says why. On a -60…0 dBFS scale, where a
/// linear one would leave quiet speech as a sliver.
public enum MixerMeter {
    public static let floorDB: Float = -60

    /// 0…1 along the meter.
    public static func level(peak: Float, volume: Float, muted: Bool) -> Float {
        guard !muted, peak > 0, volume > 0, peak.isFinite else { return 0 }
        var out = peak * volume
        if volume > 1 { out = min(out, Limiter.ceiling) }
        let db = 20 * log10(out)
        return min(1, max(0, (db - floorDB) / -floorDB))
    }
}

/// A volume bar's geometry: where each level sits along it, and the 100% detent.
public struct VolumeScale: Equatable {
    public let maxVolume: Float
    /// Where 100% sits along the bar, 0…1.
    public let unityPosition: Double

    public init(maxVolume: Float, unityPosition: Double) {
        self.maxVolume = max(1, maxVolume)
        self.unityPosition = maxVolume > 1 ? min(1, max(0.01, unityPosition)) : 1
    }

    /// An app's bar: 0…200%, with 100% three quarters along, so everyday levels keep most of the
    /// bar and the boost is the last quarter.
    public static let app = VolumeScale(maxVolume: 2, unityPosition: 0.75)
    /// A device's bar: 0…100%, end to end.
    public static let device = VolumeScale(maxVolume: 1, unityPosition: 1)

    /// Points either side of the 100% mark that land exactly on 100%.
    public static let detentWidth: Double = 5
    /// Accessibility steps per 100%: 5% each.
    static let stepsPerUnit: Float = 20

    public var hasDetent: Bool { maxVolume > 1 }

    /// The level at `position` (0…1, clamped) along the bar.
    public func volume(at position: Double) -> Float {
        let p = min(1, max(0, position))
        if p <= unityPosition { return Float(p / unityPosition) }
        return 1 + Float((p - unityPosition) / (1 - unityPosition)) * (maxVolume - 1)
    }

    /// Where `volume` sits along the bar, 0…1.
    public func position(of volume: Float) -> Double {
        let v = min(maxVolume, max(0, volume.isNaN ? 1 : volume))
        if v <= 1 { return Double(v) * unityPosition }
        return unityPosition + Double((v - 1) / (maxVolume - 1)) * (1 - unityPosition)
    }

    /// The level for a pointer `x` points along a bar `width` points wide. Within `detentWidth`
    /// of the 100% mark it is exactly 100%, so unity is easy to hit and hard to nudge off.
    /// Nil for a bar with no width yet: there is no position to read, and guessing 100% there
    /// would write full volume to a device's speakers.
    public func volume(atX x: Double, width: Double) -> Float? {
        guard width > 0, x.isFinite else { return nil }
        if hasDetent, abs(x - unityPosition * width) <= Self.detentWidth { return 1 }
        return volume(at: x / width)
    }

    /// Moving from `old` to `new` lands on 100% or jumps across it: the moment for a haptic tick.
    /// Leaving 100% is not.
    public static func crossesUnity(from old: Float, to new: Float) -> Bool {
        guard old != new, old != 1 else { return false }
        return new == 1 || (old < 1) != (new < 1)
    }

    /// One accessibility step up or down: to the next 5% mark, so a step never skips 100%.
    public func stepped(_ volume: Float, up: Bool) -> Float {
        stepped(volume, up: up, stepsPerUnit: Self.stepsPerUnit)
    }

    /// One step up or down to the next of `stepsPerUnit` marks per 100% (10: the 10% marks), within
    /// the bar. A level between marks goes to the next mark, so a step never skips 100%.
    public func stepped(_ volume: Float, up: Bool, stepsPerUnit: Float) -> Float {
        let marks = volume * stepsPerUnit
        let mark = up ? (marks + 0.001).rounded(.down) + 1 : (marks - 0.001).rounded(.up) - 1
        return min(maxVolume, max(0, mark / stepsPerUnit))
    }

    /// The label's number: 0…200.
    public static func percent(_ volume: Float) -> Int { Int((max(0, volume) * 100).rounded()) }
}

// MARK: - Device rows

/// A hardware output level as the HAL reports it.
public struct DeviceLevel: Equatable {
    public var volume: Float
    public var muted: Bool
    public init(volume: Float, muted: Bool) { self.volume = volume; self.muted = muted }
}

/// An output device some app is routed to that isn't the system default — the ones macOS gives
/// the user no way to turn up (Spec 9 §3).
public struct MixerDeviceRow: Identifiable, Equatable {
    public let uid: String
    public let name: String
    public var volume: Float
    /// The device's own mute. Always false for a software row: Tinker's gain has no mute.
    public var muted: Bool
    /// False: the device has no settable volume and the slider is Tinker's software gain.
    public var isHardware: Bool
    public var id: String { uid }

    public init(uid: String, name: String, volume: Float, muted: Bool = false, isHardware: Bool) {
        self.uid = uid; self.name = name; self.volume = volume; self.muted = muted; self.isHardware = isHardware
    }
}

/// What a device-slider move asks the caller to write.
public struct DeviceVolumeChange: Equatable {
    public let uid: String
    public let volume: Float
    /// Clear the device's own mute too: same rule as an app row.
    public let unmute: Bool
    public let isHardware: Bool
}

extension MixerRows {
    /// Device rows for `sliderUIDs` (already filtered by `AudioRouting.sliderDeviceUIDs`). A
    /// device with a hardware level shows it; the rest show Tinker's saved software gain.
    ///
    /// `held` rows keep their level: a device that quantises the scalar we just wrote reads back a
    /// slightly different value, and adopting it mid-drag snaps the bar under the pointer. The
    /// list and names still update while held.
    public static func deviceRows(sliderUIDs: [String],
                                  names: [String: String],
                                  hardware: [String: DeviceLevel],
                                  softwareGain: (String) -> Float,
                                  held: [MixerDeviceRow] = []) -> [MixerDeviceRow] {
        var holding: [String: MixerDeviceRow] = [:]
        for row in held where holding[row.uid] == nil { holding[row.uid] = row }
        return sliderUIDs.map { uid in
            let name = names[uid] ?? uid
            if let row = holding[uid] {
                return MixerDeviceRow(uid: uid, name: name, volume: row.volume,
                                      muted: row.muted, isHardware: row.isHardware)
            }
            if let level = hardware[uid] {
                return MixerDeviceRow(uid: uid, name: name, volume: level.volume,
                                      muted: level.muted, isHardware: true)
            }
            return MixerDeviceRow(uid: uid, name: name, volume: softwareGain(uid), isHardware: false)
        }
    }

    /// A device slider moved. Nil when nothing changed. Moving a hardware-muted device above zero
    /// unmutes it, as dragging the system's own volume slider does.
    public static func setDeviceVolume(_ volume: Float, uid: String,
                                       in devices: inout [MixerDeviceRow]) -> DeviceVolumeChange? {
        guard let index = devices.firstIndex(where: { $0.uid == uid }) else { return nil }
        let row = devices[index]
        let unmute = row.muted && volume > 0
        guard row.volume != volume || unmute else { return nil }
        devices[index].volume = volume
        if unmute { devices[index].muted = false }
        return DeviceVolumeChange(uid: uid, volume: volume, unmute: unmute, isHardware: row.isHardware)
    }
}
