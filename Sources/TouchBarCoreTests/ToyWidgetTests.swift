import Foundation
import TouchBarCore

private func parse(_ json: String) -> [Item]? { try? parseConfig(Data(json.utf8)) }

private func roundTrip(_ items: [Item]) -> [Item]? {
    (try? encodeConfig(items)).flatMap { try? parseConfig($0) }
}

func runToyWidgetTests() {
    runToyWidgetConfigTests()
    runToyWidgetRegistryTests()
    runToyWidgetFaceTests()
    runToyWidgetHoldSlideTests()
}

// MARK: - Config

private func runToyWidgetConfigTests() {
    suite("Toy widgets: config parse / encode")

    expect(parse(#"{"items":[{"type":"outputDevice"}]}"#)?.first?.type == .outputDevice(showName: false),
           "outputDevice defaults to icon only")
    expect(parse(#"{"items":[{"type":"outputDevice","showName":true}]}"#)?.first?.type == .outputDevice(showName: true),
           "outputDevice reads showName")
    expect(parse(#"{"items":[{"type":"micMute"}]}"#)?.first?.type == .micMute, "micMute parses")
    expect(parse(#"{"items":[{"type":"keepAwake"}]}"#)?.first?.type == .keepAwake, "keepAwake parses")
    expect(parse(#"{"items":[{"type":"frontAppVolume"}]}"#)?.first?.type == .frontAppVolume, "frontAppVolume parses")
    expect(parse(#"{"items":[{"type":"dictation"}]}"#)?.first?.type == .dictation, "dictation parses")

    expect(parse(#"{"items":[{"type":"agentUsage"}]}"#)?.first?.type == .agentUsage(agent: "auto"),
           "agentUsage defaults to auto")
    expect(parse(#"{"items":[{"type":"agentUsage","agent":"Codex"}]}"#)?.first?.type == .agentUsage(agent: "codex"),
           "agentUsage lower-cases the agent")
    expect(parse(#"{"items":[{"type":"agentUsage","agent":"gemini"}]}"#)?.first?.type == .agentUsage(agent: "auto"),
           "an unknown agent reads as auto")

    expect(parse(#"{"items":[{"type":"systemStats"}]}"#)?.first?.type
           == .systemStats(readings: StatsLayout.defaultReadings, interval: StatsLayout.defaultInterval),
           "systemStats defaults to CPU and memory every 5 s")
    expect(parse(#"{"items":[{"type":"systemStats","readings":["network","cpu","network","disk"],"interval":10}]}"#)?
               .first?.type == .systemStats(readings: [.network, .cpu], interval: 10),
           "systemStats keeps the chosen order, drops repeats and readings it does not know")
    expect(parse(#"{"items":[{"type":"systemStats","readings":["disk"]}]}"#)?.first?.type
           == .systemStats(readings: StatsLayout.defaultReadings, interval: StatsLayout.defaultInterval),
           "systemStats with nothing it knows falls back to the default readings")
    expect(parse(#"{"items":[{"type":"systemStats","interval":0.1}]}"#)?.first?.type
           == .systemStats(readings: StatsLayout.defaultReadings, interval: 2),
           "systemStats interval is clamped to System Monitor's 2 s floor")
    expect(parse(#"{"items":[{"type":"systemStats","interval":9999}]}"#)?.first?.type
           == .systemStats(readings: StatsLayout.defaultReadings, interval: 60),
           "systemStats interval is clamped to 60 s")

    let items: [Item] = [
        Item(type: .outputDevice(showName: true), align: .left),
        Item(type: .outputDevice(showName: false)),
        Item(type: .micMute),
        Item(type: .keepAwake, align: .right),
        Item(type: .frontAppVolume),
        Item(type: .systemStats(readings: [.temperature, .power, .network], interval: 7)),
        Item(type: .agentUsage(agent: "claude")),
        Item(type: .agentUsage(agent: "auto")),
        Item(type: .dictation),
    ]
    expect(roundTrip(items) == items, "every toy widget round-trips through the config writer")

    let json = (try? encodeConfig([Item(type: .outputDevice(showName: false)), Item(type: .agentUsage(agent: "auto"))]))
        .flatMap { String(data: $0, encoding: .utf8) } ?? ""
    expect(!json.contains("showName") && !json.contains("\"agent\""),
           "defaults are not written, so hand-edited files stay clean")

    expect(requiresAccessibility(items) == false, "the toy widgets need no Accessibility permission")

    suite("Toy widgets: hold-and-slide on buttons")
    let up = #"{"items":[{"type":"button","icon":"sun","tap":{"type":"hidKey","key":"brightnessUp"},"holdSlide":true}]}"#
    let button = parse(up)?.first
    expect(button?.holdSlide == true, "a button reads holdSlide")
    expect(button?.holdSlideTarget == .brightness, "brightnessUp slides the display")
    expect(button?.slidesOnHold == true, "an opted-in brightness button slides on hold")
    expect(parse(up.replacingOccurrences(of: "brightnessUp", with: "illuminationDown"))?.first?.holdSlideTarget
           == .keyboardLight, "illumination keys slide the keyboard backlight")
    expect(parse(up.replacingOccurrences(of: "brightnessUp", with: "volumeUp"))?.first?.slidesOnHold == false,
           "a volume key has no hold-and-slide here (the mute button owns it)")
    expect(parse(up.replacingOccurrences(of: ",\"holdSlide\":true", with: ""))?.first?.slidesOnHold == false,
           "it is off unless the config opts in")
    expect(Item(type: .escape, tap: .hidKey(.brightnessUp), holdSlide: true).slidesOnHold == false,
           "only a button slides")
    expect(roundTrip([Item(type: .button(title: ""), icon: "sun", tap: .hidKey(.illuminationUp), holdSlide: true)])?
               .first?.holdSlide == true, "holdSlide round-trips")
    let off = (try? encodeConfig([Item(type: .button(title: "x"), tap: .hidKey(.brightnessUp))]))
        .flatMap { String(data: $0, encoding: .utf8) } ?? ""
    expect(!off.contains("holdSlide"), "holdSlide is not written when off")
    let toggled = Item(type: .button(title: "x"), tap: .hidKey(.brightnessUp)).with(holdSlide: true)
    expect(toggled.holdSlide && toggled.tap == .hidKey(.brightnessUp), "with(holdSlide:) changes only that")
}

// MARK: - Registry

private func runToyWidgetRegistryTests() {
    suite("Toy widgets: registry")
    let types: [ItemType] = [
        .outputDevice(showName: false), .micMute, .keepAwake, .frontAppVolume,
        .systemStats(readings: StatsLayout.defaultReadings, interval: 5), .agentUsage(agent: "auto"), .dictation,
    ]
    for type in types {
        guard let d = WidgetRegistry.descriptor(for: type) else {
            expect(false, "descriptor exists for \(type.identifierSuffix)")
            continue
        }
        expect(d.typeID == type.identifierSuffix, "typeID matches the wire name for \(d.typeID)")
        expect(d.group == .toys, "\(d.typeID) is in the Tinker toys group")
        expect(d.blurb.contains("needs "), "\(d.typeID)'s blurb names the toy it needs", d.blurb)
        expect(!d.name.isEmpty && !d.supportsActions && !d.supportsBackground && !d.isFillCapable(Item(type: type)),
               "\(d.typeID) has fixed behaviour: no actions, no background, no fill")
        expect(d.previewWidth(Item(type: type)) >= 24, "\(d.typeID) has a preview width")
    }
    expect(WidgetRegistry.all.filter { $0.group == .toys }.count == 7, "seven toy widgets in the catalogue")
    func width(_ type: ItemType) -> CGFloat {
        WidgetRegistry.descriptor(for: type)?.previewWidth(Item(type: type)) ?? 0
    }
    expect(width(.systemStats(readings: [.cpu], interval: 5))
           < width(.systemStats(readings: [.cpu, .memory, .network], interval: 5)),
           "system stats grows with its readings")
    expect(width(.outputDevice(showName: true)) > width(.outputDevice(showName: false)),
           "an output widget with a name is wider than the glyph alone")
}

// MARK: - Faces

private func runToyWidgetFaceTests() {
    suite("Toy widgets: when the toy is off")
    expect(ToyWidgetHint.title(toyName: "Sound Devices") == "Sound Devices Is Off", "off title")
    expect(ToyWidgetHint.subtitle(toyName: "Sound Devices") == "Switch on Sound Devices in Tinker's settings",
           "off hint names the toy and where to switch it on")
    expect(ToyWidgetHint.alpha(toyIsOn: false) < ToyWidgetHint.alpha(toyIsOn: true), "an off widget is dimmed")

    suite("Toy widgets: output kind")
    expect(OutputKind.classify(transport: .builtIn, name: "MacBook Pro Speakers") == .speakers, "built-in speakers")
    expect(OutputKind.classify(transport: .builtIn, name: "External Headphones") == .headphones,
           "the headphone jack is headphones")
    expect(OutputKind.classify(transport: .bluetooth, name: "AirPods Pro") == .headphones,
           "AirPods are headphones, not just Bluetooth")
    expect(OutputKind.classify(transport: .bluetooth, name: "Beats Studio") == .headphones, "Beats are headphones")
    expect(OutputKind.classify(transport: .bluetooth, name: "JBL Flip 6") == .bluetooth, "a Bluetooth speaker")
    expect(OutputKind.classify(transport: .display, name: "DELL U2723QE") == .display, "HDMI / DisplayPort audio")
    expect(OutputKind.classify(transport: .airPlay, name: "Living Room") == .airPlay, "AirPlay")
    expect(OutputKind.classify(transport: .usb, name: "Scarlett 2i2") == .speakers, "a USB interface is speakers")
    expect(OutputKind.classify(transport: .other, name: "") == .speakers, "anything else is speakers")
    expect(Set(OutputKind.allCases.map(\.glyph)).count == OutputKind.allCases.count, "every kind has its own glyph")

    suite("Toy widgets: output short name")
    expect(OutputKind.shortName("MacBook Pro Speakers", maxLength: 12) == "MacBook Pro…", "long names are cut",
           OutputKind.shortName("MacBook Pro Speakers", maxLength: 12))
    expect(OutputKind.shortName("AirPods", maxLength: 12) == "AirPods", "short names stay whole")
    expect(OutputKind.shortName("  Studio  ") == "Studio", "whitespace is trimmed")
    expect(OutputKind.shortName("   ") == "Output", "a blank name reads Output")
    expect(OutputKind.shortName("Exactly12chr", maxLength: 12) == "Exactly12chr", "a name of exactly the limit fits")
    expect(OutputDeviceLayout.width(showName: true) > OutputDeviceLayout.width(showName: false), "name widens the chip")

    suite("Toy widgets: microphone")
    expect(MicMuteFace.glyph(muted: true) == "mic-off" && MicMuteFace.glyph(muted: false) == "mic", "mic glyphs")

    suite("Toy widgets: Keep Awake")
    expect(KeepAwakeFace.label(.idle) == nil, "no label without a session")
    expect(KeepAwakeFace.label(.holding(remaining: nil)) == "∞", "a session with no end reads ∞")
    expect(KeepAwakeFace.label(.holding(remaining: 45 * 60)) == "45m", "45 minutes")
    expect(KeepAwakeFace.label(.holding(remaining: 45 * 60 - 1)) == "45m", "rounded up to the minute")
    expect(KeepAwakeFace.label(.holding(remaining: 30)) == "1m", "under a minute still reads 1m")
    expect(KeepAwakeFace.label(.holding(remaining: 0)) == "1m", "never 0m while a session runs")
    expect(KeepAwakeFace.label(.holding(remaining: 3600)) == "1h", "an exact hour")
    expect(KeepAwakeFace.label(.holding(remaining: 3600 + 5 * 60)) == "1h 05m", "hours and zero-padded minutes")
    expect(KeepAwakeFace.label(.paused(remaining: 2 * 3600 + 15 * 60)) == "2h 15m", "paused still shows the time")
    expect(KeepAwakeFace.label(.holding(remaining: 500 * 3600)) == "99h+", "absurd lengths are capped")
    expect(KeepAwakeFace.label(.holding(remaining: .infinity)) == "∞", "an infinite time reads ∞")
    expect(KeepAwakeFace.State.idle.isRunning == false && KeepAwakeFace.State.paused(remaining: 1).isRunning,
           "paused counts as a running session")
    expect(KeepAwakeFace.alpha(.idle) < KeepAwakeFace.alpha(.paused(remaining: nil))
           && KeepAwakeFace.alpha(.paused(remaining: nil)) < KeepAwakeFace.alpha(.holding(remaining: nil)),
           "the cup is faint idle, softer paused, full holding")

    expect(KeepAwakeFace.nextRefresh(.idle) == nil, "an idle cup never refreshes")
    expect(KeepAwakeFace.nextRefresh(.holding(remaining: nil)) == nil, "∞ never changes by itself")
    for remaining in stride(from: 1.0, through: 7200.0, by: 13.7) {
        let state = KeepAwakeFace.State.holding(remaining: remaining)
        guard let delay = KeepAwakeFace.nextRefresh(state) else {
            expect(false, "a timed session has a next refresh at \(remaining)")
            break
        }
        expect(delay >= 1 && delay <= 60, "refresh is within 1...60 s at \(remaining)", "\(delay)")
        if delay < 1 || delay > 60 { break }
        // Just before the refresh the label is the same; just after, it has turned over (or the
        // session is over).
        let before = KeepAwakeFace.label(.holding(remaining: remaining - delay + 0.3))
        let now = KeepAwakeFace.label(state)
        // A refresh clamped up to its one-second floor may land just after the turnover.
        if before != now && delay > 1 {
            expect(false, "the label holds until the refresh at \(remaining)", "\(String(describing: now)) → \(String(describing: before))")
            break
        }
    }
    let from180 = KeepAwakeFace.nextRefresh(.holding(remaining: 180)) ?? 0
    expect(from180 > 59 && from180 <= 60, "on a minute boundary it refreshes in a minute", "\(from180)")
    let from125 = KeepAwakeFace.nextRefresh(.holding(remaining: 125)) ?? 0
    expect(from125 > 5 && from125 < 6, "from 2m05s (shown 3m) it refreshes when 2m starts", "\(from125)")
    let from12 = KeepAwakeFace.nextRefresh(.holding(remaining: 12)) ?? 99
    expect(from12 >= 1 && from12 <= 12.5, "in the last minute it waits for the end, not a minute", "\(from12)")

    // The widget gives the label a fixed box sized for "12h 30m" (measured at 11 pt semibold digits);
    // a longer label would be clipped, so no session length may read longer than seven characters.
    var longest = 0
    for minutes in stride(from: 1, through: 120 * 60, by: 7) {
        longest = max(longest, KeepAwakeFace.label(.holding(remaining: Double(minutes) * 60))?.count ?? 0)
    }
    expect(longest <= 7, "no Keep Awake label is longer than 7 characters", "\(longest)")

    suite("Toy widgets: front app volume")
    expect(FrontAppVolumeFace.barFraction(volume: 1, muted: false) == 0.5, "100% is half the 0-200% bar")
    expect(FrontAppVolumeFace.barFraction(volume: 2, muted: false) == 1, "200% fills the bar")
    expect(FrontAppVolumeFace.barFraction(volume: 5, muted: false) == 1, "over 200% is clamped")
    expect(FrontAppVolumeFace.barFraction(volume: 1, muted: true) == 0, "a muted app's bar is empty")
    expect(FrontAppVolumeFace.barFraction(volume: .nan, muted: false) == 0, "a NaN volume is an empty bar")
    expect(FrontAppVolumeFace.volume(forTrack: 0.5) == 1 && FrontAppVolumeFace.volume(forTrack: 1) == 2
           && FrontAppVolumeFace.volume(forTrack: -1) == 0, "the slide track covers 0-200%")
    expect(FrontAppVolumeFace.track(forVolume: 1) == 0.5 && FrontAppVolumeFace.track(forVolume: 3) == 1,
           "and back")
    expect(FrontAppVolumeFace.iconAlpha(muted: true) < FrontAppVolumeFace.iconAlpha(muted: false), "muted dims the icon")

    suite("Toy widgets: system stats")
    expect(StatsLayout.normalized([]) == StatsLayout.defaultReadings, "no readings reads as the default")
    expect(StatsLayout.normalized([.cpu, .cpu, .power]) == [.cpu, .power], "repeats are dropped, order kept")
    expect(StatsLayout.normalized(StatsReading.allCases).count == StatsLayout.maxReadings, "at most four readings")
    expect(StatsLayout.clampInterval(0) == 2 && StatsLayout.clampInterval(1000) == 60 && StatsLayout.clampInterval(10) == 10,
           "interval clamps to 2...60")
    expect(StatsLayout.clampInterval(.nan) == StatsLayout.defaultInterval, "a NaN interval is the default")
    expect(StatsLayout.width([.cpu]) < StatsLayout.width([.cpu, .memory]), "width grows with each column")
    expect(StatsLayout.columnWidth(.network) > StatsLayout.columnWidth(.cpu), "the network column is wider")
    // Measured text widths at the widget's fonts: "100%" 36 pt, "\u{2212}8.1W" 40, "105\u{00B0}" 30, "\u{2193}999M" 38.
    expect(StatsLayout.columnWidth(.cpu) >= 36 && StatsLayout.columnWidth(.memory) >= 36,
           "a full CPU or memory reading (100%) fits its column")
    expect(StatsLayout.columnWidth(.power) >= 40, "a discharge under 10 W (\u{2212}8.1W) fits its column")
    expect(StatsLayout.columnWidth(.temperature) >= 30 && StatsLayout.columnWidth(.network) >= 38,
           "temperature and network readings fit their columns")
    expect(StatsFormat.power(watts: nil) == "—" && StatsFormat.power(watts: .nan) == "—", "unknown power is a dash")
    expect(StatsFormat.power(watts: 0.1) == "0W", "a resting battery reads 0W")
    expect(StatsFormat.power(watts: 12.4) == "+12W", "charging is positive")
    expect(StatsFormat.power(watts: -8.14) == "\u{2212}8.1W", "discharging is negative with one decimal under 10 W")
    expect(StatsFormat.power(watts: -23.6) == "\u{2212}24W", "whole watts from 10 W")
    expect(StatsFormat.clampedFraction(1.4) == 1 && StatsFormat.clampedFraction(-1) == 0
           && StatsFormat.clampedFraction(nil) == nil && StatsFormat.clampedFraction(.infinity) == nil,
           "bar fractions are clamped or absent")
    expect(Set(StatsReading.allCases.map(\.label)).count == StatsReading.allCases.count, "every reading has its own label")

    suite("Toy widgets: agent usage")
    let claude = AgentUsageFace.Input(agent: "claude", name: "Claude", short: "1.2M today", level: nil)
    let codex = AgentUsageFace.Input(agent: "codex", name: "Codex", short: "300k today", level: 0.62)
    expect(AgentUsageFace.pick([claude, codex], choice: "auto")?.agent == "codex", "auto prefers the agent with a limit")
    expect(AgentUsageFace.pick([claude], choice: "auto")?.agent == "claude", "auto falls back to the first with data")
    expect(AgentUsageFace.pick([claude, codex], choice: "claude")?.agent == "claude", "a named agent is picked")
    expect(AgentUsageFace.pick([codex], choice: "claude") == nil, "a named agent with no data picks nothing")
    expect(AgentUsageFace.pick([], choice: "auto") == nil, "nothing to pick from")
    expect(AgentUsageFace.pick([codex, AgentUsageFace.Input(agent: "claude", name: "Claude", short: "x", level: 0.9)],
                               choice: "AUTO")?.agent == "claude", "auto picks the highest level, any case")
    expect(AgentUsageFace.face(codex) == AgentUsageFace.Face(title: "Codex", value: "62%", level: 0.62),
           "a limit shows its percentage and a bar")
    expect(AgentUsageFace.face(claude) == AgentUsageFace.Face(title: "Claude", value: "1.2M today", level: nil),
           "no limit shows the tokens and no bar")
    expect(AgentUsageFace.face(nil).value == "—" && AgentUsageFace.face(nil).level == nil, "no data is a dash")
    expect(AgentUsageFace.face(AgentUsageFace.Input(agent: "codex", name: "Codex", short: "", level: 1.7)).level == 1,
           "a level past 100% is clamped")

    suite("Toy widgets: dictation")
    expect(DictationFace.isRecording(.listening) && !DictationFace.isRecording(.idle)
           && !DictationFace.isRecording(.finishing), "only listening is the recording state")
    expect(DictationFace.alpha(.preparing) < DictationFace.alpha(.idle) && DictationFace.alpha(.finishing) < 1,
           "getting ready and finishing look busy")
}

// MARK: - Hold and slide styles

private func runToyWidgetHoldSlideTests() {
    suite("Toy widgets: hold-and-slide styles")
    expect(HoldSlide().style == .volume, "the default style is volume (the mute button)")
    expect(HoldSlide.Style.appVolume.fullScale == 2 && HoldSlide.Style.volume.fullScale == 1
           && HoldSlide.Style.brightness.fullScale == 1, "only an app's volume goes to 200%")
    expect(HoldSlide.glyph(style: .brightness, level: 0.2, muted: false) == "sun-dim", "a low sun")
    expect(HoldSlide.glyph(style: .brightness, level: 0.9, muted: false) == "sun", "a full sun")
    expect(HoldSlide.glyph(style: .brightness, level: 0, muted: true) == "sun-dim", "mute means nothing to a display")
    expect(HoldSlide.glyph(style: .keyboardLight, level: 0.5, muted: false) == "keyboard", "the keyboard")
    expect(HoldSlide.glyph(style: .appVolume, level: 0.7, muted: false) == "volume-2", "an app's volume is a speaker")
    expect(HoldSlide.glyph(style: .volume, level: 0.3, muted: true) == "volume-x", "a muted speaker")

    var slide = HoldSlide(style: .brightness)
    slide.begin()
    expect(slide.style == .brightness, "begin keeps the style")
    _ = slide.deviceReported(level: 0.5, muted: false)
    _ = slide.move(x: 100)
    let write = slide.move(x: 150)
    expect(write != nil && abs((write?.level ?? 0) - 0.75) < 0.001, "brightness slides relative to its start", "\(String(describing: write))")
    expect(slide.display?.style == .brightness && slide.display?.glyph == "sun", "the display carries its style")
    expect(write?.unmute == false, "a display has no mute to clear")
    _ = slide.end()
    expect(slide.style == .brightness && slide.phase == .idle, "end keeps the style too")

    var app = HoldSlide(style: .appVolume)
    app.begin()
    _ = app.deviceReported(level: FrontAppVolumeFace.track(forVolume: 1.0), muted: true)
    _ = app.move(x: 10)
    let up = app.move(x: 30)
    expect(up?.unmute == true, "sliding up on a muted app unmutes it")
    expect(abs(FrontAppVolumeFace.volume(forTrack: up?.level ?? 0) - 1.2) < 0.01,
           "20 points on a 200-point track is 10% of 200%", "\(String(describing: up))")
}
