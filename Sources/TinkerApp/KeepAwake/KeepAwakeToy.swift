import AppKit
import Carbon.HIToolbox
import SwiftUI
import TinkerCore
import TouchBarCore

/// Keep Awake toy: holds off idle sleep indefinitely, for a while, until a time, or while an app
/// runs, optionally only on the power adapter, with or without the display. The work is
/// `KeepAwakeEngine`'s; this is the shell around it.
///
/// Where it shows:
/// - the Tinker menu's "Keep Awake" submenu (Power), which starts, changes and stops sessions, and,
///   while a session runs, a row at the very top of the menu that stops it (that row shows the
///   shortcut, which toggles);
/// - the Tinker menu-bar icon's dot, while a session runs, and the Tinker panel's Keep Awake tile;
///   the toy has no menu-bar icon of its own;
/// - the GlassHUD, for the shortcut and for changes nobody clicked (paused, resumed, ended);
/// - the Touch Bar's cup widget;
/// - Settings, for the options, what the shortcut starts, starting a session of any kind, and
///   (while it is on) the lid-closed setting.
///
/// At rest (no session) it holds nothing and observes nothing: no timer, no notification.
/// Lid-closed sleep is out of an assertion's reach; that stays `WakeLock`'s privileged `pmset`
/// switch, which Settings offers next to these options.
@MainActor
final class KeepAwakeToy: NSObject, @preconcurrency Toy, @preconcurrency ToyMenuProviding,
                          @preconcurrency ToyViewProviding {
    nonisolated static let descriptor = ToyDescriptor(
        metadata: ToyMetadata(id: "keep-awake", name: "Keep Awake", symbol: "cup.and.saucer",
                              summary: "Keep the Mac awake for a while, until a time, or while an app runs."),
        restCost: .idle,
        shortcuts: [ToyShortcutSpec(id: "toggle", title: "Start/stop keeping awake",
                                    defaultKey: KeyCombo(keyCode: UInt16(kVK_ANSI_Z), modifiers: [.option, .command]))])
    var isEnabled = false

    private var engine: KeepAwakeEngine?
    private var menu: KeepAwakeMenu?

    func activate() {
        let engine = KeepAwakeEngine(settings: KeepAwakeSettingsStore(store: DefaultsStore()),
                                     sessions: KeepAwakeSessionStore(store: DefaultsStore()))
        engine.onChange = { [weak self] event, session, origin in
            self?.engineChanged(event, session: session, origin: origin)
        }
        self.engine = engine
        menu = KeepAwakeMenu(engine: engine)
        // A session that was running when Tinker last quit or died carries on if it is still
        // valid. After the menu exists, since the first onChange rebuilds what shows the session.
        engine.restoreSaved()
    }

    func deactivate() {
        // Switching the toy off ends a session for good; Tinker quitting does not. `ToyManager`
        // saves the switch as off before calling this and leaves it on for a quit, and a session
        // left by a quit is the one the next launch resumes.
        if DefaultsStore().bool(forKey: ToyManager.enabledKey(Self.descriptor.id)) == false {
            engine?.discardSavedSession()
        }
        engine?.shutdown()   // releases the assertion, the timer and every observer
        engine = nil
        menu = nil
        // The lid-closed switch isn't the toy's to undo (it needs an administrator, and it outlives
        // Tinker by design), but switching the toy off shouldn't leave it unmentioned. The cached
        // state: until something has read the switch (Settings, the Touch Bar) it says false.
        if WakeLock.shared.isActive {
            GlassHUD.shared.show(symbol: "laptopcomputer", title: "Lid-Closed Sleep Still Off",
                                 subtitle: "Allow it again in Keep Awake's Settings")
        }
    }

    func handleShortcut(id: String) {
        guard id == "toggle" else { return }
        engine?.toggle(origin: .shortcut)
    }

    // MARK: Touch Bar widget

    /// What the Touch Bar's Keep Awake widget draws, read from the engine's state at `now`: no
    /// polling, no copy (the widget redraws on `ToyWidgetSignal` and, while a session with an end
    /// runs, once a minute from its own timer).
    func touchBarState(at now: Date = Date()) -> KeepAwakeFace.State {
        guard let engine, let session = engine.policy.session else { return .idle }
        let remaining = session.remaining(at: now)
        return engine.policy.state == .paused ? .paused(remaining: remaining) : .holding(remaining: remaining)
    }

    /// The widget's tap: the shortcut's own path, so it starts the session Settings picked for the
    /// shortcut, stops a running one, and shows the same HUD.
    func toggleFromTouchBar() {
        engine?.toggle(origin: .shortcut)
    }

    // MARK: Feedback

    private func engineChanged(_ event: KeepAwakeEvent?, session: KeepAwakeSession?, origin: KeepAwakeEngine.Origin) {
        ToyMenuState.changed()   // the menu-bar wrench shows a dot while a session runs
        ToyWidgetSignal.post(Self.descriptor.id)   // the Touch Bar cup
        // A menu click already shows its result; the HUD is for the shortcut and for surprises.
        guard let event, let engine, origin != .menu else { return }
        let hud = KeepAwakeText.hud(for: event, session: session, state: engine.policy.state,
                                    calendar: .current, time: KeepAwakeClock.time)
        GlassHUD.shared.show(symbol: hud.symbol, title: hud.title, subtitle: hud.subtitle)
    }

    // MARK: ToyMenuProviding

    var menuGroup: MenuGroup { .power }

    /// The toy's own name, as a submenu: it is the toy, not a command, and nothing else in the
    /// menu is called Keep Awake now that the on/off switches live in "Toys". A fresh menu per
    /// opening of the Tinker menu, filling itself as it opens.
    func menuRows(_ context: ToyMenuContext) -> [NSMenuItem] {
        guard let menu else { return [] }
        return [context.submenu(Self.descriptor.metadata.name, menu: menu.makeMenu())]
    }

    /// While a session runs: when it ends, and the one click that ends it. The key is the same
    /// toggle, which stops a running session.
    func menuStatuses(_ context: ToyMenuContext) -> [ToyMenuStatus] {
        guard let engine, let session = engine.policy.session else { return [] }
        let title = KeepAwakeText.menuStatus(session, state: engine.policy.state, now: Date(),
                                             calendar: .current, time: KeepAwakeClock.time)
        return [context.status(title, shortcut: "toggle") { [weak self] in self?.engine?.stop(origin: .menu) }]
    }

    // MARK: ToyViewProviding

    func makeSettingsView() -> AnyView {
        AnyView(KeepAwakeSettingsView(store: KeepAwakeSettingsStore(store: DefaultsStore()), engine: engine))
    }
}

// MARK: ToyStoredSettingsProviding

extension KeepAwakeToy: ToyStoredSettingsProviding {
    /// Options and durations live in defaults, so they stay editable while the toy is off.
    static func makeStoredSettingsView() -> AnyView {
        AnyView(KeepAwakeSettingsView(store: KeepAwakeSettingsStore(store: DefaultsStore()), engine: nil))
    }
}
