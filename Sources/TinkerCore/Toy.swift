import Foundation

/// Identity + presentation for a toy (module).
public struct ToyMetadata: Equatable, Sendable {
    public let id: String
    public let name: String
    public let symbol: String   // SF Symbol name
    public let summary: String
    public init(id: String, name: String, symbol: String, summary: String) {
        self.id = id; self.name = name; self.symbol = symbol; self.summary = summary
    }
}

/// A system capability a toy needs before it can run.
public enum Permission: String, CaseIterable, Sendable {
    case accessibility, screenRecording, audioCapture, microphone

    /// The name System Settings ▸ Privacy & Security uses for it.
    public var title: String {
        switch self {
        case .accessibility: return "Accessibility"
        case .screenRecording: return "Screen Recording"
        case .audioCapture: return "System Audio Recording"
        case .microphone: return "Microphone"
        }
    }
}

/// What a toy costs while it is switched on but nobody is using it. Settings shows it next to
/// the switch, so turning a toy on never hides a running cost. It describes the toy at rest,
/// not while you use it: a pinned window streams, but Always On Top is still `idle`.
public enum RestCost: String, CaseIterable, Sendable {
    /// Nothing runs until you act: a menu command, a hotkey, a window.
    case idle
    /// Timers, polls or listeners wake the Mac regularly while it is on.
    case periodic
    /// Audio IO (taps, aggregate devices) can run while it is on.
    case audio

    /// The short label: "idle", "periodic" or "audio".
    public var label: String { rawValue }

    /// One line for Settings.
    public var explanation: String {
        switch self {
        case .idle: return "Costs nothing until you use it."
        case .periodic: return "Wakes the Mac regularly while it's on."
        case .audio: return "Processes app audio while it's on."
        }
    }
}

/// A key plus modifiers, independent of Carbon so TinkerCore stays UI-free. The app layer turns
/// it into a `RegisterEventHotKey` call.
public struct KeyCombo: Hashable, Sendable {
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let command = Modifiers(rawValue: 1 << 0)
        public static let option = Modifiers(rawValue: 1 << 1)
        public static let control = Modifiers(rawValue: 1 << 2)
        public static let shift = Modifiers(rawValue: 1 << 3)
    }

    /// A macOS virtual key code: a `kVK_*` constant from Carbon's Events.h. It names a physical
    /// key position, so ⌥⌘T means the key where T sits on an ANSI keyboard.
    public let keyCode: UInt16
    public let modifiers: Modifiers

    public init(keyCode: UInt16, modifiers: Modifiers) {
        self.keyCode = keyCode; self.modifiers = modifiers
    }

    /// The modifier glyphs in the order macOS menus print them: ⌃⌥⇧⌘.
    public var modifierSymbols: String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        return s
    }
}

/// A named hotkey a toy exposes. `defaultKey` is what the toy asks for; the user can rebind or
/// clear it in Settings (saved at `ShortcutRef.storageKey`, see ToyShortcuts.swift), and
/// `ToyManager` claims the resulting key system-wide only while the toy is enabled. A spec with no
/// default is declared but unbound until the user picks a key. Toys must not print the key in their
/// own text: Settings' Shortcuts section and the menu show the current binding.
public struct ToyShortcutSpec: Equatable, Sendable {
    public let id: String
    public let title: String
    public let defaultKey: KeyCombo?
    /// A key the toy is built around, which the user can neither rebind nor clear (Quit Guard
    /// guards ⌘Q and nothing else). It still counts as taken, whether or not the toy is on, so no
    /// other shortcut can be given it, and it is claimed like any other while the toy is on.
    /// Needs a `defaultKey`; a saved choice for it is ignored.
    public let isFixed: Bool
    /// True when the shortcut does its work between the key going down and coming back up (Dictation
    /// listens while it is held), so a press with no release leaves it running.
    public let isHold: Bool
    public init(id: String, title: String, defaultKey: KeyCombo? = nil, isFixed: Bool = false, isHold: Bool = false) {
        precondition(!isFixed || defaultKey != nil, "a fixed shortcut needs its key")
        self.id = id; self.title = title; self.defaultKey = defaultKey; self.isFixed = isFixed; self.isHold = isHold
    }

    /// Whether a single tap can run it, which is all a Touch Bar button sends: not a hold, and not
    /// a key the toy is built around.
    public var isTappable: Bool { !isHold && !isFixed }
}

/// Everything the shell knows about a toy without creating it: its sidebar and menu entry, its
/// cost at rest, and the permissions and hotkeys it will ask for once it is on. Each toy type
/// publishes one as `static let descriptor`, and `ToyManager.register` reads it from there.
public struct ToyDescriptor: Sendable {
    public let metadata: ToyMetadata
    public let restCost: RestCost
    public let permissionRequirements: [Permission]
    public let shortcuts: [ToyShortcutSpec]
    /// True for a toy that changes how the Mac behaves just by being on (it takes a key over,
    /// switches something off). Such a toy stays off until the user switches it on: it is left out
    /// of `ToyPreset.essentials` however little it costs at rest, and Settings says so.
    public let optIn: Bool
    /// Why an `optIn` toy stays off, when "it changes how your Mac behaves" is not the reason
    /// (Displays changes nothing by being on, but asking a monitor what it supports can make it
    /// flicker). A clause that completes "Stays off until you switch it on: …".
    public let optInReason: String?

    public init(metadata: ToyMetadata, restCost: RestCost,
                permissionRequirements: [Permission] = [], shortcuts: [ToyShortcutSpec] = [],
                optIn: Bool = false, optInReason: String? = nil) {
        self.metadata = metadata
        self.restCost = restCost
        self.permissionRequirements = permissionRequirements
        self.shortcuts = shortcuts
        self.optIn = optIn
        self.optInReason = optInReason
    }

    /// The line Settings shows under the cost for an `optIn` toy with no reason of its own.
    public static let optInExplanation = "Stays off until you switch it on: it changes how your Mac behaves."

    /// The line Settings shows under the cost: nil for a toy that is not `optIn`.
    public var optInNote: String? {
        guard optIn else { return nil }
        return optInReason.map { "Stays off until you switch it on: \($0)" } ?? Self.optInExplanation
    }

    public var id: String { metadata.id }
}

/// A self-contained utility module hosted by the shell. UI-free by design;
/// view provision is an app-layer concern (`ToyViewProviding`).
///
/// Two layers: the type's `descriptor` is always registered, so the menu and Settings list the
/// toy whether or not it is on, but an instance exists only while the toy is enabled.
/// `ToyManager` creates it from the registered factory and calls `activate()`; disabling calls
/// `deactivate()` and drops it. So `deactivate()` must stop everything the toy started (timers,
/// observers, taps, windows, status items), and nothing outside the manager may keep the
/// instance: callbacks the toy hands out capture it weakly. `ToyManager.onLeak` reports an
/// instance that outlives its teardown.
public protocol Toy: AnyObject {
    static var descriptor: ToyDescriptor { get }
    /// True between `activate()` and `deactivate()`; `ToyManager` sets it.
    var isEnabled: Bool { get set }
    func activate()
    func deactivate()
    func handleShortcut(id: String)
    /// The key of a shortcut coming back up, for a toy that acts while it is held (Dictation's
    /// hold-to-talk). Carbon reports the release of the key a toy was told about in `handleShortcut`.
    func handleShortcutRelease(id: String)
}

extension Toy {
    /// Most toys act on a press only.
    public func handleShortcutRelease(id: String) {}

    public var metadata: ToyMetadata { Self.descriptor.metadata }
    public var permissionRequirements: [Permission] { Self.descriptor.permissionRequirements }
    public var shortcuts: [ToyShortcutSpec] { Self.descriptor.shortcuts }
}
