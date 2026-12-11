import AppKit
import Carbon.HIToolbox
import os
import SwiftUI
import TinkerCore

private let log = Logger(subsystem: "dev.tinker.app", category: "quit-guard")

/// Quit Guard: ⌘Q has to be held for a moment to quit the app in front. A quick press shows
/// "Hold ⌘Q to quit Safari" with a bar that fills, and does nothing.
///
/// ## How
/// ⌘Q is claimed as a system-wide hotkey (the same Carbon `RegisterEventHotKey` every Tinker
/// shortcut uses), with its press and its release. So at rest nothing runs: no event tap on the
/// typing path, no Accessibility permission, no timer, nothing between your keystrokes and the
/// app. The shortcut is declared fixed (`ToyShortcutSpec.isFixed`): it cannot be rebound, and
/// `ToyManager` counts ⌘Q as taken whether or not the toy is on. A hold is a short-lived 25 Hz timer
/// that exists only between the key going down and coming up (`QuitGuardHold` decides; this
/// drives the HUD and asks the app to quit with `NSRunningApplication.terminate()`, the request
/// the Dock's Quit sends, so an app can still ask about unsaved work).
///
/// ## What happens when
/// - *Auto-repeat while held.* A press while a hold runs is ignored (it never restarts the hold or
///   asks twice). Carbon hotkeys are not known to repeat; the state machine does not depend on it.
/// - *A release that never arrives.* Carbon does not promise the release when ⌘ comes up before Q,
///   so each tick also asks whether ⌘ is still down (`NSEvent.modifierFlags`, no permission) and
///   cancels when it is not.
/// - *The app changes mid-hold.* The hold is cancelled: it was for the app it started on, and the
///   quit goes to that app's process, never to whoever is in front when the time is up.
/// - *Apps that must see ⌘Q themselves.* The user's never-guard list (remote-desktop and
///   virtual-machine clients to begin with) and the built-in exceptions (Finder, which has no Quit;
///   the Dock and login window; Tinker itself, whose own ⌘Q stays instant) are handled by letting
///   the key go: while one of them is in front the toy pauses its own hotkey
///   (`ToyManager.setShortcutPaused`), so ⌘Q reaches the app as an ordinary keystroke. No synthetic
///   event is posted. The switch follows `NSWorkspace.didActivateApplicationNotification`, which
///   costs nothing while you are not switching apps. A ⌘Q typed in the few milliseconds between
///   switching to such an app and that notification is still held (and nothing else).
/// - *Other keyboard layouts.* The hotkey is a key position (where Q sits on an ANSI keyboard), but
///   ⌘Q is the character: on AZERTY that position types A, so claiming it would hold ⌘A. The toy asks
///   the current layout what the key types (the same lookup the shortcut labels use) and, when it is
///   not Q, lets the key through and leaves ⌘Q alone, until a layout where it is Q is selected
///   (`kTISNotifySelectedKeyboardInputSourceChanged`, which costs nothing while you do not switch).
/// - *Full-screen games.* A game that reads the raw keyboard never sees ⌘Q while this is on,
///   because the hotkey is taken before the app. Games are not on the starting never-guard list
///   (there are too many); add the ones that need ⌘Q, in Settings or from the menu while the game is
///   in front.
/// - *Apps with their own hold-to-quit* (Chrome's "Warn before quitting", Safari's option) never see
///   the key either; put them on the list to use theirs.
/// - *Tinker's menu.* Tinker is in the built-in exceptions, so ⌘Q in its Settings window or editor
///   quits it at once, as it does without this toy.
@MainActor
final class QuitGuardToy: NSObject, @preconcurrency Toy, @preconcurrency ToyMenuProviding {
    nonisolated static let descriptor = ToyDescriptor(
        metadata: ToyMetadata(id: "quit-guard", name: "Quit Guard", symbol: "power",
                              summary: "Hold ⌘Q for a moment to quit an app, so a stray press can't."),
        restCost: .idle,
        shortcuts: [ToyShortcutSpec(id: QuitGuardToy.shortcutID, title: "Guard ⌘Q",
                                    defaultKey: QuitGuardKey.combo, isFixed: true)],
        optIn: true)
    nonisolated static let shortcutID = "quit"
    var isEnabled = false

    /// Set by the shell: pauses or resumes this toy's own ⌘Q claim in the `ToyManager`. Captures the
    /// manager weakly, never the toy.
    var pauseKey: ((Bool) -> Void)?

    private let store = QuitGuardSettingsStore(store: DefaultsStore())
    private var settings = QuitGuardSettings()
    private var hold = QuitGuardHold()
    private var timer: Timer?
    private var activationObserver: NSObjectProtocol?
    private var layoutObserver: NSObjectProtocol?
    /// Whether this toy's key is let go right now.
    private var isLettingKeyThrough = false

    /// 25 Hz: smooth enough for a bar that fills in half a second, and only while ⌘Q is down.
    private static let tickInterval: TimeInterval = 0.04

    func activate() {
        settings = store.load()
        hold.holdSeconds = settings.holdSeconds
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.frontAppChanged(app) }
        }
        layoutObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.frontAppChanged(NSWorkspace.shared.frontmostApplication) }
        }
        frontAppChanged(NSWorkspace.shared.frontmostApplication)
    }

    func deactivate() {
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
        if let layoutObserver { DistributedNotificationCenter.default().removeObserver(layoutObserver) }
        layoutObserver = nil
        stopTimer()
        if hold.isActive { GlassHUD.shared.hide(animated: false) }
        hold.reset()
        pauseKey = nil   // the manager forgets the pause itself when the toy goes off
    }

    // MARK: Settings

    /// The saved settings changed (Settings, or the menu's row): read them and re-judge the app in
    /// front. Called through the manager, so a page never holds the toy.
    func settingsChanged() {
        settings = store.load()
        hold.holdSeconds = settings.holdSeconds
        frontAppChanged(NSWorkspace.shared.frontmostApplication)
    }

    // MARK: The key

    func handleShortcut(id: String) {
        guard id == Self.shortcutID else { return }
        let front = NSWorkspace.shared.frontmostApplication
        // The key was claimed a moment before an app that must see it came to the front: nothing
        // to guard, and nothing to quit either (the press is already ours).
        guard let front, isGuarded(front) else { return }
        perform(hold.press(target: Self.target(front), now: ProcessInfo.processInfo.systemUptime))
    }

    func handleShortcutRelease(id: String) {
        guard id == Self.shortcutID else { return }
        perform(hold.release(now: ProcessInfo.processInfo.systemUptime))
    }

    private func tick() {
        let command = NSEvent.modifierFlags.contains(.command)
        perform(hold.tick(now: ProcessInfo.processInfo.systemUptime, commandDown: command,
                          frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier))
    }

    private func perform(_ step: QuitGuardStep) {
        switch step {
        case .none:
            break
        case .began(let target):
            startTimer()
            GlassHUD.shared.show(symbol: "power", title: QuitGuardText.hint(target.name), level: 0)
        case .progress(let target, let fraction):
            GlassHUD.shared.show(symbol: "power", title: QuitGuardText.hint(target.name), level: fraction,
                                 announce: false)
        case .quit(let target):
            GlassHUD.shared.show(symbol: "power", title: QuitGuardText.quitting(target.name), level: 1)
            if let app = NSRunningApplication(processIdentifier: target.pid) {
                if !app.terminate() { log.notice("\(target.name, privacy: .public) did not accept the quit request") }
            }
            // The timer keeps going until the key comes up, so a missing release cannot strand it.
        case .cancelled(let target, let reason):
            stopTimer()
            if reason == .appChanged {
                GlassHUD.shared.hide()
            } else {
                // The quick press: leave the hint up with an empty bar, so it says what to do.
                GlassHUD.shared.show(symbol: "power", title: QuitGuardText.hint(target.name), level: 0,
                                     announce: false)
            }
        case .finished:
            stopTimer()
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.tickInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: Which apps

    private func isGuarded(_ app: NSRunningApplication) -> Bool {
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier { return false }
        return QuitGuardRules.guards(bundleID: app.bundleIdentifier, neverGuard: settings.neverGuard)
    }

    private static func target(_ app: NSRunningApplication) -> QuitGuardTarget {
        QuitGuardTarget(pid: app.processIdentifier, bundleID: app.bundleIdentifier,
                        name: app.localizedName ?? app.bundleIdentifier ?? "this app")
    }

    /// An app came to the front (or the list changed): claim ⌘Q for it, or let it through.
    private func frontAppChanged(_ app: NSRunningApplication?) {
        let letThrough = !Self.keyTypesQ() || (app.map { !isGuarded($0) } ?? false)
        if hold.isActive, let app, hold.phase.target?.pid != app.processIdentifier {
            // The app changed under a hold; the next tick would cancel it, but the key may be
            // about to be released from under it, so end it here.
            stopTimer()
            hold.reset()
            GlassHUD.shared.hide()
        }
        guard letThrough != isLettingKeyThrough else { return }
        isLettingKeyThrough = letThrough
        pauseKey?(letThrough)
        log.debug("⌘Q \(letThrough ? "let through" : "guarded", privacy: .public) for \(app?.bundleIdentifier ?? "-", privacy: .public)")
    }

    /// True unless the current layout types something other than Q on the key position ⌘Q claims
    /// (AZERTY types A there). A layout that cannot be read counts as fine. Main thread only.
    static func keyTypesQ() -> Bool {
        KeyCombo.layoutCharacter(forKeyCode: QuitGuardKey.combo.keyCode).map { $0 == "Q" } ?? true
    }

    // MARK: ToyMenuProviding

    var menuGroup: MenuGroup { .windows }

    /// One row about the app in front: stop guarding it, or guard it again. Tinker's menu does not
    /// take the focus, so the front app is still the one you were in. Nothing for Finder, the Dock or
    /// Tinker (nothing to choose there).
    func menuRows(_ context: ToyMenuContext) -> [NSMenuItem] {
        guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !QuitGuardRules.isAlwaysPassThrough(bundleID: id) else { return [] }
        let name = app.localizedName ?? id
        let guarded = QuitGuardRules.guards(bundleID: id, neverGuard: settings.neverGuard)
        return [context.item(QuitGuardText.menuRow(appName: name, isGuarded: guarded)) { [weak self] in
            self?.setGuarded(!guarded, bundleID: id)
        }]
    }

    private func setGuarded(_ guarded: Bool, bundleID: String) {
        var fresh = store.load()
        let id = bundleID.lowercased()
        fresh.neverGuard.removeAll { $0 == id }
        if !guarded { fresh.neverGuard.append(id) }
        store.save(fresh)
        settingsChanged()
    }
}

extension QuitGuardHold.Phase {
    /// The app a running hold is aimed at.
    fileprivate var target: QuitGuardTarget? {
        switch self {
        case .idle: return nil
        case .holding(let target, _), .quitSent(let target, _): return target
        }
    }
}

// MARK: ToyStoredSettingsProviding

extension QuitGuardToy: ToyStoredSettingsProviding {
    /// The hold time and the list live in defaults, so they stay editable while the toy is off.
    static func makeStoredSettingsView() -> AnyView { AnyView(QuitGuardSettingsView()) }
}
