import Foundation
import TouchBarCore

/// The bundled template icons, discovered from the app bundle so menus stay in sync with
/// Resources/icons (empty when running the bare binary, which has no bundle resources).
enum TemplateIcons {
    static let names: [String] = {
        let urls = Bundle.main.urls(forResourcesWithExtension: "svg", subdirectory: "icons") ?? []
        return urls.map { $0.deletingPathExtension().lastPathComponent }.sorted()
    }()
}

/// Friendly, human-readable identity for every widget type: a name, a one-line description of
/// what it does on the bar, and the grouped catalog the "+ Add item" popover shows. The editor
/// speaks these names everywhere; the raw config keys stay in Core.
enum ItemCatalog {
    /// Delegates to `WidgetRegistry`. `.unknown` is special-cased: the registry's `unknown`
    /// descriptor carries a fixed catalog label ("Unknown"), but this function is also used to
    /// label an *existing* unrecognised item in the editor header/tile — where showing the
    /// item's actual unrecognised wire type name (not the generic word "Unknown") is the whole
    /// point, so that case is preserved verbatim rather than routed through the descriptor.
    static func name(_ type: ItemType) -> String {
        if case .unknown(let n) = type { return n }
        return WidgetRegistry.descriptor(for: type)?.name ?? type.identifierSuffix
    }

    /// Delegates to `WidgetRegistry`; an unrecognised type falls back to unknown's blurb.
    static func blurb(_ type: ItemType) -> String {
        WidgetRegistry.descriptor(for: type)?.blurb
            ?? "An item this version doesn't recognise (kept safe in your config)"
    }

    /// The "+ Add item" catalog: groups of (name, template payload). Templates carry sensible
    /// starting values; `EditorModel.append` picks alignment and fill defaults.
    ///
    /// NOT rebuilt from `WidgetRegistry.all` (Spec 7 Phase 3a Task 3 leaves this one alone,
    /// deliberately): `WidgetDescriptor` has no field carrying a full templated `ItemType` with
    /// its default payload (e.g. `.button(title: "new")`, `.spacer(size: .small)`) — only
    /// `typeID: String`. Inventing one wasn't in scope; see the Task 3 report for detail. This
    /// literal's group order and per-group entry order already match `WidgetRegistry.all`'s
    /// grouping by `WidgetGroup`, so a future pass can add that field and delete this table.
    static let groups: [(title: String, entries: [ItemType])] = [
        ("Music & media", [
            .nowPlaying(maxLength: 30, controls: false),
            .albumArt(sourcePin: .nudge, swapGesture: .tap),
            .visualizer(bars: 16, realtime: false, sensitivity: 0.5),
            .mediaControls,
            .volumeSlider,
            .muteToggle,
        ]),
        ("Buttons", [
            .button(title: "new"),
            .appSwap(apps: []),
            .shellButton(script: .inline("date +%H:%M"), interval: 60),
            .escape,
        ]),
        ("App-specific", [
            .chromeControl,
            .terminalColor,
            .zedControl,
            .desktopControl,
        ]),
        ("Info", [
            .clockBattery(format: "HH:mm"),
            .clock(format: "HH:mm"),
            .battery,
        ]),
        // Each needs its toy switched on in Settings (the blurb says which); until then it is
        // dimmed on the bar and a tap says so.
        (WidgetGroup.toys.rawValue, [
            .outputDevice(showName: false),
            .micMute,
            .keepAwake,
            .frontAppVolume,
            .systemStats(readings: StatsLayout.defaultReadings, interval: StatsLayout.defaultInterval),
            .agentUsage(agent: "auto"),
            .dictation,
        ]),
        ("Layout", [
            .spacer(size: .small),
        ]),
    ]
}
