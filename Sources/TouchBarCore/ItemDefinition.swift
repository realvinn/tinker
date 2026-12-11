import Foundation

public enum Alignment: String, Decodable, Equatable, CaseIterable {
    case left, center, right
}

public enum SpacerSize: String, Decodable, Equatable, CaseIterable {
    case small, large, flexible

    /// Fixed width in points. `.flexible` is 0 because it expands instead.
    public var points: Double {
        switch self {
        case .small: return 16
        case .large: return 36
        case .flexible: return 0
        }
    }
}

public enum ItemType: Equatable {
    case escape
    case button(title: String)
    case shellButton(script: ScriptSource, interval: TimeInterval)
    case clock(format: String)
    case battery
    case volumeSlider
    case mediaControls
    case spacer(size: SpacerSize)
    case nowPlaying(maxLength: Int, controls: Bool)
    case albumArt(sourcePin: SourcePinMode, swapGesture: SwapGesture)
    case visualizer(bars: Int, realtime: Bool, sensitivity: Float)
    /// Clock and battery combined into one widget.
    case clockBattery(format: String)
    /// A mute button that shows the current state and toggles it.
    case muteToggle
    /// A Chrome control: tap toggles Chrome, swipe switches tabs, hold-swipe switches windows.
    case chromeControl
    /// A context button that only appears while NEITHER Chrome nor Terminal is frontmost —
    /// the third face of the app-context slot: tap shows the desktop, hold opens Mission
    /// Control.
    case desktopControl
    /// A context button that only appears while Terminal is frontmost; tap cycles Terminal's
    /// colour profile (Apple-style app-specific control).
    case terminalColor
    /// A context button that only appears while Zed is frontmost — the fourth face of the
    /// app-context slot: tap runs the venv activate/create shortcut. Shows Zed's real app icon.
    case zedControl
    /// A launcher whose identity cycles on hold: tap launches the current app, hold swaps to the
    /// next app in the list. e.g. [Claude, ChatGPT].
    case appSwap(apps: [AppSwapEntry])
    // The toy widgets: each shows state a toy knows, and works only while that toy is on (dimmed,
    // with a hint on tap, otherwise). `ToyWidgetLogic.swift` has what each one shows.
    /// The default output as a glyph for its kind, optionally with a short name; tap switches to the
    /// next output (Sound Devices).
    case outputDevice(showName: Bool)
    /// A microphone that is crossed out while every microphone is muted; tap toggles the mute
    /// (Sound Devices).
    case micMute
    /// A cup; tap starts or stops the default session, and a running one shows its time left
    /// (Keep Awake).
    case keepAwake
    /// The front app's icon and its Per-App Audio level; tap mutes it, hold and slide sets its
    /// volume (Per-App Audio).
    case frontAppVolume
    /// Readings from System Monitor, compact, refreshed every `interval` seconds while the bar is
    /// visible.
    case systemStats(readings: [StatsReading], interval: Int)
    /// One agent's glance from Agent Usage: short text and a thin level bar where it has a limit.
    /// `agent` is "auto", "claude" or "codex".
    case agentUsage(agent: String)
    /// A microphone button that starts and finishes dictation and shows that it is listening.
    case dictation
    /// An item whose "type" we don't recognise. Renders as a "?" button.
    case unknown(String)

    /// Used to build a stable, human-readable NSTouchBarItem.Identifier.
    public var identifierSuffix: String {
        switch self {
        case .escape: return "escape"
        case .button: return "button"
        case .shellButton: return "shellButton"
        case .clock: return "clock"
        case .battery: return "battery"
        case .volumeSlider: return "volumeSlider"
        case .mediaControls: return "mediaControls"
        case .spacer: return "spacer"
        case .nowPlaying: return "nowPlaying"
        case .albumArt: return "albumArt"
        case .visualizer: return "visualizer"
        case .clockBattery: return "clockBattery"
        case .muteToggle: return "muteToggle"
        case .chromeControl: return "chromeControl"
        case .desktopControl: return "desktopControl"
        case .terminalColor: return "terminalColor"
        case .zedControl: return "zedControl"
        case .appSwap: return "appSwap"
        case .outputDevice: return "outputDevice"
        case .micMute: return "micMute"
        case .keepAwake: return "keepAwake"
        case .frontAppVolume: return "frontAppVolume"
        case .systemStats: return "systemStats"
        case .agentUsage: return "agentUsage"
        case .dictation: return "dictation"
        case .unknown: return "unknown"
        }
    }
}

extension ItemType {
    /// Types whose width can sensibly stretch to fill leftover bar space. A `button` is
    /// fill-capable only when it shows text (icon-only buttons keep their square size).
    ///
    /// Delegates to `WidgetRegistry`, the single source of truth for this value. The synthesized
    /// `Item(type: self)` has `icon == nil`, matching this property's type-only (payload-only)
    /// semantics — the icon override lives in `Item.isFillCapable` below. An unrecognised type
    /// (no descriptor) falls back to `false`, same as this property produced before the registry
    /// existed.
    public var isFillCapable: Bool {
        WidgetRegistry.descriptor(for: self)?.isFillCapable(Item(type: self)) ?? false
    }

    /// The fill weight a fill-capable type uses when the config sets none — preserves the
    /// historical nowPlaying:visualizer 2:1. `nil` means "no ratio unless explicitly set".
    ///
    /// Delegates to `WidgetRegistry`; an unrecognised type falls back to `nil`.
    public var defaultWeight: Double? {
        WidgetRegistry.descriptor(for: self)?.defaultWeight
    }

    /// Types whose real widget honours an explicit pinned `width` (WidgetFactory forwards it to
    /// their initializers). The editor only offers "Fixed width" — and the preview only honours
    /// `width` — for these, so the preview never shows a resize the hardware would ignore.
    ///
    /// Delegates to `WidgetRegistry`; an unrecognised type falls back to `false`.
    public var supportsPinnedWidth: Bool {
        WidgetRegistry.descriptor(for: self)?.supportsPinnedWidth ?? false
    }
}

extension Item {
    /// Whether THIS item (type + icon) can fill. A `button` is fill-capable only when it
    /// shows text — an icon button renders icon-only, so it stays its natural square size.
    public var isFillCapable: Bool {
        if case .button = type, icon != nil { return false }
        return type.isFillCapable
    }

    /// The ratio weight layout should use: the explicit `weight`, else the type default, but
    /// only for fill-capable items. `nil` = natural (or pinned by `width`). `width` (px)
    /// precedence is applied by the layout, not here.
    public var effectiveWeight: Double? {
        guard isFillCapable else { return nil }
        return weight ?? type.defaultWeight
    }
}

public struct Item: Equatable {
    public let type: ItemType
    public let align: Alignment
    public let width: Double?
    /// Ratio weight for fill layout (nil = not filling by ratio). Only honored for
    /// fill-capable types; `width` (px) takes precedence when both are set.
    public let weight: Double?
    public let background: String?
    /// A lucide icon name shown instead of the title (button/shellButton). Nil → text.
    public let icon: String?
    public let tap: Action?
    public let longTap: Action?
    /// A `button` whose tap is brightness or keyboard-backlight up/down: hold it and slide to set
    /// that level directly (the overlay and HUD the mute button's volume slide uses). Replaces the
    /// hold action. Ignored for every other item.
    public let holdSlide: Bool

    public init(
        type: ItemType,
        align: Alignment = .center,
        width: Double? = nil,
        weight: Double? = nil,
        background: String? = nil,
        icon: String? = nil,
        tap: Action? = nil,
        longTap: Action? = nil,
        holdSlide: Bool = false
    ) {
        self.type = type
        self.align = align
        self.width = width
        self.weight = weight
        self.background = background
        self.icon = icon
        self.tap = tap
        self.longTap = longTap
        self.holdSlide = holdSlide
    }

    /// The control a hold-and-slide on this item would drive, from its tap: nil unless the tap is
    /// a brightness or keyboard-backlight key.
    public var holdSlideTarget: HoldSlideTarget? {
        guard case .hidKey(let key)? = tap else { return nil }
        switch key {
        case .brightnessUp, .brightnessDown: return .brightness
        case .illuminationUp, .illuminationDown: return .keyboardLight
        default: return nil
        }
    }

    /// Whether this item slides on hold: opted in, and it has a control to slide.
    public var slidesOnHold: Bool {
        guard holdSlide, case .button = type else { return false }
        return holdSlideTarget != nil
    }
}

/// What a button's hold-and-slide drives.
public enum HoldSlideTarget: Equatable {
    case brightness, keyboardLight
}

extension Item {
    /// Copy-with helpers. `Item` is immutable, and the editor edits one field at a time.
    /// The optional fields take a double optional so "set to nil" is expressible:
    /// omitting the argument leaves the field alone, passing `nil` clears it.
    public func with(
        type: ItemType? = nil,
        align: Alignment? = nil,
        width: Double?? = nil,
        weight: Double?? = nil,
        background: String?? = nil,
        icon: String?? = nil,
        tap: Action?? = nil,
        longTap: Action?? = nil,
        holdSlide: Bool? = nil
    ) -> Item {
        Item(
            type: type ?? self.type,
            align: align ?? self.align,
            width: width ?? self.width,
            weight: weight ?? self.weight,
            background: background ?? self.background,
            icon: icon ?? self.icon,
            tap: tap ?? self.tap,
            longTap: longTap ?? self.longTap,
            holdSlide: holdSlide ?? self.holdSlide
        )
    }
}

extension Item: Decodable {
    private enum CodingKeys: String, CodingKey {
        case type, align, width, weight, background, icon, tap, longTap
        case title, format, size, script, file, interval, maxLength, controls
        case bars, realtime, sensitivity, apps
        case sourcePin, swapGesture
        case showName, readings, agent, holdSlide
    }

    /// One entry in an `appSwap` list: an app addressed by bundle id or path, plus an optional
    /// icon name (white template) to show for it.
    private struct AppEntry: Codable {
        let bundleId: String?
        let path: String?
        let icon: String?
        var entry: AppSwapEntry? {
            let target: OpenAppTarget
            if let bundleId { target = .bundleId(bundleId) }
            else if let path { target = .path(path) }
            else { return nil }
            return AppSwapEntry(target: target, icon: icon)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let typeName = try container.decode(String.self, forKey: .type)

        let type: ItemType
        switch typeName {
        case "escape":
            type = .escape
        case "battery":
            type = .battery
        case "volumeSlider":
            type = .volumeSlider
        case "mediaControls":
            type = .mediaControls
        case "button":
            type = .button(title: try container.decodeIfPresent(String.self, forKey: .title) ?? "")
        case "clock":
            type = .clock(format: try container.decodeIfPresent(String.self, forKey: .format) ?? "HH:mm")
        case "spacer":
            // An unrecognised size falls back to .small rather than failing the config.
            let sizeName = try container.decodeIfPresent(String.self, forKey: .size) ?? ""
            type = .spacer(size: SpacerSize(rawValue: sizeName) ?? .small)
        case "nowPlaying":
            let maxLength = try container.decodeIfPresent(Int.self, forKey: .maxLength) ?? 30
            let controls = try container.decodeIfPresent(Bool.self, forKey: .controls) ?? true
            type = .nowPlaying(maxLength: max(1, maxLength), controls: controls)
        case "albumArt":
            let pin = SourcePinMode(rawValue:
                try container.decodeIfPresent(String.self, forKey: .sourcePin) ?? "") ?? .nudge
            let swap = SwapGesture(rawValue:
                try container.decodeIfPresent(String.self, forKey: .swapGesture) ?? "") ?? .tap
            type = .albumArt(sourcePin: pin, swapGesture: swap)
        case "visualizer", "visualiser":
            let bars = try container.decodeIfPresent(Int.self, forKey: .bars) ?? 16
            let realtime = try container.decodeIfPresent(Bool.self, forKey: .realtime) ?? false
            let sensitivity = try container.decodeIfPresent(Float.self, forKey: .sensitivity) ?? 0.5
            type = .visualizer(bars: min(32, max(4, bars)), realtime: realtime,
                               sensitivity: min(100, max(0, sensitivity)))
        case "clockBattery":
            type = .clockBattery(format: try container.decodeIfPresent(String.self, forKey: .format) ?? "HH:mm")
        case "muteToggle":
            type = .muteToggle
        case "chromeControl":
            type = .chromeControl
        case "desktopControl":
            type = .desktopControl
        case "terminalColor":
            type = .terminalColor
        case "zedControl":
            type = .zedControl
        case "outputDevice":
            type = .outputDevice(showName: try container.decodeIfPresent(Bool.self, forKey: .showName) ?? false)
        case "micMute":
            type = .micMute
        case "keepAwake":
            type = .keepAwake
        case "frontAppVolume":
            type = .frontAppVolume
        case "systemStats":
            // Unrecognised reading names are dropped (a newer config), and an empty list reads as
            // the default, so the widget is never blank.
            let names = try container.decodeIfPresent([String].self, forKey: .readings) ?? []
            let interval = try container.decodeIfPresent(Double.self, forKey: .interval)
                ?? Double(StatsLayout.defaultInterval)
            type = .systemStats(readings: StatsLayout.normalized(names.compactMap(StatsReading.init(rawValue:))),
                                interval: StatsLayout.clampInterval(interval))
        case "agentUsage":
            type = .agentUsage(agent: AgentUsageFace.normalized(
                try container.decodeIfPresent(String.self, forKey: .agent) ?? "auto"))
        case "dictation":
            type = .dictation
        case "appSwap":
            let entries = try container.decodeIfPresent([AppEntry].self, forKey: .apps) ?? []
            type = .appSwap(apps: entries.compactMap(\.entry))
        case "shellButton":
            let interval = try container.decodeIfPresent(TimeInterval.self, forKey: .interval) ?? 60
            if let inline = try container.decodeIfPresent(String.self, forKey: .script) {
                type = .shellButton(script: .inline(inline), interval: interval)
            } else if let file = try container.decodeIfPresent(String.self, forKey: .file) {
                type = .shellButton(script: .file(file), interval: interval)
            } else {
                type = .unknown("shellButton(missing script or file)")
            }
        default:
            type = .unknown(typeName)
        }

        // An unrecognised alignment falls back to .center rather than failing the config.
        let alignName = try container.decodeIfPresent(String.self, forKey: .align) ?? ""

        self.init(
            type: type,
            align: Alignment(rawValue: alignName) ?? .center,
            width: try container.decodeIfPresent(Double.self, forKey: .width),
            weight: (try container.decodeIfPresent(Double.self, forKey: .weight)).map { min(20, max(0.1, $0)) },
            background: try container.decodeIfPresent(String.self, forKey: .background),
            icon: try container.decodeIfPresent(String.self, forKey: .icon),
            tap: try container.decodeIfPresent(Action.self, forKey: .tap),
            longTap: try container.decodeIfPresent(Action.self, forKey: .longTap),
            holdSlide: try container.decodeIfPresent(Bool.self, forKey: .holdSlide) ?? false
        )
    }
}

extension Item: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)

        switch type {
        case .escape:
            try container.encode("escape", forKey: .type)
        case .battery:
            try container.encode("battery", forKey: .type)
        case .volumeSlider:
            try container.encode("volumeSlider", forKey: .type)
        case .mediaControls:
            try container.encode("mediaControls", forKey: .type)
        case .button(let title):
            try container.encode("button", forKey: .type)
            try container.encode(title, forKey: .title)
        case .clock(let format):
            try container.encode("clock", forKey: .type)
            try container.encode(format, forKey: .format)
        case .spacer(let size):
            try container.encode("spacer", forKey: .type)
            try container.encode(size.rawValue, forKey: .size)
        case .shellButton(let script, let interval):
            try container.encode("shellButton", forKey: .type)
            switch script {
            case .inline(let text): try container.encode(text, forKey: .script)
            case .file(let path): try container.encode(path, forKey: .file)
            }
            try container.encode(interval, forKey: .interval)
        case .nowPlaying(let maxLength, let controls):
            try container.encode("nowPlaying", forKey: .type)
            try container.encode(maxLength, forKey: .maxLength)
            try container.encode(controls, forKey: .controls)
        case .albumArt(let sourcePin, let swapGesture):
            try container.encode("albumArt", forKey: .type)
            // Only write these when non-default, so v1-style configs stay clean.
            if sourcePin != .nudge {
                try container.encode(sourcePin.rawValue, forKey: .sourcePin)
            }
            if swapGesture != .tap {
                try container.encode(swapGesture.rawValue, forKey: .swapGesture)
            }
        case .visualizer(let bars, let realtime, let sensitivity):
            try container.encode("visualizer", forKey: .type)
            try container.encode(bars, forKey: .bars)
            try container.encode(realtime, forKey: .realtime)
            try container.encode(sensitivity, forKey: .sensitivity)
        case .clockBattery(let format):
            try container.encode("clockBattery", forKey: .type)
            try container.encode(format, forKey: .format)
        case .muteToggle:
            try container.encode("muteToggle", forKey: .type)
        case .chromeControl:
            try container.encode("chromeControl", forKey: .type)
        case .desktopControl:
            try container.encode("desktopControl", forKey: .type)
        case .terminalColor:
            try container.encode("terminalColor", forKey: .type)
        case .zedControl:
            try container.encode("zedControl", forKey: .type)
        case .outputDevice(let showName):
            try container.encode("outputDevice", forKey: .type)
            if showName { try container.encode(true, forKey: .showName) }
        case .micMute:
            try container.encode("micMute", forKey: .type)
        case .keepAwake:
            try container.encode("keepAwake", forKey: .type)
        case .frontAppVolume:
            try container.encode("frontAppVolume", forKey: .type)
        case .systemStats(let readings, let interval):
            try container.encode("systemStats", forKey: .type)
            try container.encode(StatsLayout.normalized(readings).map(\.rawValue), forKey: .readings)
            try container.encode(interval, forKey: .interval)
        case .agentUsage(let agent):
            try container.encode("agentUsage", forKey: .type)
            if AgentUsageFace.normalized(agent) != "auto" {
                try container.encode(AgentUsageFace.normalized(agent), forKey: .agent)
            }
        case .dictation:
            try container.encode("dictation", forKey: .type)
        case .appSwap(let apps):
            try container.encode("appSwap", forKey: .type)
            try container.encode(apps.map { app -> AppEntry in
                switch app.target {
                case .bundleId(let id): return AppEntry(bundleId: id, path: nil, icon: app.icon)
                case .path(let path): return AppEntry(bundleId: nil, path: path, icon: app.icon)
                }
            }, forKey: .apps)
        case .unknown(let name):
            // Preserve the user's original type string rather than dropping the item.
            try container.encode(name, forKey: .type)
        }

        // `align` is always written; the rest only when set, so hand-edited files stay clean.
        try container.encode(align.rawValue, forKey: .align)
        try container.encodeIfPresent(width, forKey: .width)
        try container.encodeIfPresent(weight, forKey: .weight)
        try container.encodeIfPresent(background, forKey: .background)
        try container.encodeIfPresent(icon, forKey: .icon)
        try container.encodeIfPresent(tap, forKey: .tap)
        try container.encodeIfPresent(longTap, forKey: .longTap)
        if holdSlide { try container.encode(true, forKey: .holdSlide) }
    }
}

/// True if any item needs the Accessibility permission to function.
///
/// Only `CGEvent` keycode posting is gated by Accessibility. Media/system keys go through
/// `IOHIDPostEvent`, shell scripts through `Process`, and drawing the bar itself needs
/// nothing — so a bar of brightness, volume and media buttons must never trigger the
/// permission prompt.
public func requiresAccessibility(_ items: [Item]) -> Bool {
    items.contains { item in
        if case .escape = item.type { return true }   // escape posts keycode 53 via CGEvent
        // zedControl's tap types the venv command via CGEvent (KeyPress.type). Unlike keyPress it
        // isn't a config Action, so needsAX can't see it — the widget hard-wires the action. Flag
        // it here so the app prompts for Accessibility; without the grant the tap silently no-ops.
        if case .zedControl = item.type { return true }
        return needsAX(item.tap) || needsAX(item.longTap)
    }
}

private func needsAX(_ action: Action?) -> Bool {
    switch action {
    case .keyPress: return true   // posts CGEvents
    default: return false
    }
}

public enum ConfigError: Error, Equatable {
    /// The bytes are not valid JSON, or an item is structurally invalid.
    case malformed(String)
    /// Valid JSON, but the root is not `{"items": [...]}`.
    case wrongRootShape(String)
}
