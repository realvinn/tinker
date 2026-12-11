import Foundation

/// The single source of truth for what a widget type IS: catalog identity, editor capabilities,
/// and preview sizing — one `WidgetDescriptor` per `ItemType` case.
///
/// Every value here is transcribed from the switch statement that used to own it (see each
/// descriptor's inline source comment). `displayName` reproduces `EditorRow.displayName`
/// exactly, including the five cases that render the item's payload (`button`'s title,
/// `clock`/`spacer`'s format/size, `visualizer`'s realtime flag, `unknown`'s wire name) — see
/// `WidgetRegistryTests` for the equivalence proof.
///
/// Each descriptor is a separate top-level constant (rather than one big array literal) because
/// the Swift type checker chokes on a 19-element array of memberwise inits with trailing
/// closures — splitting it keeps every expression small enough to type-check quickly.
public enum WidgetRegistry {

    // MARK: Music & media

    private static let nowPlaying = WidgetDescriptor(
        typeID: "nowPlaying",
        name: "Now playing",
        blurb: "Current song or video · tap plays/pauses · swipe skips · hold scrubs",
        group: .musicAndMedia,
        displayName: { _ in "now playing" },
        defaultAlign: .center,
        isFillCapable: { _ in true },
        defaultWeight: 2,
        supportsPinnedWidth: false,
        hasChip: false,
        supportsActions: false,
        supportsBackground: false,
        previewWidth: { _ in 160 }
    )

    private static let albumArt = WidgetDescriptor(
        typeID: "albumArt",
        name: "Album art",
        blurb: "Album cover of the current song · tap swaps source",
        group: .musicAndMedia,
        displayName: { _ in "album art" },
        defaultAlign: .center,
        isFillCapable: { _ in false },
        defaultWeight: nil,
        supportsPinnedWidth: false,
        hasChip: false,
        supportsActions: false,
        supportsBackground: false,
        previewWidth: { _ in 36 }
    )

    private static let visualizer = WidgetDescriptor(
        typeID: "visualizer",
        name: "Audio visualizer",
        blurb: "Dances to whatever is playing · tap to switch looks (bars / wave / spectrogram)",
        group: .musicAndMedia,
        displayName: { item in
            guard case .visualizer(_, let realtime, _) = item.type else { return "visualiser" }
            return realtime ? "visualiser (realtime)" : "visualiser"
        },
        defaultAlign: .center,
        isFillCapable: { _ in true },
        defaultWeight: 1,
        supportsPinnedWidth: false,
        hasChip: false,
        supportsActions: false,
        supportsBackground: false,
        previewWidth: { _ in 120 }
    )

    private static let mediaControls = WidgetDescriptor(
        typeID: "mediaControls",
        name: "Media keys",
        blurb: "Previous · play/pause · next buttons",
        group: .musicAndMedia,
        displayName: { _ in "media controls" },
        defaultAlign: .center,
        isFillCapable: { _ in false },
        defaultWeight: nil,
        supportsPinnedWidth: false,
        hasChip: true,
        supportsActions: false,
        supportsBackground: false,
        previewWidth: { _ in 108 }
    )

    private static let volumeSlider = WidgetDescriptor(
        typeID: "volumeSlider",
        name: "Volume slider",
        blurb: "Drag to change the volume",
        group: .musicAndMedia,
        displayName: { _ in "volume slider" },
        defaultAlign: .center,
        isFillCapable: { _ in true },
        defaultWeight: nil,
        supportsPinnedWidth: true,
        hasChip: true,
        supportsActions: false,
        supportsBackground: false,
        previewWidth: { item in previewPinnedWidth(item).map { CGFloat($0) } ?? 120 }
    )

    private static let muteToggle = WidgetDescriptor(
        typeID: "muteToggle",
        name: "Mute button",
        blurb: "Tap to mute / unmute; hold and slide to change the volume",
        group: .musicAndMedia,
        displayName: { _ in "mute toggle" },
        defaultAlign: .center,
        isFillCapable: { _ in false },
        defaultWeight: nil,
        supportsPinnedWidth: false,
        hasChip: true,
        supportsActions: false,
        supportsBackground: false,
        previewWidth: { _ in 36 }
    )

    // MARK: Buttons

    private static let button = WidgetDescriptor(
        typeID: "button",
        name: "Button",
        blurb: "Runs an action when tapped — give it an icon or a title",
        group: .buttons,
        displayName: { item in
            guard case .button(let title) = item.type else { return "button" }
            return title.isEmpty ? "button" : title
        },
        defaultAlign: .center,
        isFillCapable: { item in
            guard case .button(let title) = item.type else { return false }
            return item.icon == nil && !title.isEmpty
        },
        defaultWeight: nil,
        supportsPinnedWidth: true,
        hasChip: true,
        supportsActions: true,
        supportsBackground: true,
        previewWidth: { item in
            if let w = previewPinnedWidth(item) { return CGFloat(w) }
            if item.icon != nil { return 36 }
            guard case .button(let title) = item.type else { return 40 }
            return CGFloat(max(40, Double(title.count) * 8 + 22))
        }
    )

    private static let appSwap = WidgetDescriptor(
        typeID: "appSwap",
        name: "App launcher",
        blurb: "Tap opens the app · hold swaps to the next app in your list",
        group: .buttons,
        displayName: { _ in "app swap" },
        defaultAlign: .center,
        isFillCapable: { _ in false },
        defaultWeight: nil,
        supportsPinnedWidth: false,
        hasChip: true,
        supportsActions: false,
        supportsBackground: false,
        previewWidth: { _ in 36 }
    )

    private static let shellButton = WidgetDescriptor(
        typeID: "shellButton",
        name: "Script output",
        blurb: "Shows a shell script's output, refreshed on a timer",
        group: .buttons,
        displayName: { _ in "shell button" },
        defaultAlign: .center,
        isFillCapable: { _ in true },
        defaultWeight: nil,
        supportsPinnedWidth: true,
        hasChip: true,
        supportsActions: true,
        supportsBackground: true,
        previewWidth: { item in previewPinnedWidth(item).map { CGFloat($0) } ?? 70 }
    )

    private static let escape = WidgetDescriptor(
        typeID: "escape",
        name: "Esc key",
        blurb: "The standard escape key",
        group: .buttons,
        displayName: { _ in "escape" },
        defaultAlign: .left,
        isFillCapable: { _ in false },
        defaultWeight: nil,
        supportsPinnedWidth: true,
        hasChip: true,
        supportsActions: false,
        supportsBackground: false,
        previewWidth: { item in previewPinnedWidth(item).map { CGFloat($0) } ?? 44 }
    )

    // MARK: App-specific

    private static let chromeControl = WidgetDescriptor(
        typeID: "chromeControl",
        name: "Chrome controls",
        blurb: "Only shows in Chrome · tap shows/hides Chrome · hold + drag switches tabs (drag fast for windows)",
        group: .appSpecific,
        displayName: { _ in "chrome control" },
        defaultAlign: .center,
        isFillCapable: { _ in false },
        defaultWeight: nil,
        supportsPinnedWidth: false,
        hasChip: true,
        supportsActions: false,
        supportsBackground: false,
        previewWidth: { _ in 36 }
    )

    private static let terminalColor = WidgetDescriptor(
        typeID: "terminalColor",
        name: "Terminal button",
        blurb: "Only shows in Terminal · tap opens the Terminal colour menu",
        group: .appSpecific,
        displayName: { _ in "terminal colour" },
        defaultAlign: .center,
        isFillCapable: { _ in false },
        defaultWeight: nil,
        supportsPinnedWidth: false,
        hasChip: true,
        supportsActions: false,
        supportsBackground: false,
        previewWidth: { _ in 36 }
    )

    private static let zedControl = WidgetDescriptor(
        typeID: "zedControl",
        name: "Zed button",
        blurb: "Only shows in Zed · tap runs the venv activate/create shortcut",
        group: .appSpecific,
        displayName: { _ in "zed control" },
        defaultAlign: .center,
        isFillCapable: { _ in false },
        defaultWeight: nil,
        supportsPinnedWidth: false,
        hasChip: true,
        supportsActions: false,
        supportsBackground: false,
        previewWidth: { _ in 36 }
    )

    private static let desktopControl = WidgetDescriptor(
        typeID: "desktopControl",
        name: "Desktop button",
        blurb: "Only shows outside Chrome, Terminal & Zed · tap shows the desktop · hold opens Mission Control",
        group: .appSpecific,
        displayName: { _ in "desktop control" },
        defaultAlign: .center,
        isFillCapable: { _ in false },
        defaultWeight: nil,
        supportsPinnedWidth: false,
        hasChip: true,
        supportsActions: false,
        supportsBackground: false,
        previewWidth: { _ in 36 }
    )

    // MARK: Info

    private static let clockBattery = WidgetDescriptor(
        typeID: "clockBattery",
        name: "Clock & battery",
        blurb: "Time and battery in one compact widget",
        group: .info,
        displayName: { _ in "clock + battery" },
        defaultAlign: .center,
        isFillCapable: { _ in false },
        defaultWeight: nil,
        supportsPinnedWidth: false,
        hasChip: false,
        supportsActions: false,
        supportsBackground: false,
        previewWidth: { _ in 96 }
    )

    private static let clock = WidgetDescriptor(
        typeID: "clock",
        name: "Clock",
        blurb: "The time, in a format you choose",
        group: .info,
        displayName: { item in
            guard case .clock(let format) = item.type else { return "clock" }
            return "clock \u{2014} \(format)"
        },
        defaultAlign: .right,
        isFillCapable: { _ in false },
        defaultWeight: nil,
        supportsPinnedWidth: true,
        hasChip: true,
        supportsActions: true,
        supportsBackground: true,
        previewWidth: { item in previewPinnedWidth(item).map { CGFloat($0) } ?? 54 }
    )

    private static let battery = WidgetDescriptor(
        typeID: "battery",
        name: "Battery",
        blurb: "Battery percentage and charging state",
        group: .info,
        displayName: { _ in "battery" },
        defaultAlign: .right,
        isFillCapable: { _ in false },
        defaultWeight: nil,
        supportsPinnedWidth: true,
        hasChip: true,
        supportsActions: true,
        supportsBackground: true,
        previewWidth: { item in previewPinnedWidth(item).map { CGFloat($0) } ?? 44 }
    )

    // MARK: Tinker toys
    //
    // Each shows what a toy knows and works only while that toy is on. None draws the shared chip
    // fill (it is clear anyway) or takes a tap/hold action: the behaviour is the toy's.

    private static func toyWidget(
        _ typeID: String, name: String, blurb: String, align: Alignment = .center,
        supportsPinnedWidth: Bool = false, previewWidth: @escaping (Item) -> CGFloat
    ) -> WidgetDescriptor {
        WidgetDescriptor(
            typeID: typeID, name: name, blurb: blurb, group: .toys,
            displayName: { _ in name.lowercased() },
            defaultAlign: align, isFillCapable: { _ in false }, defaultWeight: nil,
            supportsPinnedWidth: supportsPinnedWidth, hasChip: true,
            supportsActions: false, supportsBackground: false, previewWidth: previewWidth)
    }

    private static let outputDevice = toyWidget(
        "outputDevice", name: "Output device",
        blurb: "The current sound output · tap switches to the next one (needs Sound Devices)",
        previewWidth: { item in
            guard case .outputDevice(let showName) = item.type else { return 44 }
            return CGFloat(OutputDeviceLayout.width(showName: showName))
        })

    private static let micMute = toyWidget(
        "micMute", name: "Microphone mute",
        blurb: "Crossed out while every microphone is muted · tap mutes or unmutes them all (needs Sound Devices)",
        previewWidth: { _ in 44 })

    private static let keepAwake = toyWidget(
        "keepAwake", name: "Keep Awake",
        blurb: "A cup · tap starts or stops keeping the Mac awake, and a running session shows its time left (needs Keep Awake)",
        previewWidth: { _ in 44 })

    private static let frontAppVolume = toyWidget(
        "frontAppVolume", name: "Front app volume",
        blurb: "The app in front and its volume · tap mutes it · hold and slide sets its volume (needs Per-App Audio)",
        previewWidth: { _ in 44 })

    private static let systemStats = toyWidget(
        "systemStats", name: "System stats",
        blurb: "CPU, memory pressure, temperature, battery power and network, compact (needs System Monitor)",
        previewWidth: { item in
            guard case .systemStats(let readings, _) = item.type else { return 80 }
            return CGFloat(StatsLayout.width(readings))
        })

    private static let agentUsage = toyWidget(
        "agentUsage", name: "Agent usage",
        blurb: "How much Claude Code or Codex has been used, with a thin bar for a limit (needs Agent Usage)",
        previewWidth: { _ in CGFloat(AgentUsageFace.width) })

    private static let dictation = toyWidget(
        "dictation", name: "Dictation",
        blurb: "A microphone · tap starts dictating, tap again to type what you said (needs Dictation)",
        previewWidth: { _ in 44 })

    // MARK: Layout

    private static let spacer = WidgetDescriptor(
        typeID: "spacer",
        name: "Spacer",
        blurb: "Empty space between items",
        group: .layout,
        displayName: { item in
            guard case .spacer(let size) = item.type else { return "spacer" }
            return "spacer (\(size.rawValue))"
        },
        defaultAlign: .center,
        isFillCapable: { _ in false },
        defaultWeight: nil,
        supportsPinnedWidth: false,
        hasChip: false,
        supportsActions: false,
        supportsBackground: false,
        previewWidth: { item in
            guard case .spacer(let size) = item.type else { return 16 }
            return CGFloat(max(16, size.points))
        }
    )

    // MARK: Not user-addable

    private static let unknown = WidgetDescriptor(
        typeID: "unknown",
        name: "Unknown",
        blurb: "An item this version doesn't recognise (kept safe in your config)",
        group: nil,
        displayName: { item in
            guard case .unknown(let name) = item.type else { return "unknown" }
            return "\u{26a0}\u{fe0f} unknown: \(name)"
        },
        defaultAlign: .center,
        isFillCapable: { _ in false },
        defaultWeight: nil,
        supportsPinnedWidth: false,
        hasChip: true,
        supportsActions: false,
        supportsBackground: false,
        previewWidth: { _ in 44 }
    )

    /// Every known widget type, in catalog order (`ItemCatalog.groups`), with `unknown` last.
    public static let all: [WidgetDescriptor] = [
        nowPlaying, albumArt, visualizer, mediaControls, volumeSlider, muteToggle,
        button, appSwap, shellButton, escape,
        chromeControl, terminalColor, zedControl, desktopControl,
        clockBattery, clock, battery,
        outputDevice, micMute, keepAwake, frontAppVolume, systemStats, agentUsage, dictation,
        spacer,
        unknown,
    ]

    private static let byID: [String: WidgetDescriptor] =
        Dictionary(uniqueKeysWithValues: all.map { ($0.typeID, $0) })

    /// Descriptor for a wire type name; nil if unrecognised.
    public static func descriptor(forTypeID id: String) -> WidgetDescriptor? { byID[id] }

    /// Descriptor for an item's type. Always non-nil for built-in types.
    public static func descriptor(for type: ItemType) -> WidgetDescriptor? {
        byID[type.identifierSuffix]
    }
}
