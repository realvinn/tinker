import Foundation
import Observation

/// A named set of toys to switch on together. `ToyManager.bootstrap` applies one to every toy
/// with no saved state: all of them on a first run, only the new one when a later version adds
/// a toy. A first-run picker can offer more of these.
public struct ToyPreset: Equatable, Sendable {
    public let name: String
    public let enabledIDs: Set<String>

    public init(name: String, enabledIDs: Set<String>) {
        self.name = name; self.enabledIDs = enabledIDs
    }

    /// Nothing on.
    public static let empty = ToyPreset(name: "None", enabledIDs: [])

    /// The toys that cost nothing until used (`RestCost.idle`) and don't change how the Mac
    /// behaves just by being on (`ToyDescriptor.optIn` toys stay off until the user asks), plus
    /// `extra`: toys worth their cost on this Mac, such as the Touch Bar on a Mac that has one.
    public static func essentials(_ descriptors: [ToyDescriptor], plus extra: Set<String> = []) -> ToyPreset {
        let idle = descriptors.filter { $0.restCost == .idle && !$0.optIn }.map(\.id)
        return ToyPreset(name: "Essentials", enabledIDs: Set(idle).union(extra))
    }
}

/// Registers every toy (its descriptor and a factory), persists which are enabled, and runs the
/// two-layer lifecycle. A registered toy is always listed; an instance exists only while it is
/// enabled. Enabling creates it, activates it and claims its hotkeys. Disabling releases the
/// hotkeys, deactivates it and drops it, so a switched-off toy holds nothing: no instance, no
/// key, no timer.
///
/// Shortcuts are rebindable: each declared `ToyShortcutSpec` resolves to the user's saved choice
/// (`ShortcutRef.storageKey`), else its default, and a change re-claims the key at once if the toy
/// is on. No two Tinker shortcuts may share a key.
///
/// Confined to the main thread, like the toys it drives. `@Observable`, so SwiftUI views that
/// read `isEnabled(id:)`, `toy(id:)` or `binding(for:)` redraw when a toy is switched or a key is
/// rebound; AppKit code subscribes with `observe(_:)` and `observeShortcuts(_:)`.
@Observable
public final class ToyManager {
    /// Every registered toy, in registration order. Lists of toys group them first
    /// (`MenuPlacement.listOrder`); this order then breaks ties within a group.
    public private(set) var descriptors: [ToyDescriptor] = []
    /// The instances of enabled toys, by id.
    private var live: [String: Toy] = [:]
    /// Saved shortcut choices, read once at registration. No entry means the default.
    private var overrides: [ShortcutRef: ShortcutOverride] = [:]

    @ObservationIgnored private var factories: [String: () -> Toy] = [:]
    @ObservationIgnored private var types: [String: any Toy.Type] = [:]
    @ObservationIgnored private let store: KeyValueStore
    @ObservationIgnored private let hotkeys: HotkeyRegistrar?
    @ObservationIgnored private let scheduler: DelayScheduler
    @ObservationIgnored private var observers: [Int: (String) -> Void] = [:]
    @ObservationIgnored private var shortcutObservers: [Int: (ShortcutRef) -> Void] = [:]
    @ObservationIgnored private var nextObserver = 0
    /// What the registrar actually accepted, so release undoes exactly that.
    @ObservationIgnored private var claimed: [ShortcutRef: KeyCombo] = [:]
    /// Open `suspendHotkeys()` handles. While any is open nothing is claimed.
    @ObservationIgnored private var suspensions = 0
    /// Shortcuts their toy has stepped aside from (`setShortcutPaused`): still declared, still
    /// taken, but not claimed, so the key reaches the focused app.
    @ObservationIgnored private var paused: Set<ShortcutRef> = []
    /// Keys a toy holds only for a moment (`holdKey`), by global id. They are not declared
    /// shortcuts, but they follow the same rule: nothing is claimed while hotkeys are suspended.
    @ObservationIgnored private var holds: [String: (token: Int, key: KeyCombo)] = [:]
    @ObservationIgnored private var nextHold = 0
    @ObservationIgnored private var bootstrapped = false

    /// Called with a toy's id when its instance is still alive `leakCheckDelay` after it was
    /// switched off: something (a timer, an observer, a closure) still holds it, so whatever it
    /// holds is probably still running too.
    @ObservationIgnored public var onLeak: ((String) -> Void)?
    public static let leakCheckDelay: TimeInterval = 2

    public init(store: KeyValueStore, hotkeys: HotkeyRegistrar? = nil,
                scheduler: DelayScheduler = QueueScheduler()) {
        self.store = store
        self.hotkeys = hotkeys
        self.scheduler = scheduler
    }

    /// Where a toy's on/off switch is saved. Public so a toy can tell "switched off" (saved as
    /// false before `deactivate`) from "Tinker is quitting" (still true).
    public static func enabledKey(_ id: String) -> String { "toy.\(id).enabled" }

    // MARK: Registration

    /// Registers a toy type. Nothing is created here: `make` runs each time the toy is switched
    /// on, and should return a fresh instance with any app-layer wiring (permission gate,
    /// callbacks) already set. Register everything before `bootstrap`.
    ///
    /// `make` is main-actor so `@MainActor` toys can be built in it; the manager runs it on the
    /// main thread it is confined to (and traps if called elsewhere).
    public func register<T: Toy>(_ type: T.Type, make: @escaping @MainActor () -> T) {
        let descriptor = T.descriptor
        precondition(!bootstrapped, "ToyManager: register \(descriptor.id) before bootstrap()")
        precondition(factories[descriptor.id] == nil, "ToyManager: \(descriptor.id) registered twice")
        descriptors.append(descriptor)
        types[descriptor.id] = type
        for shortcut in descriptor.shortcuts {
            let ref = ShortcutRef(toyId: descriptor.id, shortcutId: shortcut.id)
            // An unreadable value (hand-edited defaults) is ignored: the default applies.
            if let saved = store.string(forKey: ref.storageKey), let choice = ShortcutOverride(storageString: saved) {
                overrides[ref] = choice
            }
        }
        factories[descriptor.id] = {
            var toy: Toy?
            MainActor.assumeIsolated { toy = make() }
            return toy!
        }
    }

    // MARK: Queries

    public func descriptor(id: String) -> ToyDescriptor? { descriptors.first { $0.id == id } }

    /// The registered type, on or off. The app layer checks it for conformances that need no
    /// instance, such as settings kept on disk that stay editable while the toy is off.
    public func toyType(id: String) -> (any Toy.Type)? { types[id] }

    public func isEnabled(id: String) -> Bool { live[id] != nil }

    /// The live instance, or nil while the toy is off.
    public func toy(id: String) -> Toy? { live[id] }

    /// The live instance of a toy type, or nil while it is off.
    public func toy<T: Toy>(_ type: T.Type) -> T? { live[T.descriptor.id] as? T }

    /// Live instances, in registration order.
    public var liveToys: [Toy] { descriptors.compactMap { live[$0.id] } }

    // MARK: Lifecycle

    /// Starts every toy saved as enabled. A toy with no saved state (every toy on a first run, or
    /// one added since the last launch) gets `firstRun`'s answer, and that answer is saved, so a
    /// later change of preset never flips it. Saved states are kept exactly: a toy saved as off
    /// stays off even when the preset includes it. `firstRun` is only evaluated if needed.
    public func bootstrap(firstRun preset: @autoclosure () -> ToyPreset = .empty) {
        precondition(!bootstrapped, "ToyManager: bootstrap() runs once")
        bootstrapped = true
        var resolved: ToyPreset?
        for descriptor in descriptors {
            let key = Self.enabledKey(descriptor.id)
            let enabled: Bool
            if let saved = store.bool(forKey: key) {
                enabled = saved
            } else {
                let preset = resolved ?? preset()
                resolved = preset
                enabled = preset.enabledIDs.contains(descriptor.id)
                store.setBool(enabled, forKey: key)
            }
            if enabled { start(descriptor) }
        }
    }

    /// Persists and applies a change: on creates and activates a fresh instance, off tears the
    /// current one down and drops it.
    public func setEnabled(_ enabled: Bool, id: String) {
        guard let descriptor = descriptor(id: id), isEnabled(id: id) != enabled else { return }
        store.setBool(enabled, forKey: Self.enabledKey(id))
        if enabled { start(descriptor) } else { stop(descriptor, watchForLeak: true) }
    }

    /// Tears every live toy down without saving it as off, so the next launch brings the same
    /// toys back. For `applicationWillTerminate`.
    public func shutdown() {
        for descriptor in descriptors.reversed() { stop(descriptor, watchForLeak: false) }
    }

    /// Calls `handler` with a toy's id after it is switched on or off (not on registration).
    /// Keep the handle for as long as you want calls.
    public func observe(_ handler: @escaping (_ toyID: String) -> Void) -> CancelHandle {
        nextObserver += 1
        let key = nextObserver
        observers[key] = handler
        return CancelHandle { [weak self] in self?.observers[key] = nil }
    }

    // MARK: Shortcuts

    /// The declared spec for a shortcut, if a registered toy declares it.
    public func shortcutSpec(_ ref: ShortcutRef) -> ToyShortcutSpec? {
        descriptor(id: ref.toyId)?.shortcuts.first { $0.id == ref.shortcutId }
    }

    /// Every declared shortcut, in registration then declaration order.
    public var shortcutRefs: [ShortcutRef] {
        descriptors.flatMap { d in d.shortcuts.map { ShortcutRef(toyId: d.id, shortcutId: $0.id) } }
    }

    /// The key a shortcut is bound to (the user's choice, else the default), whether or not its toy
    /// is on. Nil when unbound or undeclared.
    public func binding(for ref: ShortcutRef) -> KeyCombo? {
        guard let spec = shortcutSpec(ref) else { return nil }
        if spec.isFixed { return spec.defaultKey }
        return ShortcutOverride.resolve(overrides[ref], default: spec.defaultKey)
    }

    /// True when the user's choice replaces the default (a different key, or none).
    public func isCustomized(_ ref: ShortcutRef) -> Bool { overrides[ref] != nil }

    /// The first other shortcut (on or off) bound to `key`, in `shortcutRefs` order.
    public func owner(of key: KeyCombo, excluding ref: ShortcutRef? = nil) -> ShortcutRef? {
        shortcutRefs.first { $0 != ref && binding(for: $0) == key }
    }

    /// Another shortcut bound to the same key as this one: possible only through saved values that
    /// predate a toy's default (or hand-edited defaults), and then only one of them can be claimed.
    public func conflict(for ref: ShortcutRef) -> ShortcutRef? {
        binding(for: ref).flatMap { owner(of: $0, excluding: ref) }
    }

    /// Binds a shortcut to `key`, or unbinds it with nil, saves the choice and, if its toy is on,
    /// re-claims it at once. Refused (nothing changes) when another Tinker shortcut has the key or
    /// the key lacks ⌘, ⌥ or ⌃. Choosing the default saves nothing, so it tracks the default.
    @discardableResult
    public func setBinding(_ key: KeyCombo?, for ref: ShortcutRef) -> ShortcutRefusal? {
        guard let spec = shortcutSpec(ref) else { return .unknownShortcut(ref) }
        if spec.isFixed { return .fixed(ref) }
        if let key {
            guard key.isUsableAsGlobalHotkey else { return .needsModifier(key) }
            if let owner = owner(of: key, excluding: ref) { return .taken(key, by: owner) }
        }
        apply(ShortcutOverride.storing(key, default: spec.defaultKey), to: ref)
        return nil
    }

    /// Drops the user's choice so the shortcut takes its default again. Refused when another
    /// shortcut has meanwhile taken the default key.
    @discardableResult
    public func resetBinding(for ref: ShortcutRef) -> ShortcutRefusal? {
        guard let spec = shortcutSpec(ref) else { return .unknownShortcut(ref) }
        if spec.isFixed { return .fixed(ref) }
        if let key = spec.defaultKey, let owner = owner(of: key, excluding: ref) { return .taken(key, by: owner) }
        apply(nil, to: ref)
        return nil
    }

    /// Releases every claimed key until the handle is cancelled (or dropped), then claims the live
    /// toys' current bindings again. For a shortcut recorder: a claimed key is delivered as a
    /// hotkey press, never as a keystroke, so it could not be recorded (or detected as taken)
    /// while claimed. Toys switched on meanwhile claim on resume. Handles nest.
    public func suspendHotkeys() -> CancelHandle {
        suspensions += 1
        if suspensions == 1 {
            for ref in Array(claimed.keys) { release(ref) }
            for id in holds.keys { hotkeys?.unregister(globalId: id) }
        }
        return CancelHandle { [weak self] in self?.resumeHotkeys() }
    }

    /// Lets a live toy step aside from one of its own keys for a while, then take it back: the
    /// key is released (so it reaches the focused app as an ordinary keystroke) but stays declared
    /// and taken. Quit Guard does it while an app on its never-guard list is in front. Nothing
    /// is claimed while hotkeys are suspended either; ending a pause claims the key again at once
    /// when the toy is on. A toy being switched off forgets its pauses.
    public func setShortcutPaused(_ isPaused: Bool, for ref: ShortcutRef) {
        guard live[ref.toyId] != nil, shortcutSpec(ref) != nil, paused.contains(ref) != isPaused else { return }
        if isPaused { paused.insert(ref) } else { paused.remove(ref) }
        if suspensions == 0 { claim(ref) }
    }

    /// Claims `key` under `globalId` until the handle is cancelled (or dropped): for a key a toy
    /// needs only while something is running, such as Esc during a dictation, which is not one of
    /// its rebindable shortcuts. Like those, it is released while a recorder has hotkeys
    /// suspended (so Escape can still cancel the recording) and claimed again on resume. Holding
    /// an id again replaces the earlier hold; cancelling a replaced hold changes nothing. Nil
    /// when there is no registrar.
    public func holdKey(_ key: KeyCombo, globalId: String) -> CancelHandle? {
        guard let hotkeys else { return nil }
        nextHold += 1
        let token = nextHold
        holds[globalId] = (token, key)
        if suspensions == 0 { hotkeys.register(globalId: globalId, key: key) } else { hotkeys.unregister(globalId: globalId) }
        return CancelHandle { [weak self] in
            guard let self, self.holds[globalId]?.token == token else { return }
            self.holds[globalId] = nil
            self.hotkeys?.unregister(globalId: globalId)
        }
    }

    /// True while a `suspendHotkeys()` handle is open.
    public var areHotkeysSuspended: Bool { suspensions > 0 }

    /// True while `key` is registered system-wide for one of Tinker's shortcuts right now, so a
    /// press goes to a toy and never reaches a menu or the focused app. `owner(of:)` says who a
    /// key belongs to; this says whether it is held at this moment: not while its toy is off, has
    /// stepped aside from it (`setShortcutPaused`), or a recorder has hotkeys suspended. The
    /// status menu uses it to decide whether "Quit Tinker" can honestly show ⌘Q.
    public func isClaimed(_ key: KeyCombo) -> Bool { claimed.values.contains(key) }

    /// Calls `handler` after a shortcut's binding changes. Keep the handle for as long as you want
    /// calls.
    public func observeShortcuts(_ handler: @escaping (ShortcutRef) -> Void) -> CancelHandle {
        nextObserver += 1
        let key = nextObserver
        shortcutObservers[key] = handler
        return CancelHandle { [weak self] in self?.shortcutObservers[key] = nil }
    }

    private func apply(_ choice: ShortcutOverride?, to ref: ShortcutRef) {
        overrides[ref] = choice
        store.setString(choice?.storageString, forKey: ref.storageKey)
        if live[ref.toyId] != nil, suspensions == 0 { claim(ref) }
        for handler in Array(shortcutObservers.values) { handler(ref) }
    }

    private func resumeHotkeys() {
        guard suspensions > 0 else { return }
        suspensions -= 1
        guard suspensions == 0 else { return }
        for descriptor in descriptors where live[descriptor.id] != nil { claimHotkeys(descriptor) }
        for (id, hold) in holds { hotkeys?.register(globalId: id, key: hold.key) }
    }

    // MARK: Private

    private func start(_ descriptor: ToyDescriptor) {
        guard live[descriptor.id] == nil, let make = factories[descriptor.id] else { return }
        let toy = make()
        live[descriptor.id] = toy
        toy.isEnabled = true
        toy.activate()
        claimHotkeys(descriptor)
        notify(descriptor.id)
    }

    private func stop(_ descriptor: ToyDescriptor, watchForLeak: Bool) {
        guard let toy = live[descriptor.id] else { return }
        // Keys first, so no press lands in a half-torn-down toy; then drop it from `live`, so
        // anything deactivate() triggers (a menu rebuild) already sees it as off.
        releaseHotkeys(descriptor)
        paused = paused.filter { $0.toyId != descriptor.id }
        live[descriptor.id] = nil
        toy.isEnabled = false
        toy.deactivate()
        notify(descriptor.id)
        if watchForLeak { self.watchForLeak(toy, id: descriptor.id) }
    }

    private func claimHotkeys(_ descriptor: ToyDescriptor) {
        guard hotkeys != nil, suspensions == 0 else { return }
        for shortcut in descriptor.shortcuts {
            claim(ShortcutRef(toyId: descriptor.id, shortcutId: shortcut.id))
        }
    }

    private func releaseHotkeys(_ descriptor: ToyDescriptor) {
        for ref in Array(claimed.keys) where ref.toyId == descriptor.id { release(ref) }
    }

    /// Registers the shortcut's current binding, replacing whatever it held; unbound releases it.
    /// Only for a live toy while hotkeys aren't suspended.
    private func claim(_ ref: ShortcutRef) {
        guard let hotkeys else { return }
        guard let key = binding(for: ref), !paused.contains(ref) else { release(ref); return }
        if claimed[ref] == key { return }
        if hotkeys.register(globalId: ref.globalId, key: key) {
            claimed[ref] = key
        } else if claimed.removeValue(forKey: ref) != nil {
            // A refused re-register must not leave the old key live under this id.
            hotkeys.unregister(globalId: ref.globalId)
        }
    }

    private func release(_ ref: ShortcutRef) {
        guard claimed.removeValue(forKey: ref) != nil else { return }
        hotkeys?.unregister(globalId: ref.globalId)
    }

    private func notify(_ id: String) {
        for handler in Array(observers.values) { handler(id) }
    }

    /// The manager held the only reference that should exist, so once teardown has settled
    /// (async closes, a menu rebuild) the instance must be gone.
    private func watchForLeak(_ toy: Toy, id: String) {
        _ = scheduler.schedule(after: Self.leakCheckDelay) { [weak self, weak toy] in
            if toy != nil { self?.onLeak?(id) }
        }
    }
}
