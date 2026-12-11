import Foundation

// The Sound Devices toy's decisions, free of Core Audio so the tests can drive them: which output
// the shortcut switches to, when to put the preferred microphone back, when a disconnect should
// quieten the built-in speakers (and when to put them back), and what muting every microphone
// must put back. The app layer
// (Sources/TinkerApp/SoundDevices) reads the HAL, feeds these, and performs what they return.

// MARK: - Devices

/// A Core Audio device as Sound Devices sees it. The app layer builds one per device it lists,
/// leaving out Tinker's own private aggregates (tap and visualizer), which come and go with every
/// tap build and are never a choice.
public struct SoundDevice: Hashable, Sendable {
    /// How the device connects (`kAudioDevicePropertyTransportType`).
    public enum Transport: Hashable, Sendable {
        case builtIn, usb, bluetooth, hdmi, displayPort, airPlay, thunderbolt, pci, fireWire, avb
        case aggregate, virtual, continuityCamera, remote, unknown

        /// From the transport type's four-char code.
        public init(code: UInt32) {
            switch code {
            case Self.fourCC("bltn"): self = .builtIn
            case Self.fourCC("usb "): self = .usb
            case Self.fourCC("blue"), Self.fourCC("blea"): self = .bluetooth
            case Self.fourCC("hdmi"): self = .hdmi
            case Self.fourCC("dprt"): self = .displayPort
            case Self.fourCC("airp"): self = .airPlay
            case Self.fourCC("thun"): self = .thunderbolt
            case Self.fourCC("pci "): self = .pci
            case Self.fourCC("1394"): self = .fireWire
            case Self.fourCC("eavb"): self = .avb
            case Self.fourCC("grup"), Self.fourCC("fgrp"): self = .aggregate
            case Self.fourCC("virt"): self = .virtual
            case Self.fourCC("ccwd"), Self.fourCC("ccwl"): self = .continuityCamera
            case Self.fourCC("rscr"), Self.fourCC("rstr"): self = .remote
            default: self = .unknown
            }
        }

        static func fourCC(_ text: String) -> UInt32 {
            text.utf8.reduce(0) { $0 << 8 | UInt32($1) }
        }
    }

    public let uid: String
    public let name: String
    public let transport: Transport
    /// Has input channels and may be the default input.
    public let isInput: Bool
    /// Has output channels and may be the default output.
    public let isOutput: Bool
    /// May be the alert (sound effects) device.
    public let canPlayAlerts: Bool

    public init(uid: String, name: String, transport: Transport, isInput: Bool, isOutput: Bool,
                canPlayAlerts: Bool = false) {
        self.uid = uid; self.name = name; self.transport = transport
        self.isInput = isInput; self.isOutput = isOutput; self.canPlayAlerts = canPlayAlerts
    }

    /// The SF Symbol the HUD and menu show for it as an output (or, with `asInput`, a microphone).
    /// Headphones are recognised by name, since Bluetooth says nothing about the device's shape.
    public func symbolName(asInput: Bool = false) -> String {
        if asInput { return "mic.fill" }
        let lower = name.lowercased()
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods pro") { return "airpodspro" }
        if lower.contains("airpods") { return "airpods" }
        if lower.contains("beats") { return "beats.headphones" }
        if lower.contains("headphone") || lower.contains("headset") || lower.contains("buds") { return "headphones" }
        switch transport {
        case .builtIn: return "laptopcomputer"
        case .hdmi, .displayPort: return "display"
        case .airPlay: return "airplayaudio"
        case .bluetooth: return "hifispeaker.fill"
        case .virtual, .remote: return "waveform"
        default: return "speaker.wave.2.fill"
        }
    }
}

/// A device remembered in settings: its UID plus the name it had, so a list can still show it
/// while it is disconnected.
public struct SoundDeviceRef: Codable, Hashable, Sendable {
    public let uid: String
    public var name: String

    public init(uid: String, name: String) { self.uid = uid; self.name = name }
    public init(_ device: SoundDevice) { self.init(uid: device.uid, name: device.name) }
}

// MARK: - Settings

/// What the headphone-unplug guard does to the built-in speakers.
public enum UnplugGuardMode: String, CaseIterable, Sendable {
    /// Turn them down to `SoundDevicesSettings.guardLevel` (never up).
    case lower
    case mute
    case off
}

/// Everything the Sound Devices page edits. Shortcuts are not here: `ToyManager` keeps those.
public struct SoundDevicesSettings: Equatable, Sendable {
    public static let defaultGuardLevel: Double = 0.25

    /// The outputs the switch shortcut steps through, in order. nil: every connected output except
    /// aggregates and virtual devices, in the order Core Audio lists them.
    public var cycle: [SoundDeviceRef]?
    /// Also move the alert (sound effects) device to the new output.
    public var cycleMovesAlerts: Bool
    /// Microphones to keep as the default input, best first. Empty: the input is left alone.
    public var preferredInputs: [SoundDeviceRef]
    public var guardMode: UnplugGuardMode
    /// 0…1, the level `UnplugGuardMode.lower` turns the speakers down to.
    public var guardLevel: Double {
        didSet { guardLevel = Self.clampLevel(guardLevel) }
    }

    public init(cycle: [SoundDeviceRef]? = nil, cycleMovesAlerts: Bool = false,
                preferredInputs: [SoundDeviceRef] = [], guardMode: UnplugGuardMode = .lower,
                guardLevel: Double = SoundDevicesSettings.defaultGuardLevel) {
        self.cycle = cycle
        self.cycleMovesAlerts = cycleMovesAlerts
        self.preferredInputs = preferredInputs
        self.guardMode = guardMode
        self.guardLevel = Self.clampLevel(guardLevel)
    }

    static func clampLevel(_ level: Double) -> Double {
        level.isFinite ? min(1, max(0, level)) : defaultGuardLevel
    }
}

/// Persists `SoundDevicesSettings` and the microphone-mute bookkeeping through `KeyValueStore`.
/// Lists are JSON strings; a value that doesn't decode (hand-edited defaults) reads as the
/// default.
public final class SoundDevicesSettingsStore {
    public static let cycleKey = "sound-devices.cycle"
    public static let cycleMovesAlertsKey = "sound-devices.cycleMovesAlerts"
    public static let preferredInputsKey = "sound-devices.preferredInputs"
    public static let guardModeKey = "sound-devices.unplugGuard"
    public static let guardLevelKey = "sound-devices.unplugGuardLevel"
    public static let micMuteKey = "sound-devices.micMute"

    private let store: KeyValueStore

    public init(store: KeyValueStore) { self.store = store }

    public func load() -> SoundDevicesSettings {
        SoundDevicesSettings(
            cycle: decode([SoundDeviceRef].self, Self.cycleKey),
            cycleMovesAlerts: store.bool(forKey: Self.cycleMovesAlertsKey) ?? false,
            preferredInputs: decode([SoundDeviceRef].self, Self.preferredInputsKey) ?? [],
            guardMode: store.string(forKey: Self.guardModeKey).flatMap(UnplugGuardMode.init) ?? .lower,
            guardLevel: store.float(forKey: Self.guardLevelKey).map(Double.init) ?? SoundDevicesSettings.defaultGuardLevel)
    }

    public func save(_ settings: SoundDevicesSettings) {
        store.setString(settings.cycle.flatMap(encode), forKey: Self.cycleKey)
        store.setBool(settings.cycleMovesAlerts, forKey: Self.cycleMovesAlertsKey)
        store.setString(settings.preferredInputs.isEmpty ? nil : encode(settings.preferredInputs),
                        forKey: Self.preferredInputsKey)
        store.setString(settings.guardMode.rawValue, forKey: Self.guardModeKey)
        store.setFloat(Float(settings.guardLevel), forKey: Self.guardLevelKey)
    }

    public func loadMicMute() -> MicMuteBook { decode(MicMuteBook.self, Self.micMuteKey) ?? MicMuteBook() }

    /// An idle book (not muted, nothing owed) removes the key.
    public func saveMicMute(_ book: MicMuteBook) {
        store.setString(book.isIdle ? nil : encode(book), forKey: Self.micMuteKey)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        guard let text = store.string(forKey: key), let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func encode<T: Encodable>(_ value: T) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - Output switching

/// The switch-output shortcut: which outputs it steps through, and where it goes next.
public enum OutputCycle {
    /// What one press does.
    public enum Step: Equatable, Sendable {
        case switchTo(SoundDevice)
        /// The current output is the only one in the cycle.
        case onlyOne(SoundDevice)
        /// Nothing in the cycle is connected.
        case noOutputs
    }

    /// In the default cycle: a real output. Aggregates (multi-output devices, and any aggregate
    /// Tinker's own taps build) and virtual devices (loopback drivers) join only when chosen.
    public static func isDefaultMember(_ device: SoundDevice) -> Bool {
        device.isOutput && device.transport != .aggregate && device.transport != .virtual
            && !AudioRouting.isTapAggregate(uid: device.uid)
    }

    /// The connected outputs the shortcut steps through, in order: the chosen ones in the chosen
    /// order, or with no choice, every default member in `devices`' (Core Audio's) order.
    public static func members(of devices: [SoundDevice], chosen: [SoundDeviceRef]?) -> [SoundDevice] {
        guard let chosen else { return devices.filter(isDefaultMember) }
        var seen = Set<String>()
        return chosen.compactMap { ref in
            guard seen.insert(ref.uid).inserted else { return nil }
            return devices.first { $0.uid == ref.uid && $0.isOutput && !AudioRouting.isTapAggregate(uid: $0.uid) }
        }
    }

    /// The output after `current`, wrapping around. From an output outside the cycle, the first.
    public static func step(from current: String?, members: [SoundDevice]) -> Step {
        guard let first = members.first else { return .noOutputs }
        guard let current, let index = members.firstIndex(where: { $0.uid == current }) else {
            return .switchTo(first)
        }
        let next = members[(index + 1) % members.count]
        return next.uid == current ? .onlyOne(next) : .switchTo(next)
    }

    /// Where the alert device should go after switching to `output`, if anywhere. Only with the
    /// setting on, only to a device that can play alerts, and only when it isn't there already:
    /// with Sound settings' "Selected sound output device" macOS moves it by itself, and writing it
    /// anyway would pin it to one device.
    public static func alertTarget(movesAlerts: Bool, output: SoundDevice, currentAlert: String?) -> String? {
        guard movesAlerts, output.canPlayAlerts, currentAlert != output.uid else { return nil }
        return output.uid
    }
}

// MARK: - Preferred microphone

/// Keeps the default input on the best connected preferred microphone when macOS moves it, without
/// fighting the user. The classic case: AirPods connect, macOS makes their microphone the default
/// input, and the moment anything records they drop from A2DP to the call profile (HFP), so music
/// sounds like a phone call. The keeper puts the preferred microphone back.
///
/// **The rule.** Evaluate after each device or default-input change (the app waits
/// `settleDelay` for a burst to finish, then calls `evaluate` with what it reads):
/// 1. A default-input change is **automatic** when a microphone connected or disconnected within
///    `correlationWindow` (1.5 s) of it: macOS reacting to hardware. Any other change (Sound
///    settings, Control Center, an app setting the input) is **the user's choice**.
/// 2. The user's choice stands: the keeper never undoes it. It stands until its microphone
///    disconnects or a preferred microphone connects. There is no time limit, so "made in the last
///    N seconds" is "made since the hardware last changed".
/// 3. Otherwise, when a preferred microphone is connected and the default input isn't the best
///    connected one (first in the list), switch to it.
/// 4. At first look (the toy starting, or Tinker relaunching mid-call) the current input is
///    treated as the user's choice. Editing the preferred list applies it at once.
/// 5. Loop guard: after `fightLimit` switches within `fightWindow`, something keeps moving it
///    back; stay out for `backoff`.
/// Tinker's own switches (`didSwitch`) and menu picks (`userChose`) update the baseline, so their
/// echo from the HAL is not mistaken for anything.
public struct PreferredInputKeeper: Sendable {
    public static let settleDelay: TimeInterval = 0.25
    public static let correlationWindow: TimeInterval = 1.5
    public static let fightLimit = 3
    public static let fightWindow: TimeInterval = 30
    public static let backoff: TimeInterval = 300

    public enum Decision: Equatable, Sendable {
        case switchTo(String)
        case stay(Reason)
    }

    public enum Reason: Equatable, Sendable {
        case firstLook, noDefault, noPreferredPresent, alreadyPreferred, userChoice, nothingChanged, backingOff
    }

    private var lastInputs: Set<String>?
    private var lastDefault: String?
    private var lastInputChangeAt: TimeInterval?
    /// The input the user picked themselves, while that choice stands.
    public private(set) var userChoice: String?
    private var switchTimes: [TimeInterval] = []
    private var backoffUntil: TimeInterval?
    private var applyNow = false

    public init() {}

    /// The preferred list was edited: apply it at the next evaluation, whatever was chosen before.
    public mutating func preferencesChanged() {
        applyNow = true
        userChoice = nil
        backoffUntil = nil
        switchTimes = []
    }

    /// The user picked `uid` through Tinker (the menu): a standing choice.
    public mutating func userChose(_ uid: String) {
        userChoice = uid
        lastDefault = uid
    }

    /// Tinker switched the default input to `uid`.
    public mutating func didSwitch(to uid: String, at now: TimeInterval) {
        lastDefault = uid
        switchTimes.append(now)
    }

    /// `inputs`: the UIDs of every connected microphone. `current`: the default input's UID.
    public mutating func evaluate(now: TimeInterval, preferred: [String], inputs: Set<String>,
                                  current: String?) -> Decision {
        let previousInputs = lastInputs
        let firstLook = previousInputs == nil
        let arrived = previousInputs.map { inputs.subtracting($0) } ?? []
        let departed = previousInputs.map { $0.subtracting(inputs) } ?? []
        let inputsChanged = !arrived.isEmpty || !departed.isEmpty
        if inputsChanged { lastInputChangeAt = now }
        let defaultChanged = !firstLook && current != nil && current != lastDefault
        lastInputs = inputs
        if let current { lastDefault = current }
        let forced = applyNow
        applyNow = false
        switchTimes.removeAll { now - $0 > Self.fightWindow }

        let best = preferred.first(where: inputs.contains)

        if firstLook && !forced {
            if let current, current != best { userChoice = current }
            return .stay(.firstLook)
        }
        if forced {
            userChoice = nil
        } else if defaultChanged {
            let automatic = lastInputChangeAt.map { now - $0 <= Self.correlationWindow } ?? false
            userChoice = automatic ? nil : current
        } else if let choice = userChoice,
                  departed.contains(choice) || !arrived.isDisjoint(with: preferred) {
            userChoice = nil
        }

        guard let current else { return .stay(.noDefault) }
        guard let best else { return .stay(.noPreferredPresent) }
        guard current != best else { return .stay(.alreadyPreferred) }
        if userChoice == current { return .stay(.userChoice) }
        guard forced || defaultChanged || inputsChanged else { return .stay(.nothingChanged) }
        if let until = backoffUntil, now < until { return .stay(.backingOff) }
        if switchTimes.count >= Self.fightLimit {
            backoffUntil = now + Self.backoff
            return .stay(.backingOff)
        }
        return .switchTo(best)
    }
}

// MARK: - Headphone-unplug guard

/// Notices the default output falling back to the built-in speakers *because* the device it was on
/// disappeared (headphones unplugged, a Bluetooth speaker switched off or out of range), so the
/// speakers can be turned down before whatever was playing blares out of them, and turned back up
/// once that device is the output again.
///
/// It fires only when the previous default output leaves the device list within `removalWindow`
/// (1 s) of the change, in either order: the HAL may post the removal first or the new default
/// first (a Bluetooth device can linger in the list for a moment after macOS has moved off it).
/// Switching to the speakers yourself, from Sound settings, Control Center or Tinker's own
/// shortcut, leaves the previous device connected, so it never fires; only switching off the
/// device you just left, within that second, would look like a disconnect, and that errs toward
/// quieter. Limits: only a fallback to a built-in device counts, and a Mac whose headphone jack is
/// a data source of the built-in device (no separate "External Headphones" device) is not
/// covered, since no device leaves the list there.
///
/// **Routed apps.** An app Per-App Audio routes to a device that disappears falls back to the
/// default output without the default changing, so `observe` sees nothing. `observeRoutes` covers
/// it: told which devices apps are routed to (`RoutedOutput`, published by Per-App Audio through a
/// small shared board, so the two toys never hold each other), it treats a routed device leaving
/// while the default output is built-in speakers as a fallback onto those speakers.
///
/// **Putting it back.** One rule for both kinds: the guard raises the speakers only while they
/// are *not* the default output, and only once everything they stood in for is back. For a lost
/// default output those are the same moment (it is the default again, so the speakers are not).
/// For a lost route they are not: the route can be served again while the speakers are still the
/// default output and something else is playing through them, and raising them then would be the
/// very jump in loudness the guard exists to prevent. So a route served again only clears what
/// the speakers are waiting for; they go back up when the default output next moves off them, in
/// silence, and until then they stay where the guard put them (the user can always turn them up).
/// "Served" is not "listed again": the app is still on the speakers until Per-App Audio has
/// rebuilt its tap, perhaps a second later. A route whose device leaves and returns inside
/// Per-App Audio's coalescing window can look served a moment early (the board still describes
/// the tap from before); the same rule makes that harmless, because nothing is raised while the
/// speakers are the output.
///
/// `restore` then puts back the level from before if the speakers still sit where the guard left
/// them. A level the user set since stands. The record lives in memory only: a Tinker that stops
/// in between leaves the speakers where the guard put them.
public struct UnplugGuard: Sendable {
    public static let removalWindow: TimeInterval = 1
    /// How far a read-back level may sit from the one the guard wrote and still count as untouched
    /// (a device quantises levels).
    static let levelTolerance = 0.02

    public struct Fallback: Equatable, Sendable {
        /// The output that disappeared.
        public let lost: SoundDevice
        /// The built-in output macOS fell back to.
        public let speakers: SoundDevice
        /// Empty for a lost default output. For a lost per-app route, the `RoutedOutput.token`s
        /// of the routes that fell back: they, not the device's return, put the speakers back.
        public let routes: Set<String>

        public init(lost: SoundDevice, speakers: SoundDevice, routes: Set<String> = []) {
            self.lost = lost; self.speakers = speakers; self.routes = routes
        }
    }

    /// An app Per-App Audio routes to an output device, as the speaker guard needs to know it.
    public struct RoutedOutput: Hashable, Sendable {
        /// The app (its settings key).
        public let appKey: String
        /// The output device its audio is routed to.
        public let deviceUID: String
        /// Its audio is landing on that device now (its tap renders there), as opposed to having
        /// fallen back to another device because this one is away.
        public let serving: Bool

        public init(appKey: String, deviceUID: String, serving: Bool) {
            self.appKey = appKey; self.deviceUID = deviceUID; self.serving = serving
        }

        /// What `Fallback.routes` and `Quietened.routes` hold for this route.
        public var token: String { "\(appKey)\n\(deviceUID)" }
    }

    public enum Action: Equatable, Sendable {
        case none
        case lower(to: Double)
        case mute
    }

    /// What one refresh means for the speakers.
    public enum Event: Equatable, Sendable {
        /// The default output fell back to built-in speakers because its device left.
        case fallback(Fallback)
        /// Everything the speakers were quietened for is back and they are not the default output
        /// (a lost default output is the default again; every lost route is served again and the
        /// default has moved off the speakers).
        case returned(Quietened)
    }

    /// What the guard did to the built-in speakers, kept until an output it did it for is back.
    public struct Quietened: Equatable, Sendable {
        /// The speakers' UID.
        public let speakers: String
        /// The default outputs whose return as the default puts the speakers back.
        public let lost: Set<String>
        /// The routed apps (`RoutedOutput.token`) that fell back onto the speakers and are not yet
        /// served by their device again. With this and `lost` both empty the speakers are only
        /// waiting to stop being the default output.
        public let routes: Set<String>
        /// `.lower` or `.mute`.
        public let action: Action
        /// The level before a `.lower`.
        public let levelBefore: Double?

        public init(speakers: String, lost: Set<String>, routes: Set<String> = [], action: Action,
                    levelBefore: Double?) {
            self.speakers = speakers; self.lost = lost; self.routes = routes
            self.action = action; self.levelBefore = levelBefore
        }

        /// Nothing the speakers stood in for is still away; only their being the default output
        /// keeps them down.
        var isOnlyWaitingForTheDefaultToMove: Bool { lost.isEmpty && routes.isEmpty }
    }

    /// How to put the speakers back.
    public enum Restore: Equatable, Sendable {
        case none
        case volume(Double)
        case unmute
    }

    private struct Pending: Sendable {
        let lost: SoundDevice
        let speakers: SoundDevice
        let at: TimeInterval
    }

    private var lastDefault: SoundDevice?
    /// Every output seen, by UID, so a device that left can still be named.
    private var seen: [String: SoundDevice] = [:]
    private var removedAt: [String: TimeInterval] = [:]
    /// The default moved to built-in speakers while the output it left was still listed: a
    /// fallback if that output leaves within the window.
    private var pending: Pending?
    public private(set) var quietened: Quietened?

    public init() {}

    /// Feed every refresh: the connected outputs, the UIDs that left since the last refresh, and
    /// the default output's UID (nil while unknown, which keeps the last one).
    public mutating func observe(now: TimeInterval, outputs: [SoundDevice], departed: Set<String>,
                                 defaultOutput: String?) -> Event? {
        for device in outputs { seen[device.uid] = device }
        for uid in departed { removedAt[uid] = now }
        removedAt = removedAt.filter { now - $0.value <= Self.removalWindow }
        if let pending, now - pending.at > Self.removalWindow { self.pending = nil }
        guard let uid = defaultOutput, let current = outputs.first(where: { $0.uid == uid }) else { return nil }
        let previous = lastDefault
        lastDefault = current
        guard let previous, previous.uid != current.uid else {
            // The default stayed: a fallback seen default-first is complete once its output left.
            guard let pending, pending.speakers.uid == current.uid,
                  let removed = removedAt[pending.lost.uid], removed >= pending.at else { return nil }
            self.pending = nil
            return .fallback(Fallback(lost: pending.lost, speakers: pending.speakers))
        }
        pending = nil
        if let quietened, quietened.lost.contains(current.uid) {
            guard quietened.routes.isEmpty else {
                // The speakers are no longer the default, but an app routed to a device that is
                // still away is playing on them: they wait for that route.
                self.quietened = Quietened(speakers: quietened.speakers, lost: [], routes: quietened.routes,
                                           action: quietened.action, levelBefore: quietened.levelBefore)
                return nil
            }
            self.quietened = nil
            return .returned(quietened)
        }
        guard current.transport == .builtIn else { return nil }
        if outputs.contains(where: { $0.uid == previous.uid }) {
            pending = Pending(lost: previous, speakers: current, at: now)
            return nil
        }
        guard removedAt[previous.uid] != nil else { return nil }
        return .fallback(Fallback(lost: previous, speakers: current))
    }

    /// Feed every refresh, after `observe`, with the routes apps have to output devices (only
    /// routed apps are listed).
    ///
    /// - A routed device that left while the default output is built-in speakers: the apps routed
    ///   to it now play on those speakers, so this is a `.fallback` for them. (A routed device that
    ///   leaves while the default is something else, say AirPods, leaves the speakers alone: the
    ///   audio lands on the AirPods.)
    /// - A route that was quietened for and is serving again stops being waited for. A route that
    ///   is simply gone from the list (the app quit, or the route was changed) is not served, so it
    ///   keeps the speakers down: that errs toward quieter, and a level the user sets stands.
    /// - With no route and no lost default output left to wait for, the speakers are `.returned`
    ///   as soon as the default output is known and is not them. While they are still the default
    ///   they stay down (see "Putting it back" above): other audio may be playing through them.
    public mutating func observeRoutes(outputs: [SoundDevice], departed: Set<String>, defaultOutput: String?,
                                       routes: [RoutedOutput]) -> Event? {
        for device in outputs { seen[device.uid] = device }
        if let quietened, !quietened.routes.isEmpty {
            // Served means the board says so and the device is listed: right after a departure the
            // board still describes the tap that was on it, for a moment.
            let listed = Set(outputs.map(\.uid))
            let serving = Set(routes.filter { $0.serving && listed.contains($0.deviceUID) }.map(\.token))
            let outstanding = quietened.routes.subtracting(serving)
            if outstanding != quietened.routes {
                self.quietened = Quietened(speakers: quietened.speakers, lost: quietened.lost, routes: outstanding,
                                           action: quietened.action, levelBefore: quietened.levelBefore)
            }
        }
        if let quietened, quietened.isOnlyWaitingForTheDefaultToMove,
           let uid = defaultOutput, uid != quietened.speakers {
            self.quietened = nil
            return .returned(quietened)
        }
        guard !departed.isEmpty,
              let uid = defaultOutput, let speakers = outputs.first(where: { $0.uid == uid }),
              speakers.transport == .builtIn else { return nil }
        let gone = routes.filter { departed.contains($0.deviceUID) && $0.deviceUID != uid }
        guard let first = gone.first, let lost = seen[first.deviceUID] else { return nil }
        return .fallback(Fallback(lost: lost, speakers: speakers, routes: Set(gone.map(\.token))))
    }

    /// What the engine did about `fallback`, with the speakers' level before it, so the lost
    /// output's return can undo it. A fallback onto speakers already quietened (`.none`) adds its
    /// output to those whose return puts them back; a new `.lower` or `.mute` (the user had
    /// turned them up again) starts over from the level they had then.
    public mutating func record(_ fallback: Fallback, action: Action, levelBefore: Double?) {
        let earlier = quietened.flatMap { $0.speakers == fallback.speakers.uid ? $0 : nil }
        var lost = earlier?.lost ?? []
        var routes = earlier?.routes ?? []
        if fallback.routes.isEmpty { lost.insert(fallback.lost.uid) } else { routes.formUnion(fallback.routes) }
        switch action {
        case .none:
            guard let earlier else { return }
            quietened = Quietened(speakers: earlier.speakers, lost: lost, routes: routes, action: earlier.action,
                                  levelBefore: earlier.levelBefore)
        case .lower, .mute:
            quietened = Quietened(speakers: fallback.speakers.uid, lost: lost, routes: routes, action: action,
                                  levelBefore: levelBefore)
        }
    }

    /// What to do to the speakers, given their state. Never raises a level, and does nothing when
    /// they are already at or below it (or already muted).
    public static func action(mode: UnplugGuardMode, level: Double, volume: Double?, isMuted: Bool,
                              canSetVolume: Bool, canMute: Bool) -> Action {
        switch mode {
        case .off:
            return .none
        case .lower:
            guard canSetVolume, let volume, volume > level + 0.005 else { return .none }
            return .lower(to: level)
        case .mute:
            if canMute { return isMuted ? .none : .mute }
            guard canSetVolume, let volume, volume > 0.005 else { return .none }
            return .lower(to: 0)
        }
    }

    /// Putting the speakers back after `quietened`: the level from before if they still sit at the
    /// one the guard set, unmuted if they are still muted. Anything else is the user's doing since,
    /// which stands.
    public static func restore(_ quietened: Quietened, volume: Double?, isMuted: Bool) -> Restore {
        switch quietened.action {
        case .lower(let level):
            guard let before = quietened.levelBefore, let volume,
                  abs(volume - level) <= levelTolerance, before > volume else { return .none }
            return .volume(before)
        case .mute:
            return isMuted ? .unmute : .none
        case .none:
            return .none
        }
    }
}

// MARK: - Mute all microphones

/// The mute and volume controls Tinker can write on one input device, with their current values,
/// keyed by element (0 is the main control, 1… the channels).
public struct MicControls: Equatable, Sendable {
    public var mute: [UInt32: Bool]
    public var volume: [UInt32: Double]

    public init(mute: [UInt32: Bool] = [:], volume: [UInt32: Double] = [:]) {
        self.mute = mute; self.volume = volume
    }

    /// True when every control `saved` covers holds the silenced value.
    func isSilenced(as saved: MicSaved) -> Bool {
        switch saved {
        case .mute(let previous):
            return previous.keys.allSatisfy { mute[$0] == true }
        case .volume(let previous):
            return previous.keys.allSatisfy { (volume[$0] ?? 1) <= 0.001 }
        }
    }
}

/// One HAL write on an input device.
public enum MicWrite: Equatable, Sendable {
    case mute(element: UInt32, Bool)
    case volume(element: UInt32, Double)
}

/// What a silenced input had before, so unmuting puts back exactly that.
public enum MicSaved: Codable, Equatable, Sendable {
    /// Silenced through its input mute: the previous flags of the elements Tinker set.
    case mute([UInt32: Bool])
    /// No input mute: silenced by volume 0. The previous levels.
    case volume([UInt32: Double])

    var restoreWrites: [MicWrite] {
        switch self {
        case .mute(let previous):
            return previous.sorted { $0.key < $1.key }.map { .mute(element: $0.key, $0.value) }
        case .volume(let previous):
            return previous.sorted { $0.key < $1.key }.map { .volume(element: $0.key, $0.value) }
        }
    }
}

/// The bookkeeping behind "mute all microphones": whether it is on, and for each input it
/// silenced, what to put back. Persisted, so a Tinker that quits or crashes while muted can still
/// restore every level exactly.
///
/// - Silencing uses the input mute where the device has a writable one (the main element if it
///   has one, else every channel), else volume 0. A device with neither can't be muted.
/// - A microphone that connects while muted is silenced too. One silenced earlier in the same mute
///   keeps its first record, so unmuting restores the level from before the mute, not the
///   silenced one.
/// - Unmuting restores every connected one. One that is away is owed its restore, which happens
///   when it reconnects, if it still reads as Tinker left it (coreaudiod may remember the
///   silenced state); if not, its own state wins and the debt is dropped.
public struct MicMuteBook: Codable, Equatable, Sendable {
    public private(set) var isMuted = false
    /// Inputs silenced in the current mute, by UID.
    public private(set) var saved: [String: MicSaved] = [:]
    /// Restores owed to inputs that were away when the mute ended, by UID.
    public private(set) var owed: [String: MicSaved] = [:]

    public init() {}

    /// Not muted and owing nothing: nothing to persist.
    public var isIdle: Bool { !isMuted && owed.isEmpty }

    /// Starts a mute. Then call `silence` for every connected input.
    public mutating func beginMute() {
        isMuted = true
    }

    /// The writes that silence one input, recording what to restore. nil when it has no control
    /// Tinker can write. Call it for each input when muting, and for each one that connects
    /// while muted.
    public mutating func silence(uid: String, controls: MicControls) -> [MicWrite]? {
        if saved[uid] == nil, let debt = owed.removeValue(forKey: uid) {
            // Still silenced from the last mute (it was away when that ended): its level from
            // before that mute is the one to put back.
            saved[uid] = debt
        }
        if let record = saved[uid] {
            return Self.silencingWrites(for: record)
        }
        let record: MicSaved
        if !controls.mute.isEmpty {
            let elements = controls.mute[0] != nil ? [0] : controls.mute.keys.sorted()
            record = .mute(Dictionary(uniqueKeysWithValues: elements.map { ($0, controls.mute[$0]!) }))
        } else if !controls.volume.isEmpty {
            let elements = controls.volume[0] != nil ? [0] : controls.volume.keys.sorted()
            record = .volume(Dictionary(uniqueKeysWithValues: elements.map { ($0, controls.volume[$0]!) }))
        } else {
            return nil
        }
        saved[uid] = record
        return Self.silencingWrites(for: record)
    }

    /// Ends the mute: the restores for the connected inputs, by UID. Inputs that are away are
    /// owed theirs (`reconnected`).
    public mutating func endMute(connected: Set<String>) -> [String: [MicWrite]] {
        var restores: [String: [MicWrite]] = [:]
        for (uid, record) in saved {
            if connected.contains(uid) {
                restores[uid] = record.restoreWrites
            } else {
                owed[uid] = record
            }
        }
        saved = [:]
        isMuted = false
        return restores
    }

    /// The writes that silence again an input this mute already silenced, when its controls no
    /// longer read silenced (a write that didn't take yet, a device that reset itself as it
    /// settled). Empty when it reads silenced, or when this mute has no record of it.
    public func resilence(uid: String, controls: MicControls) -> [MicWrite] {
        guard isMuted, let record = saved[uid], !controls.isSilenced(as: record) else { return [] }
        return Self.silencingWrites(for: record)
    }

    /// An input connected (or was found at start-up). While muted it is silenced; otherwise a
    /// restore it is owed is applied if it still reads as silenced.
    public mutating func reconnected(uid: String, controls: MicControls) -> [MicWrite] {
        if isMuted { return silence(uid: uid, controls: controls) ?? [] }
        guard let debt = owed.removeValue(forKey: uid) else { return [] }
        return controls.isSilenced(as: debt) ? debt.restoreWrites : []
    }

    private static func silencingWrites(for record: MicSaved) -> [MicWrite] {
        switch record {
        case .mute(let previous):
            return previous.keys.sorted().map { .mute(element: $0, true) }
        case .volume(let previous):
            return previous.keys.sorted().map { .volume(element: $0, 0) }
        }
    }
}
