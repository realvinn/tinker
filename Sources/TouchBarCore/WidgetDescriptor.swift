import Foundation

/// Which palette group a widget appears under in the editor's "Add item" catalog.
public enum WidgetGroup: String, Equatable, CaseIterable {
    case musicAndMedia = "Music & media"
    case buttons = "Buttons"
    case appSpecific = "App-specific"
    case info = "Info"
    case toys = "Tinker toys"
    case layout = "Layout"
}

/// Everything the app needs to know about ONE widget type, in one place.
///
/// This replaces a fan-out of per-type `switch` statements spread across six files. Nine of those
/// switches carried a `default:` clause, so a newly added type silently inherited a fallback
/// (no options UI, not fill-capable, centre-aligned) instead of failing to compile — the bug class
/// this type exists to make impossible: a descriptor must state every value explicitly.
///
/// Pure data — no AppKit. Constructing the concrete `NSTouchBarItem` stays in the app layer.
public struct WidgetDescriptor: Equatable {
    /// Stable wire name, identical to `ItemType.identifierSuffix` (e.g. "clockBattery").
    public let typeID: String
    /// Editor catalog label, e.g. "Clock + battery".
    public let name: String
    /// One-line catalog description.
    public let blurb: String
    /// Palette group; nil for types that are not user-addable (e.g. `unknown`).
    public let group: WidgetGroup?
    /// Row label in the editor's item list (historically distinct from `name`). A closure
    /// because five types render their payload into the label (e.g. a button shows its title,
    /// `clock`/`spacer` interpolate their format/size, `unknown` echoes the unrecognised name) —
    /// a flat `String` cannot express that.
    public let displayName: (Item) -> String
    /// Default alignment when added from the catalog.
    public let defaultAlign: Alignment
    /// Can absorb leftover bar width (the flexible centre widgets). Payload-dependent for
    /// `button` (`!title.isEmpty`, and an icon overrides text to a fixed square), hence a closure.
    public let isFillCapable: (Item) -> Bool
    /// Fill weight applied when the item is added, when fill-capable.
    public let defaultWeight: Double?
    /// Accepts an explicit pinned width from the editor's size picker.
    public let supportsPinnedWidth: Bool
    /// Draws the shared pill background (false for bare-canvas widgets like the visualizer).
    public let hasChip: Bool
    /// Exposes tap/hold action editors — false for widgets with hard-wired behaviour.
    public let supportsActions: Bool
    /// Exposes the Advanced background-colour field.
    public let supportsBackground: Bool
    /// Approximate on-bar width used by the editor's to-scale preview.
    public let previewWidth: (Item) -> CGFloat

    public init(
        typeID: String, name: String, blurb: String, group: WidgetGroup?,
        displayName: @escaping (Item) -> String, defaultAlign: Alignment,
        isFillCapable: @escaping (Item) -> Bool, defaultWeight: Double?, supportsPinnedWidth: Bool,
        hasChip: Bool, supportsActions: Bool, supportsBackground: Bool,
        previewWidth: @escaping (Item) -> CGFloat
    ) {
        self.typeID = typeID; self.name = name; self.blurb = blurb; self.group = group
        self.displayName = displayName; self.defaultAlign = defaultAlign
        self.isFillCapable = isFillCapable; self.defaultWeight = defaultWeight
        self.supportsPinnedWidth = supportsPinnedWidth; self.hasChip = hasChip
        self.supportsActions = supportsActions; self.supportsBackground = supportsBackground
        self.previewWidth = previewWidth
    }

    /// Closures make the type non-synthesizable-Equatable; identity is the type name.
    public static func == (a: WidgetDescriptor, b: WidgetDescriptor) -> Bool { a.typeID == b.typeID }
}
