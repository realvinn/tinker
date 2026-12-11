import Foundation

/// Every string Quick Actions shows outside its menu and Settings copy (`QuickActionsAction`
/// carries those), so the tests pin them: the shortcut's HUD feedback, shown only for a surprise or
/// a failure (the menu's own checkmark, or the visible effect, is feedback enough otherwise), and
/// the Empty Trash confirmation. Mirrors `KeepAwakeText`.
public enum QuickActionsText {
    /// What a HUD shows for a Quick Actions event. The factory methods below live on `HUD` itself
    /// (not on `QuickActionsText`), so a call site that already knows it wants a `HUD` can write
    /// `.linkCleaned(removedCount: 3)` rather than spelling out the type.
    public struct HUD: Equatable, Sendable {
        public let symbol: String
        public let title: String
        public let subtitle: String?
        public init(symbol: String, title: String, subtitle: String? = nil) {
            self.symbol = symbol; self.title = title; self.subtitle = subtitle
        }
    }

    /// The confirmation alert's text: title asks how many, message warns it can't be undone.
    public static func emptyTrashPrompt(itemCount: Int) -> (title: String, message: String) {
        ("Permanently erase \(itemCount) item\(itemCount == 1 ? "" : "s")?", "You can't undo this.")
    }
}

extension QuickActionsText.HUD {
    // MARK: Clean Link on Clipboard

    /// After cleaning: how many trackers came out (unwrapping a Google redirect counts as one), or
    /// that there was nothing to do — which also covers an empty clipboard and non-URL text, since
    /// either way nothing changed.
    public static func linkCleaned(removedCount: Int) -> Self {
        guard removedCount > 0 else { return Self(symbol: "link", title: "Link Already Clean") }
        return Self(symbol: "link.badge.plus", title: "Link Cleaned",
                   subtitle: "Removed \(removedCount) tracker\(removedCount == 1 ? "" : "s")")
    }

    // MARK: Empty Trash

    public static func trashEmptied(itemCount: Int) -> Self {
        Self(symbol: "trash.slash", title: "Trash Emptied",
            subtitle: "\(itemCount) item\(itemCount == 1 ? "" : "s") removed")
    }

    public static func trashAlreadyEmpty() -> Self {
        Self(symbol: "trash.slash", title: "Nothing to Empty")
    }

    // MARK: Missing permissions

    /// Dark Mode's toggle and Empty Trash's two Finder calls go through AppleScript to System
    /// Events or Finder, which fail silently once Automation is denied. `action` is a short lower-
    /// case verb phrase ("switch appearance"): the HUD's one line has no room for a long one.
    public static func automationNeeded(for action: String) -> Self { Self(.automationNeeded(for: action)) }

    /// Paste as Plain Text and the Lock Screen fallback both post a synthetic key, which needs
    /// Accessibility. Same short lower-case phrasing as `automationNeeded(for:)`.
    public static func accessibilityNeeded(for action: String) -> Self { Self(.accessibilityNeeded(for: action)) }

    /// The wording every toy shares (`PermissionNotice`), as a Quick Actions HUD.
    private init(_ notice: PermissionNotice) {
        self.init(symbol: notice.symbol, title: notice.title, subtitle: notice.subtitle)
    }
}
