import CoreGraphics
import Foundation

// The Displays toy's decisions, apart from the wire (DDCProtocol.swift) and the registry
// (DisplayMatching.swift): scaling a 0...1 level to a monitor's own range, folding a monitor's
// answers into what the menu and Settings show, dropping stale slider values, and choosing which
// display a command is for.

// MARK: Levels

/// A VCP level on the monitor's own scale. Monitors report a maximum (100 is usual, not
/// guaranteed), so a level is kept as raw units plus that maximum, and only converted to 0...1
/// to draw or to step.
public struct DDCLevel: Equatable, Sendable {
    public var raw: UInt16
    public var maximum: UInt16
    /// True when no reply gave this: a monitor that takes writes but never answers a read starts
    /// from the middle of its scale, and the first change replaces the guess.
    public var isEstimate: Bool

    public init(raw: UInt16, maximum: UInt16, isEstimate: Bool = false) {
        let top = max(maximum, 1)
        self.maximum = top
        self.raw = min(raw, top)
        self.isEstimate = isEstimate
    }

    public init(_ value: VCPValue) {
        self.init(raw: value.current, maximum: value.maximum)
    }

    /// A monitor that will not say where it is: halfway on the conventional 0...100 scale.
    public static let guess = DDCLevel(raw: 50, maximum: 100, isEstimate: true)

    /// 0...1.
    public var fraction: Double { Double(raw) / Double(maximum) }

    /// The level for `fraction` (clamped to 0...1, NaN taken as 0), rounded to a whole unit.
    public func setting(fraction: Double) -> DDCLevel {
        let clamped = fraction.isNaN ? 0 : min(1, max(0, fraction))
        return DDCLevel(raw: UInt16((clamped * Double(maximum)).rounded()), maximum: maximum)
    }

    /// One step up (`direction` > 0) or down, `percent` of the scale, at least one raw unit so a
    /// monitor with a coarse scale still moves. Clamped to the ends.
    public func stepped(direction: Int, percent: Int) -> DDCLevel {
        guard direction != 0 else { return self }
        let unit = max(1, Int((Double(maximum) * Double(min(max(percent, 1), 100)) / 100).rounded()))
        let next = Int(raw) + (direction > 0 ? unit : -unit)
        return DDCLevel(raw: UInt16(min(max(next, 0), Int(maximum))), maximum: maximum)
    }

    /// Moved by `delta` of the scale (the Touch Bar steps in sixteenths), at least one raw unit
    /// in the direction asked, clamped. A delta of 0 or NaN changes nothing.
    public func moved(by delta: Double) -> DDCLevel {
        guard delta.isFinite, delta != 0 else { return self }
        // Clamped before it becomes an Int: a huge delta must pin an end, not trap.
        var change = min(max((delta * Double(maximum)).rounded(), -Double(maximum)), Double(maximum))
        if change == 0 { change = delta > 0 ? 1 : -1 }
        let next = min(max(Int(raw) + Int(change), 0), Int(maximum))
        return DDCLevel(raw: UInt16(next), maximum: maximum)
    }
}

// MARK: What a probe found

/// What Settings and the menu say about one display.
public enum DisplayStatus: Equatable, Sendable {
    /// Discovered; the monitor has not been asked yet.
    case checking
    case builtIn
    /// No IOAVService carries this display (`DisplayMatchOutcome.noService`).
    case noService
    case ambiguous
    /// A service exists but the monitor never accepted a request.
    case notAnswering
    /// Writes go through, reads never come back.
    case writeOnly
    /// A monitor that answered DDC but has neither brightness nor volume.
    case nothingToControl
    case ready(brightness: Bool, volume: Bool)

    /// Whether a slider, shortcut or Touch Bar gesture can drive it.
    public var isControllable: Bool {
        switch self {
        case .writeOnly, .ready: return true
        default: return false
        }
    }

    /// The short note the menu puts beside a monitor it can't drive, nil for the states that show
    /// sliders or are not worth a row (built-in, still checking).
    public var menuNote: String? {
        switch self {
        case .noService: return "No DDC"
        case .notAnswering: return "No DDC: check DDC/CI on the monitor"
        case .ambiguous: return "Can't tell which monitor this is"
        case .nothingToControl: return "Nothing to control"
        case .checking, .builtIn, .writeOnly, .ready: return nil
        }
    }

    /// Why a brightness shortcut did nothing for this display, for the HUD.
    public var brightnessRefusal: String {
        switch self {
        case .checking: return "Still checking what it supports"
        case .builtIn, .writeOnly: return "Use the brightness keys"
        case .noService: return "No DDC over this connection"
        case .notAnswering: return "No DDC: check DDC/CI on the monitor"
        case .ambiguous: return "Can't tell which monitor this is"
        case .nothingToControl, .ready: return "No brightness control over DDC"
        }
    }

    /// One plain sentence for Settings.
    public var text: String {
        switch self {
        case .checking: return "Checking what it supports…"
        case .builtIn: return "Built-in display. macOS controls its brightness."
        case .noService:
            return "No DDC over this connection. A dock, adapter or screen the Mac's own graphics don't drive can't pass it."
        case .ambiguous:
            return "Identical to another monitor and Tinker can't tell which is which, so neither is controlled."
        case .notAnswering:
            return "No DDC over this connection: the monitor didn't answer. Check that DDC/CI is switched on in the monitor's own menu. If it is, the cable, dock or adapter isn't passing it."
        case .writeOnly:
            return "Takes brightness commands but never reports its level, so the slider starts from a guess."
        case .nothingToControl:
            return "Answers DDC but offers no brightness or volume control."
        case .ready(let brightness, let volume):
            switch (brightness, volume) {
            case (true, true): return "Brightness and volume over DDC."
            case (true, false): return "Brightness over DDC."
            default: return "Volume over DDC."
            }
        }
    }
}

/// Everything remembered about one display: its status and last known levels. Kept per display
/// identity (`DisplayIdentity.keys`), so a monitor that is unplugged and plugged back is not asked
/// again for what the toy already knows.
public struct DisplayControlState: Equatable, Sendable {
    public var status: DisplayStatus
    public var brightness: DDCLevel?
    public var volume: DDCLevel?
    public var muted: Bool?

    public init(status: DisplayStatus, brightness: DDCLevel? = nil, volume: DDCLevel? = nil, muted: Bool? = nil) {
        self.status = status; self.brightness = brightness; self.volume = volume; self.muted = muted
    }

    public static let checking = DisplayControlState(status: .checking)

    /// Folds what a probe read into a state. The brightness read decides the channel
    /// (`DDCChannel.classify`); volume and mute are only asked of a live monitor, by the caller,
    /// and an unsupported or failed answer for either simply leaves that control out.
    public static func from(brightness: Result<VCPValue, DDCError>,
                            volume: Result<VCPValue, DDCError>? = nil,
                            mute: Result<VCPValue, DDCError>? = nil) -> DisplayControlState {
        let volumeLevel = (try? volume?.get()).map(DDCLevel.init)
        let muted = (try? mute?.get()).map { $0.current == VCPCode.muteOn }
        switch DDCChannel.classify(brightness) {
        case .dead:
            return DisplayControlState(status: .notAnswering)
        case .writeOnly:
            return DisplayControlState(status: .writeOnly, brightness: .guess)
        case .live:
            let level = (try? brightness.get()).map(DDCLevel.init)
            if level == nil, volumeLevel == nil { return DisplayControlState(status: .nothingToControl) }
            return DisplayControlState(status: .ready(brightness: level != nil, volume: volumeLevel != nil),
                                       brightness: level, volume: volumeLevel, muted: volumeLevel == nil ? nil : muted)
        }
    }

    /// The state for a display the matcher gave no service.
    public static func from(match outcome: DisplayMatchOutcome) -> DisplayControlState? {
        switch outcome {
        case .service: return nil
        case .builtIn: return DisplayControlState(status: .builtIn)
        case .noService: return DisplayControlState(status: .noService)
        case .ambiguous: return DisplayControlState(status: .ambiguous)
        }
    }
}

// MARK: Coalescing

/// Keeps only the newest of a burst of values. A slider drag produces dozens of values a second;
/// a monitor takes one DDC write per ~50 ms, so writing each in turn leaves the monitor catching
/// up for seconds after the finger stops. `submit` stores the value and makes sure one drain is
/// queued; the drain takes whatever is newest when it runs, so values that were overtaken are
/// never written. `enqueue` is the monitor's serial queue; `submit` may be called from any thread.
public final class CoalescedWriter<Value> {
    private let lock = NSLock()
    private var pending: Value?
    private var draining = false
    private let enqueue: (@escaping () -> Void) -> Void
    private let perform: (Value) -> Void

    public init(enqueue: @escaping (@escaping () -> Void) -> Void, perform: @escaping (Value) -> Void) {
        self.enqueue = enqueue
        self.perform = perform
    }

    public func submit(_ value: Value) {
        lock.lock()
        pending = value
        let start = !draining
        draining = true
        lock.unlock()
        if start { enqueue { [weak self] in self?.drain() } }
    }

    /// Drops a value not yet written (the display went away).
    public func cancel() {
        lock.lock()
        pending = nil
        lock.unlock()
    }

    private func drain() {
        while true {
            lock.lock()
            guard let value = pending else {
                draining = false
                lock.unlock()
                return
            }
            pending = nil
            lock.unlock()
            perform(value)
        }
    }
}

// MARK: Which display

/// A display's frame in global AppKit coordinates.
public struct DisplayFrame: Equatable, Sendable {
    public let id: UInt32
    public let frame: CGRect
    public init(id: UInt32, frame: CGRect) { self.id = id; self.frame = frame }
}

public enum DisplayTargeting {
    /// The display the pointer is on: the one whose frame holds it, else the nearest (the pointer
    /// can sit on a corner gap in a odd layout). Nil only for no displays.
    public static func display(under pointer: CGPoint, in displays: [DisplayFrame]) -> UInt32? {
        HUDLayout.screenIndex(containing: pointer, in: displays.map(\.frame)).map { displays[$0].id }
    }

    /// The display a command "for the display under the pointer" drives: the one under the
    /// pointer, when DDC can drive it; nil when the pointer is on the built-in panel, on a monitor
    /// with no DDC, or there are no displays.
    public static func controllable(under pointer: CGPoint, in displays: [DisplayFrame],
                                    controllable: Set<UInt32>) -> UInt32? {
        guard let id = display(under: pointer, in: displays), controllable.contains(id) else { return nil }
        return id
    }
}

/// What the Touch Bar's brightness pan and buttons drive.
public enum TouchBarBrightnessTarget: String, CaseIterable, Sendable {
    /// Always the built-in panel through DisplayServices, as before the Displays toy.
    case builtIn
    /// The external monitor under the pointer when it takes DDC; otherwise the built-in panel.
    case underPointer

    public var title: String {
        switch self {
        case .builtIn: return "Built-in display"
        case .underPointer: return "Display under the pointer"
        }
    }

    /// The external display to drive, or nil to leave the gesture on the built-in panel.
    /// `controllableUnderPointer` is `DisplayTargeting.controllable(under:...)`.
    public func externalDisplay(controllableUnderPointer: UInt32?) -> UInt32? {
        self == .underPointer ? controllableUnderPointer : nil
    }
}

// MARK: Settings

public struct DisplaysSettings: Equatable, Sendable {
    public static let stepRange = 1...20
    public static let defaultStep = 5

    /// How far a shortcut moves brightness or volume, percent of the monitor's scale.
    public var stepPercent: Int
    public var touchBarTarget: TouchBarBrightnessTarget

    public init(stepPercent: Int = defaultStep, touchBarTarget: TouchBarBrightnessTarget = .builtIn) {
        self.stepPercent = min(max(stepPercent, Self.stepRange.lowerBound), Self.stepRange.upperBound)
        self.touchBarTarget = touchBarTarget
    }
}

/// Persists `DisplaysSettings` under `displays.*`. Missing or unreadable values fall back to the
/// defaults, out-of-range ones are clamped.
public final class DisplaysSettingsStore {
    private let store: KeyValueStore
    public init(store: KeyValueStore) { self.store = store }

    static let stepKey = "displays.stepPercent"
    static let touchBarKey = "displays.touchBarTarget"

    public func load() -> DisplaysSettings {
        // A stored value outside Int's range (a hand-edited plist) is clamped by the settings, not trapped on.
        let step = store.float(forKey: Self.stepKey).flatMap { value -> Int? in
            guard value.isFinite else { return nil }
            return Int(min(max(value.rounded(), -1000), 1000))
        }
        let target = store.string(forKey: Self.touchBarKey).flatMap(TouchBarBrightnessTarget.init(rawValue:))
        return DisplaysSettings(stepPercent: step ?? DisplaysSettings.defaultStep, touchBarTarget: target ?? .builtIn)
    }

    public func save(_ settings: DisplaysSettings) {
        store.setFloat(Float(settings.stepPercent), forKey: Self.stepKey)
        store.setString(settings.touchBarTarget.rawValue, forKey: Self.touchBarKey)
    }
}

// MARK: HUD

/// What `GlassHUD` shows for a monitor's own controls: the display is named in the subtitle, as
/// the built-in panel is when another display is connected (`TouchBarHUD.brightness`).
public enum DisplayHUD {
    public static func brightness(level: Double, displayName: String) -> TouchBarHUD {
        let clamped = min(1, max(0, level.isNaN ? 0 : level))
        return TouchBarHUD(symbol: clamped > 0 ? "sun.max.fill" : "sun.min.fill", title: "Brightness",
                           subtitle: displayName, level: clamped)
    }

    public static func volume(level: Double, muted: Bool, displayName: String) -> TouchBarHUD {
        let clamped = min(1, max(0, level.isNaN ? 0 : level))
        if muted {
            return TouchBarHUD(symbol: "speaker.slash.fill", title: "Volume", subtitle: "\(displayName) · Muted", level: 0)
        }
        let symbol: String
        switch clamped {
        case ...0: symbol = "speaker.fill"
        case ...(1.0 / 3): symbol = "speaker.wave.1.fill"
        case ...(2.0 / 3): symbol = "speaker.wave.2.fill"
        default: symbol = "speaker.wave.3.fill"
        }
        return TouchBarHUD(symbol: symbol, title: "Volume", subtitle: displayName, level: clamped)
    }

    /// A write that did not go through, so the bar would lie.
    public static func unreachable(displayName: String) -> TouchBarHUD {
        TouchBarHUD(symbol: "exclamationmark.triangle", title: "Can't Reach \(displayName)",
                    subtitle: "It didn't take the DDC command", level: nil)
    }

    /// A shortcut pressed with the pointer on a display DDC can't drive; `reason` is
    /// `DisplayStatus.brightnessRefusal`.
    public static func notControllable(displayName: String, reason: String) -> TouchBarHUD {
        TouchBarHUD(symbol: "display", title: displayName, subtitle: reason, level: nil)
    }
}
