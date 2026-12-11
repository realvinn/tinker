import Foundation

/// One of Quick Actions' one-press system switches, in the order its menu and Settings list them.
/// Each is also a `ToyShortcutSpec` id (see `QuickActionsToy.descriptor`), declared with no
/// default key: every shortcut here starts unbound, so nothing is claimed until the user picks one.
public enum QuickActionsAction: String, CaseIterable, Sendable {
    case darkMode, hideDesktopIcons, showHiddenFiles, emptyTrash, lockScreen, sleepDisplays,
         pasteAsPlainText, cleanLink

    /// The three that show a checkmark for their current state instead of just running once.
    public var isToggle: Bool {
        switch self {
        case .darkMode, .hideDesktopIcons, .showHiddenFiles: return true
        case .emptyTrash, .lockScreen, .sleepDisplays, .pasteAsPlainText, .cleanLink: return false
        }
    }

    /// The menu item's title. A toggle's own checkmark says whether it's on, the way Keep Awake's
    /// "Keep Display On" does, so the title never repeats the state in words; "Empty Trash…" gets
    /// the ellipsis other toys use for an item that opens more UI (here, a confirmation).
    public var menuTitle: String {
        switch self {
        case .darkMode: return "Dark Mode"
        case .hideDesktopIcons: return "Hide Desktop Icons"
        case .showHiddenFiles: return "Show Hidden Files"
        case .emptyTrash: return "Empty Trash…"
        case .lockScreen: return "Lock Screen"
        case .sleepDisplays: return "Sleep Displays"
        case .pasteAsPlainText: return "Paste as Plain Text"
        case .cleanLink: return "Clean Link on Clipboard"
        }
    }

    /// The `ToyShortcutSpec` title: what Settings' Shortcuts section and its recorder call this
    /// action. A toy's own text may never print the key itself, so this names the action, not a
    /// binding. A row label, so sentence case, like Keep Awake's "Start/stop keeping awake".
    public var shortcutTitle: String {
        switch self {
        case .darkMode: return "Toggle dark mode"
        case .hideDesktopIcons: return "Show or hide desktop icons"
        case .showHiddenFiles: return "Show or hide hidden files"
        case .emptyTrash: return "Empty the Trash"
        case .lockScreen: return "Lock the screen"
        case .sleepDisplays: return "Put the displays to sleep"
        case .pasteAsPlainText: return "Paste the clipboard as plain text"
        case .cleanLink: return "Clean the link on the clipboard"
        }
    }

    /// One line under the action's name on the Settings page.
    public var settingsDescription: String {
        switch self {
        case .darkMode:
            return "Switches between light and dark appearance. Asks to control System Events the first time."
        case .hideDesktopIcons:
            return "Hides every icon on the desktop, without moving or deleting anything."
        case .showHiddenFiles:
            return "Shows files whose name starts with a dot, in every Finder window."
        case .emptyTrash:
            return "Asks Finder how many items are in the Trash, confirms, then empties it."
        case .lockScreen:
            return "Locks the screen at once, the way ⌃⌘Q does."
        case .sleepDisplays:
            return "Turns the displays off without putting the Mac itself to sleep."
        case .pasteAsPlainText:
            return "Pastes the clipboard's text into the frontmost app, stripped of its formatting. Needs Accessibility."
        case .cleanLink:
            return "Removes tracking parameters from a link on the clipboard and unwraps redirect links."
        }
    }

    /// An SF Symbol for the Settings list; the menu itself stays icon-less, like other toys'
    /// submenus.
    public var symbol: String {
        switch self {
        case .darkMode: return "circle.lefthalf.filled"
        case .hideDesktopIcons: return "desktopcomputer"
        case .showHiddenFiles: return "eye"
        case .emptyTrash: return "trash"
        case .lockScreen: return "lock.fill"
        case .sleepDisplays: return "moon.zzz.fill"
        case .pasteAsPlainText: return "doc.plaintext"
        case .cleanLink: return "link"
        }
    }
}

/// The three toggles' live state, read cheaply (CFPreferences, system appearance) whenever the
/// menu opens: no listener, and nothing is kept between reads.
public struct QuickActionsToggleState: Equatable, Sendable {
    public var isDarkMode: Bool
    public var hidesDesktopIcons: Bool
    public var showsHiddenFiles: Bool

    public init(isDarkMode: Bool, hidesDesktopIcons: Bool, showsHiddenFiles: Bool) {
        self.isDarkMode = isDarkMode
        self.hidesDesktopIcons = hidesDesktopIcons
        self.showsHiddenFiles = showsHiddenFiles
    }

    /// Whether `action`'s checkmark should be on. Always false for a one-shot action.
    public func isOn(_ action: QuickActionsAction) -> Bool {
        switch action {
        case .darkMode: return isDarkMode
        case .hideDesktopIcons: return hidesDesktopIcons
        case .showHiddenFiles: return showsHiddenFiles
        case .emptyTrash, .lockScreen, .sleepDisplays, .pasteAsPlainText, .cleanLink: return false
        }
    }
}
