import CoreGraphics
import Foundation

// The picker's pure half: which key does what, where the panel goes, and the words Clipboard
// History shows outside Settings.

/// What a key in the picker means. The panel asks this before its search field sees the key, so
/// the field keeps every other key for typing.
public enum ClipboardPickerCommand: Equatable, Sendable {
    case moveUp, moveDown
    case paste, pastePlain
    /// ⌘1…⌘9: the row at this 0-based position.
    case quickPaste(Int)
    case togglePin
    case delete
    case close
}

public enum ClipboardPickerKeys {
    // kVK_* values (Carbon's Events.h): TinkerCore doesn't import Carbon.
    private static let numberKeys: [UInt16: Int] = [18: 0, 19: 1, 20: 2, 21: 3, 23: 4, 22: 5, 26: 6, 28: 7, 25: 8]

    /// Nil for a key the picker leaves to the search field.
    public static func command(keyCode: UInt16, modifiers: KeyCombo.Modifiers) -> ClipboardPickerCommand? {
        let mods = modifiers
        switch keyCode {
        case 126 where mods.isEmpty: return .moveUp           // ↑
        case 125 where mods.isEmpty: return .moveDown         // ↓
        case 35 where mods == [.control]: return .moveUp      // ⌃P, as in any text field
        case 45 where mods == [.control]: return .moveDown    // ⌃N
        case 36, 76:                                          // Return, Enter
            if mods.isEmpty || mods == [.shift] { return .paste }
            if mods == [.option] { return .pastePlain }
            return nil
        case 53 where mods.isEmpty: return .close             // Esc
        case 35 where mods == [.command]: return .togglePin   // ⌘P
        case 51 where mods == [.command], 117 where mods == [.command]: return .delete  // ⌘⌫, ⌘⌦
        default:
            if mods == [.command], let index = numberKeys[keyCode] { return .quickPaste(index) }
            return nil
        }
    }

    /// The selection after ↑ or ↓ over `count` rows: stops at the ends rather than wrapping, so
    /// holding the key lands on the last row instead of circling. Nil selection starts at the top.
    public static func moved(_ selection: Int?, by delta: Int, count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard let selection else { return 0 }
        return min(max(selection + delta, 0), count - 1)
    }
}

public enum ClipboardPickerLayout {
    public static let margin: CGFloat = 8

    /// Where the panel goes: its top-left a little below and left of the pointer (so the search
    /// field sits under it), kept `margin` inside the screen's visible frame. Global AppKit
    /// coordinates, y up.
    public static func frame(size: CGSize, pointer: CGPoint, in visible: CGRect) -> CGRect {
        var x = pointer.x - 24
        var y = pointer.y + 12 - size.height
        let maxX = visible.maxX - margin - size.width
        let minX = visible.minX + margin
        let maxY = visible.maxY - margin - size.height
        let minY = visible.minY + margin
        // A panel taller than the screen keeps its top, so the search field stays reachable.
        x = min(max(x, minX), max(minX, maxX))
        y = min(max(y, minY), maxY)
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }
}

public enum ClipboardText {
    public struct HUD: Equatable, Sendable {
        public let symbol: String
        public let title: String
        public let subtitle: String?
        public init(symbol: String, title: String, subtitle: String? = nil) {
            self.symbol = symbol; self.title = title; self.subtitle = subtitle
        }
    }

    /// An item is on the pasteboard but couldn't be pasted for you: Accessibility is off, so Tinker
    /// can't press ⌘V. The wording Dictation uses for the same thing (`PermissionNotice`).
    public static let copiedNeedsPaste = HUD(symbol: PermissionNotice.copiedInstead.symbol,
                                             title: PermissionNotice.copiedInstead.title,
                                             subtitle: PermissionNotice.copiedInstead.subtitle)

    public static let copied = HUD(symbol: "doc.on.clipboard", title: "Copied")

    public static let paused = HUD(symbol: "pause.circle", title: "Clipboard History Paused",
                                   subtitle: "New copies aren't recorded")
    public static let resumed = HUD(symbol: "doc.on.clipboard", title: "Clipboard History Resumed")

    public static let couldNotCopy = HUD(symbol: "exclamationmark.triangle", title: "Couldn't Copy",
                                         subtitle: "The saved picture is gone")

    public static func cleared(count: Int) -> HUD {
        HUD(symbol: "trash", title: "History Cleared", subtitle: "\(count) item\(count == 1 ? "" : "s") removed")
    }

    /// The Clear History… alert.
    public static func clearPrompt(count: Int, pinned: Int) -> (title: String, message: String) {
        let title = "Clear clipboard history?"
        var message = "This removes \(count) item\(count == 1 ? "" : "s") and can't be undone."
        if pinned > 0 { message += " \(pinned) pinned \(pinned == 1 ? "item is" : "items are") included." }
        return (title, message)
    }

    /// The Tinker menu's status row for Clipboard History, while it is on but recording nothing:
    /// macOS won't let Tinker read the clipboard (click: the toy's page in Settings, which says what
    /// to allow), or
    /// recording is paused (click: resume). Being blocked comes first, since resuming would not
    /// record anything either. Nil while it records.
    public enum MenuStatus: Equatable, Sendable {
        case blocked, paused

        public var title: String {
            switch self {
            case .blocked: return "Clipboard history can't read the clipboard — click to fix"
            case .paused: return "Clipboard history paused — click to resume"
            }
        }
    }

    public static func menuStatus(access: ClipboardAccessState, paused: Bool) -> MenuStatus? {
        if !access.canRead { return .blocked }
        return paused ? .paused : nil
    }

    /// The one greyed line in the menu's Recent Copies submenu when there is nothing to list.
    public static func emptyMenu(access: ClipboardAccessState, paused: Bool) -> String {
        if !access.canRead { return "Nothing Recorded" }
        return paused ? "Recording Is Paused" : "Nothing Copied Yet"
    }

    /// The picker's empty states.
    public static func emptyPicker(query: String, access: ClipboardAccessState, paused: Bool) -> (title: String, detail: String) {
        if !access.canRead {
            return ("Tinker can't read the clipboard", "Allow it in Clipboard History's Settings.")
        }
        if !query.trimmingCharacters(in: .whitespaces).isEmpty { return ("No matches", "Nothing copied matches “\(query)”.") }
        if paused { return ("Recording is paused", "Resume it from the Tinker menu.") }
        return ("Nothing copied yet", "What you copy appears here.")
    }
}

/// The shortcut preset Settings' "Use Recommended Shortcuts" binds.
public enum ClipboardShortcuts {
    public static let showID = "show"

    /// ⌃⌘V: ⌘V and ⇧⌘V are Paste and Paste and Match Style, ⌥⌘V is Finder's Move Item Here, so
    /// adding ⌃ to ⌘ keeps the V that means paste without taking one of those.
    public static let recommendedShow = KeyCombo(keyCode: 9, modifiers: [.control, .command])

    public static let recommended = [ShortcutPreset.Entry(shortcutId: showID, key: recommendedShow)]
}
