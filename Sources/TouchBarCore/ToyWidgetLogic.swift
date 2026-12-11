import Foundation

// The pure half of the Touch Bar's toy widgets (Output device, Microphone mute, Keep Awake,
// Front-app volume, System stats, Agent usage, Dictation): what each one shows for the state its
// toy reports, how it words things, and how often it may refresh. The app layer
// (Sources/TinkerApp/TouchBar/Widgets/ToyWidgets) reads the toys, feeds these, and draws what they
// return. TouchBarCore knows nothing of the toys themselves, so every input here is a plain value.

// MARK: - When the toy is off

/// The words a toy widget uses while the toy it shows is switched off: the widget is dimmed, and a
/// tap says how to get it back, in the GlassHUD's usual Title Case title and sentence-case line.
public enum ToyWidgetHint {
    public static func title(toyName: String) -> String { "\(toyName) Is Off" }
    public static func subtitle(toyName: String) -> String { "Switch on \(toyName) in Tinker's settings" }

    /// How strongly a widget draws: full while its toy is on, dimmed while it is off.
    public static func alpha(toyIsOn: Bool) -> Double { toyIsOn ? 1 : 0.35 }
}

// MARK: - Output device

/// How an audio output connects, boiled down to what a glyph can tell apart. The app maps Core
/// Audio's transport onto it (HDMI and DisplayPort are both `display`).
public enum OutputTransport: Equatable, Sendable {
    case builtIn, usb, bluetooth, display, airPlay, other
}

/// What the Output device widget draws for the default output.
public enum OutputKind: String, Equatable, CaseIterable, Sendable {
    case speakers, headphones, bluetooth, display, airPlay

    /// The bundled lucide glyph.
    public var glyph: String {
        switch self {
        case .speakers: return "speaker"
        case .headphones: return "headphones"
        case .bluetooth: return "bluetooth"
        case .display: return "monitor-speaker"
        case .airPlay: return "airplay"
        }
    }

    /// Headphones are recognised by name, since Bluetooth says nothing about the device's shape
    /// (the same rule the HUD's symbol uses); then the connection decides.
    public static func classify(transport: OutputTransport, name: String) -> OutputKind {
        let lower = name.lowercased()
        let headphoneWords = ["airpods", "beats", "headphone", "headset", "earphone", "earbud", "buds"]
        if headphoneWords.contains(where: lower.contains) { return .headphones }
        switch transport {
        case .bluetooth: return .bluetooth
        case .display: return .display
        case .airPlay: return .airPlay
        case .builtIn, .usb, .other: return .speakers
        }
    }

    /// The device's name cut to fit beside the glyph: whole-string if it fits, else `maxLength - 1`
    /// characters and an ellipsis. Whitespace is trimmed first; a blank name reads "Output".
    public static func shortName(_ name: String, maxLength: Int = 12) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Output" }
        let limit = max(2, maxLength)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// The widget's width: a chip's usual 44, or the glyph plus a name of up to `nameWidth` points.
public enum OutputDeviceLayout {
    public static let iconOnlyWidth: Double = 44
    /// Room for about twelve characters at the bar's 13 pt label font.
    public static let nameWidth: Double = 78

    public static func width(showName: Bool) -> Double {
        showName ? 14 + 24 + 5 + nameWidth + 14 : iconOnlyWidth
    }
}

// MARK: - Microphone mute

/// The microphone widget's glyph: crossed out while every microphone is muted.
public enum MicMuteFace {
    public static func glyph(muted: Bool) -> String { muted ? "mic-off" : "mic" }
}

// MARK: - Keep Awake

/// What the Keep Awake widget shows. A cup always; while a session runs, the time left.
public enum KeepAwakeFace {
    public enum State: Equatable, Sendable {
        /// No session.
        case idle
        /// A session holds the Mac awake. `remaining` is nil for one with no end (until stopped,
        /// or while an app runs).
        case holding(remaining: TimeInterval?)
        /// A session exists but waits for the power adapter.
        case paused(remaining: TimeInterval?)

        public var isRunning: Bool { self != .idle }
    }

    /// The glyph: the cup, in every state (the app dims it while idle).
    public static let glyph = "coffee"

    /// How strongly the cup is drawn: full while a session holds, softer while it waits for power,
    /// faint with none.
    public static func alpha(_ state: State) -> Double {
        switch state {
        case .idle: return 0.55
        case .holding: return 1
        case .paused: return 0.7
        }
    }

    /// The time left as the widget's label, rounded UP to the minute so a running session never
    /// reads "0m": "45m", "1h 05m", "2h". Nil for no label (no session). A session with no end
    /// reads "∞".
    public static func label(_ state: State) -> String? {
        switch state {
        case .idle: return nil
        case .holding(let remaining), .paused(let remaining):
            guard let remaining else { return "∞" }
            return duration(remaining)
        }
    }

    public static func duration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "∞" }
        let minutes = max(1, Int((max(0, seconds) / 60).rounded(.up)))
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours >= 100 { return "99h+" }
        let rest = minutes % 60
        return rest == 0 ? "\(hours)h" : "\(hours)h \(String(format: "%02d", rest))m"
    }

    /// Seconds until the label changes (never more than a minute, never less than a second), so the
    /// widget refreshes once a minute at most and just when the number turns over. Nil when the
    /// label never changes by itself (no session, or one with no end).
    public static func nextRefresh(_ state: State) -> TimeInterval? {
        switch state {
        case .idle: return nil
        case .holding(let remaining), .paused(let remaining):
            guard let remaining, remaining.isFinite else { return nil }
            let r = max(0, remaining)
            // The label is ceil(r / 60) minutes: it turns over when r falls to the minute below.
            let minutesShown = max(1, Int((r / 60).rounded(.up)))
            let untilTurnover = r - 60 * Double(minutesShown - 1)
            // Land just after the boundary, not just before it.
            return min(60, max(1, untilTurnover + 0.25))
        }
    }
}

// MARK: - Front-app volume

/// The Front-app volume widget's numbers. An app's Per-App Audio volume runs 0 to 200%; the
/// hold-and-slide track covers all of it.
public enum FrontAppVolumeFace {
    /// How full the widget's level bar is for a volume: 0...1 across 0...200%.
    public static func barFraction(volume: Float, muted: Bool) -> Double {
        guard !muted, volume.isFinite else { return 0 }
        return Double(min(1, max(0, volume / HoldSlide.Style.appVolume.fullScale)))
    }

    /// The icon's strength: dimmed while the app is muted.
    public static func iconAlpha(muted: Bool) -> Double { muted ? 0.35 : 1 }

    /// A track position (0...1) as the app's volume (0...2).
    public static func volume(forTrack level: Float) -> Float {
        guard level.isFinite else { return 1 }
        return min(1, max(0, level)) * HoldSlide.Style.appVolume.fullScale
    }

    /// An app's volume (0...2) as a track position (0...1).
    public static func track(forVolume volume: Float) -> Float {
        guard volume.isFinite else { return 0.5 }
        return min(1, max(0, volume / HoldSlide.Style.appVolume.fullScale))
    }
}

// MARK: - System stats

/// What the System stats widget can show: five of System Monitor's six readings (the battery
/// appears as the watts it moves, not the percentage the Battery widget already shows; disk free
/// space is not a Touch Bar number).
public enum StatsReading: String, CaseIterable, Sendable {
    case cpu, memory, temperature, power, network

    /// The small label over the value.
    public var label: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return "MEM"
        case .temperature: return "TEMP"
        case .power: return "PWR"
        case .network: return "NET"
        }
    }

    /// The editor's wording.
    public var title: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return "Memory pressure"
        case .temperature: return "Temperature"
        case .power: return "Battery power"
        case .network: return "Network"
        }
    }
}

public enum StatsLayout {
    public static let defaultReadings: [StatsReading] = [.cpu, .memory]
    /// The same range System Monitor's own refresh offers.
    public static let intervalRange = 2...60
    public static let defaultInterval = 5
    /// More than this would not fit beside the rest of a bar.
    public static let maxReadings = 4

    /// The readings in the order they were chosen, without repeats, at most `maxReadings`; the
    /// default when none is left, so the widget is never blank.
    public static func normalized(_ readings: [StatsReading]) -> [StatsReading] {
        var seen = Set<StatsReading>()
        let unique = readings.filter { seen.insert($0).inserted }
        return unique.isEmpty ? defaultReadings : Array(unique.prefix(maxReadings))
    }

    public static func clampInterval(_ seconds: Double) -> Int {
        guard seconds.isFinite else { return defaultInterval }
        return min(intervalRange.upperBound, max(intervalRange.lowerBound, Int(seconds.rounded())))
    }

    /// A column's width, each sized for the widest text it can show at the widget's font (measured:
    /// "100%" is 36 pt at 12 pt semibold digits, "−8.1W" 40, "↓999M" 38 at 10 pt): the network's
    /// two rates need more than a percentage, and a column that is too narrow clips its last
    /// character on a bar where every point is spoken for.
    public static func columnWidth(_ reading: StatsReading) -> Double {
        switch reading {
        case .network: return 46
        case .power: return 44
        case .temperature: return 38
        case .cpu, .memory: return 38
        }
    }

    public static let columnSpacing: Double = 8

    /// The whole widget's width, fixed per choice of readings so the bar does not shuffle as the
    /// numbers change.
    public static func width(_ readings: [StatsReading]) -> Double {
        let columns = normalized(readings)
        return columns.map(columnWidth).reduce(0, +) + columnSpacing * Double(columns.count - 1) + 8
    }
}

/// How a reading's number is worded in the widget (System Monitor's own readout words CPU, memory,
/// temperature and network; battery power is the widget's own).
public enum StatsFormat {
    public static let placeholder = "—"

    /// Battery power, signed: "+12W" charging, "−8.1W" discharging, "0W" at rest; "—" when the
    /// Mac does not say. Below a quarter of a watt a battery is resting.
    public static func power(watts: Double?) -> String {
        guard let watts, watts.isFinite else { return placeholder }
        if abs(watts) < 0.25 { return "0W" }
        let sign = watts > 0 ? "+" : "\u{2212}"
        let magnitude = abs(watts)
        let number = magnitude < 10 ? String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), magnitude)
                                    : String(Int(magnitude.rounded()))
        return "\(sign)\(number)W"
    }

    /// 0...1 for the little level bar under a value, or nil where a value has none.
    public static func clampedFraction(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return min(1, max(0, value))
    }
}

// MARK: - Agent usage

/// The Agent usage widget: one agent's short text and, where it records a limit, a thin level bar.
public enum AgentUsageFace {
    public static let choices = ["auto", "claude", "codex"]

    /// An agent's glance, as plain values (the app maps `AgentUsageText.Glance` onto it).
    public struct Input: Equatable, Sendable {
        public let agent: String
        public let name: String
        /// "1.2M today".
        public let short: String
        /// 0...1 of the shortest live limit window; nil when the agent records none.
        public let level: Double?

        public init(agent: String, name: String, short: String, level: Double?) {
            self.agent = agent; self.name = name; self.short = short; self.level = level
        }
    }

    /// What the widget draws.
    public struct Face: Equatable, Sendable {
        /// The small line: the agent's name.
        public let title: String
        /// The main line: the limit used ("62%"), or the tokens today ("1.2M today").
        public let value: String
        /// 0...1 for the thin bar; nil when the agent has no limit reading.
        public let level: Double?

        public init(title: String, value: String, level: Double?) {
            self.title = title; self.value = value; self.level = level
        }
    }

    /// Anything that is not a known choice reads as "auto".
    public static func normalized(_ choice: String) -> String {
        let lower = choice.lowercased()
        return choices.contains(lower) ? lower : "auto"
    }

    /// The agent to show. A named choice picks that agent (nil when it has nothing to show);
    /// "auto" picks the one closest to a limit, else the first with data.
    public static func pick(_ inputs: [Input], choice: String) -> Input? {
        let choice = normalized(choice)
        if choice != "auto" { return inputs.first { $0.agent == choice } }
        return inputs.filter { $0.level != nil }
            .max { ($0.level ?? 0) < ($1.level ?? 0) } ?? inputs.first
    }

    public static func face(_ input: Input?) -> Face {
        guard let input else { return Face(title: "Agents", value: "—", level: nil) }
        if let level = StatsFormat.clampedFraction(input.level) {
            return Face(title: input.name, value: "\(Int((level * 100).rounded()))%", level: level)
        }
        return Face(title: input.name, value: input.short, level: nil)
    }

    public static let width: Double = 84
}

// MARK: - Dictation

/// What the Dictation widget's microphone shows for the dictation's phase.
public enum DictationFace {
    public enum Phase: Equatable, Sendable {
        case idle, preparing, listening, finishing
    }

    public static let glyph = "mic"

    /// Listening is the loud state; getting ready and finishing are softer than idle's full white,
    /// so a tap that is still being answered reads as busy.
    public static func alpha(_ phase: Phase) -> Double {
        switch phase {
        case .idle, .listening: return 1
        case .preparing, .finishing: return 0.6
        }
    }

    /// Whether the glyph is drawn in the "recording" colour.
    public static func isRecording(_ phase: Phase) -> Bool { phase == .listening }
}
