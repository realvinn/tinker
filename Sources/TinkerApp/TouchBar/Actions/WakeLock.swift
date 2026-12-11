import Foundation
import Observation
import os
import TinkerCore
import TouchBarCore

/// A system-wide keep-awake toggle that controls **lid-close sleep** via `pmset -a disablesleep`.
///
/// This used to hold an IOKit `kIOPMAssertionTypePreventUserIdleDisplaySleep` assertion (what
/// `caffeinate -d` does), but that only prevents *idle* sleep. Closing the lid sleeps the Mac
/// regardless — no IOKit assertion overrides clamshell sleep. `pmset -a disablesleep 1`/`0` is the
/// actual mechanism for "closing the lid must not sleep the machine".
///
/// State is read from the system, not tracked as a private flag: `SleepDisabled` is a system-wide
/// setting that persists across app launches and can be changed by other tools (or the user, via
/// Terminal), so an in-process `Bool` would silently drift from reality. `isActive` is a cache of
/// the last `pmset -g` read, refreshed after every toggle and whenever the Terminal menu (where the
/// button lives) is rebuilt.
///
/// Reading (`pmset -g`) needs no privilege and is fast. Writing (`pmset -a disablesleep`) needs
/// root, so it runs via AppleScript's `with administrator privileges`, which pops a native auth
/// dialog (with a line saying what Tinker is about to change) that can sit there for minutes (it gets `promptTimeout`, not ScriptRunner's 15 s, after
/// which its osascript was killed under a user still typing). `toggle(completion:)` therefore does
/// all of this on a background queue and reports the new, re-read state back on the main actor —
/// it never blocks the caller. If the user cancels the dialog (or it times out), the AppleScript fails,
/// nothing changes system-side, and the completion reports the real (unchanged) state rather than
/// assuming the toggle worked.
///
/// A singleton, not tied to any menu/bar instance: the Touch Bar is rebuilt constantly, but the
/// cached state should persist across rebuilds until the next explicit refresh. `@Observable`, so
/// Keep Awake's Settings page follows a change made from the Touch Bar while it shows, and the
/// Touch Bar button follows one made in Settings.
///
/// The optional sudoers rule (`LidSleepSudoers`) lets both `pmset` commands run through `sudo -n`
/// without a password. Keep Awake's Settings adds or removes it, behind one administrator prompt,
/// and shows whether it is in place (`isPasswordless`, checked with `sudo -n -l`, which never
/// prompts).
///
/// Idle sleep is the Keep Awake toy's job (`KeepAwakeEngine`: timed, per-app and on-power
/// sessions through IOKit assertions, no privilege). The two don't overlap: an assertion can't
/// stop lid-close sleep, and this has no idle mode, so nothing routes between them. Keep Awake's
/// Settings page shows this switch too (read and toggled through `shared`), so it is reachable
/// without a Touch Bar, or with the lid already closed and the bar dark.
@MainActor
@Observable
final class WakeLock {
    static let shared = WakeLock()

    /// How long an administrator prompt may wait for the user before its osascript is killed.
    /// ScriptRunner's 15 s default is for scripts nobody waits on; typing a password takes longer.
    private nonisolated static let promptTimeout: TimeInterval = 300
    private static let log = Logger(subsystem: "dev.tinker.app", category: "keep-awake")

    private(set) var isActive = false
    /// Whether a sudoers rule lets the switch change without a password; nil until
    /// `refreshPasswordless` has asked.
    private(set) var isPasswordless: Bool?
    @ObservationIgnored private let queue = DispatchQueue(label: "dev.tinker.touchbar.wakelock")

    private init() {
        refresh()
    }

    /// Re-reads `SleepDisabled` from `pmset -g` on a background queue and updates the cached
    /// `isActive` on the main actor when done. Call whenever the state might have drifted out from
    /// under the cache — e.g. when the Terminal menu (which shows the button) is (re)built.
    func refresh(completion: ((Bool) -> Void)? = nil) {
        queue.async { [weak self] in
            let state = Self.readSleepDisabled()
            Task { @MainActor in
                self?.isActive = state
                completion?(state)
            }
        }
    }

    /// Flips lid-close-sleep behavior via a privileged `pmset -a disablesleep` and reports the new,
    /// re-read state on the main actor. Runs entirely on a background queue so the (potentially
    /// indefinite) authentication dialog never blocks the caller/main thread.
    func toggle(completion: @escaping (Bool) -> Void) {
        let target = isActive ? 0 : 1
        queue.async { [weak self] in
            // Try the silent route first. `sudo -n` never prompts: it succeeds only if a sudoers
            // rule grants this exact command passwordless, and fails immediately otherwise. So a
            // user who has installed the optional rule (see the class doc) never sees a dialog,
            // and everyone else falls straight through to the authentication prompt below.
            //
            // Failure of either route (no rule, auth cancelled, wrong password) leaves the system
            // untouched — the state is re-read rather than assumed, so the button cannot end up
            // showing a change that did not happen.
            let disable = target == 1
            let silent = ScriptRunner.runProgram("/usr/bin/sudo", LidSleepSudoers.silentArguments(disableSleep: disable))
            if silent?.status != 0 {
                _ = ScriptRunner.runAppleScript(
                    LidSleepSudoers.privileged(LidSleepSudoers.command(disableSleep: disable),
                                               prompt: LidSleepSudoers.prompt(disableSleep: disable)),
                    timeout: Self.promptTimeout, label: "pmset disablesleep")
            }
            let state = Self.readSleepDisabled()
            Task { @MainActor in
                self?.isActive = state
                completion(state)
            }
        }
    }

    /// Asks sudo, without prompting, whether the sudoers rule is in place, and updates
    /// `isPasswordless` on the main actor.
    func refreshPasswordless(completion: ((Bool) -> Void)? = nil) {
        queue.async { [weak self] in
            let state = Self.readPasswordless()
            Task { @MainActor in
                self?.isPasswordless = state
                completion?(state)
            }
        }
    }

    /// Adds (`true`) or removes the sudoers rule behind the administrator prompt, then re-checks
    /// and reports whether it is in place: a cancelled prompt changes nothing. Removing only takes
    /// out Tinker's own file, so a rule added some other way stays (and the check still finds it).
    func setPasswordless(_ passwordless: Bool, completion: @escaping (Bool) -> Void) {
        let script = passwordless ? LidSleepSudoers.installScript(forUser: NSUserName()) : LidSleepSudoers.removeScript
        let prompt = passwordless ? LidSleepSudoers.installPrompt : LidSleepSudoers.removePrompt
        queue.async { [weak self] in
            if let script {
                _ = ScriptRunner.runAppleScript(LidSleepSudoers.privileged(script, prompt: prompt),
                                                timeout: Self.promptTimeout, label: "sudoers rule")
            }
            let state = Self.readPasswordless()
            Task { @MainActor in
                Self.log.notice("lid-closed switch \(state ? "changes without a password" : "asks for a password", privacy: .public) after \(passwordless ? "adding" : "removing", privacy: .public) the sudoers rule")
                self?.isPasswordless = state
                completion(state)
            }
        }
    }

    /// Whether this account's short name can be written into the rule (see `LidSleepSudoers`).
    static var canAddPasswordlessRule: Bool { LidSleepSudoers.rule(forUser: NSUserName()) != nil }

    /// Asks sudo, never prompting, whether both commands may run without a password.
    private nonisolated static func readPasswordless() -> Bool {
        [false, true].allSatisfy {
            ScriptRunner.runProgram("/usr/bin/sudo", LidSleepSudoers.checkArguments(disableSleep: $0))?.status == 0
        }
    }

    /// Runs `pmset -g` and looks for a `SleepDisabled` line ending in `1`. No privilege required.
    /// `nonisolated` so it can run directly on a background queue despite `WakeLock` being
    /// `@MainActor` — it touches no instance state.
    private nonisolated static func readSleepDisabled() -> Bool {
        let output = ScriptRunner.runProgram("/usr/bin/pmset", ["-g"])?.output ?? ""
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("SleepDisabled") else { continue }
            return trimmed.hasSuffix("1")
        }
        return false
    }
}
