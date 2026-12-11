import Foundation
import TinkerCore

/// Reads and flips the three toggles' underlying preferences: system appearance (Dark Mode) and
/// two Finder defaults (Hide Desktop Icons, Show Hidden Files). All three reads are cheap and
/// synchronous — CFPreferences and `UserDefaults`, never a subprocess — so the menu can call them
/// every time it opens. Writing a Finder preference also relaunches Finder to pick it up, which
/// does run a subprocess (`/usr/bin/killall`) and so happens off the main thread.
enum QuickActionsFinderPrefs {
    private static let finderDomain = "com.apple.finder" as CFString

    /// A fresh read of all three toggles, for the menu to show as it opens.
    static func readState() -> QuickActionsToggleState {
        QuickActionsToggleState(isDarkMode: isDarkMode, hidesDesktopIcons: hidesDesktopIcons,
                                showsHiddenFiles: showsHiddenFiles)
    }

    /// The system's own appearance, from the same `AppleInterfaceStyle` key System Settings
    /// writes: absent means light, "Dark" means dark. Part of the standard search list, so a plain
    /// `UserDefaults` read finds it — no need to name `com.apple.finder` or any other domain.
    static var isDarkMode: Bool {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }

    /// `CreateDesktop`'s absence means true (icons shown), so "hidden" is only the explicit false.
    static var hidesDesktopIcons: Bool { readBool("CreateDesktop") == false }

    static var showsHiddenFiles: Bool { readBool("AppleShowAllFiles") ?? false }

    /// Sets whether desktop icons are hidden and relaunches Finder, off the main thread.
    static func setDesktopIconsHidden(_ hidden: Bool, completion: @escaping () -> Void) {
        CFPreferencesSetAppValue("CreateDesktop" as CFString, NSNumber(value: !hidden), finderDomain)
        CFPreferencesAppSynchronize(finderDomain)
        relaunchFinder(completion: completion)
    }

    static func toggleHideDesktopIcons(completion: @escaping () -> Void) {
        setDesktopIconsHidden(!hidesDesktopIcons, completion: completion)
    }

    /// Sets whether every Finder window shows dot-files and relaunches Finder, off the main thread.
    static func setShowHiddenFiles(_ show: Bool, completion: @escaping () -> Void) {
        CFPreferencesSetAppValue("AppleShowAllFiles" as CFString, NSNumber(value: show), finderDomain)
        CFPreferencesAppSynchronize(finderDomain)
        relaunchFinder(completion: completion)
    }

    static func toggleShowHiddenFiles(completion: @escaping () -> Void) {
        setShowHiddenFiles(!showsHiddenFiles, completion: completion)
    }

    /// `killall Finder` is a subprocess: `ScriptRunner`'s contract keeps it off the main thread,
    /// even though it normally returns in well under a second.
    private static func relaunchFinder(completion: @escaping () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            _ = ScriptRunner.runProgram("/usr/bin/killall", ["Finder"])
            Task { @MainActor in completion() }
        }
    }

    /// Reads a Finder boolean preference, accepting both a real boolean and the legacy "YES"/"NO"
    /// string form some tools still write. Nil when absent or unrecognised.
    private static func readBool(_ key: String) -> Bool? {
        guard let value = CFPreferencesCopyAppValue(key as CFString, finderDomain) else { return nil }
        if let number = value as? NSNumber { return number.boolValue }
        if let string = value as? String {
            return string.caseInsensitiveCompare("YES") == .orderedSame || string == "1"
                || string.caseInsensitiveCompare("true") == .orderedSame
        }
        return nil
    }
}
