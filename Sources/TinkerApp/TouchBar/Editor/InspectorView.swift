import TouchBarCore
import SwiftUI

private typealias BarAlignment = TouchBarCore.Alignment

/// The detail panel under the preview strips: friendly editing for whichever item is selected.
/// Sections: what the item is (+ Remove), Position & size, type-specific Options, Tap/Hold
/// actions (only for widgets that actually run them), and an Advanced disclosure.
struct InspectorView: View {
    @ObservedObject var model: EditorModel

    var body: some View {
        if let row = model.selectedRow {
            Form {
                headerSection(row)
                positionSizeSection(row)
                optionsSection(row)
                if supportsActions(row.item.type) {
                    ActionEditor(title: "Tap action", action: row.item.tap) { action in
                        model.updateSelected { $0 = $0.with(tap: .some(action)) }
                    }
                    // A button that slides on hold has no hold action: the slider replaces it.
                    if !row.item.slidesOnHold {
                        ActionEditor(title: "Hold action", action: row.item.longTap) { action in
                            model.updateSelected { $0 = $0.with(longTap: .some(action)) }
                        }
                    }
                }
                advancedSection(row)
            }
            .formStyle(.grouped)
        } else {
            ContentUnavailableView(
                "Nothing selected",
                systemImage: "cursorarrow.click",
                description: Text("Click an item in the preview above to edit it, or use “Add item”.")
            )
        }
    }

    // MARK: - What is this item

    private func headerSection(_ row: EditorRow) -> some View {
        Section {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ItemCatalog.name(row.item.type)).font(.headline)
                    Text(ItemCatalog.blurb(row.item.type))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(role: .destructive) {
                    model.removeSelected()
                } label: {
                    Label("Remove", systemImage: "trash")
                }
            }
        }
    }

    // MARK: - Position & size

    private func positionSizeSection(_ row: EditorRow) -> some View {
        Section("Position & size") {
            Picker("Position", selection: Binding(
                get: { row.item.align },
                set: { value in model.updateSelected { $0 = $0.with(align: value) } }
            )) {
                Text("Left").tag(BarAlignment.left)
                Text("Center").tag(BarAlignment.center)
                Text("Right").tag(BarAlignment.right)
            }
            .pickerStyle(.segmented)

            sizeControls(row)
        }
    }

    /// The three honest size states an item can be in. Which ones an item offers depends on
    /// what its REAL widget supports: fill only works for centre items (the bar only stretches
    /// its centre group), and fixed width only for widgets whose code actually reads it —
    /// offering anything else would show a change the hardware ignores.
    private enum SizeMode: String, CaseIterable {
        case automatic = "Automatic"
        case fill = "Fill space"
        case fixed = "Fixed width"
    }

    /// Fill is real only for fill-capable items sitting in the centre group.
    private func canFill(_ item: Item) -> Bool {
        item.isFillCapable && item.align == .center
    }

    private func sizeMode(_ item: Item) -> SizeMode {
        if item.type.supportsPinnedWidth, item.width != nil { return .fixed }
        if canFill(item), item.effectiveWeight != nil { return .fill }
        return .automatic
    }

    private func sizeModes(_ item: Item) -> [SizeMode] {
        var modes: [SizeMode] = []
        // nowPlaying/visualizer in the centre always fill — "automatic" would be a lie.
        if !(canFill(item) && item.type.defaultWeight != nil) { modes.append(.automatic) }
        if canFill(item) { modes.append(.fill) }
        if item.type.supportsPinnedWidth { modes.append(.fixed) }
        return modes
    }

    @ViewBuilder
    private func sizeControls(_ row: EditorRow) -> some View {
        let item = row.item
        let modes = sizeModes(item)
        if modes.count > 1 {
            Picker("Size", selection: Binding(
                get: { sizeMode(item) },
                set: { mode in
                    model.updateSelected {
                        switch mode {
                        case .automatic: $0 = $0.with(width: .some(nil), weight: .some(nil))
                        case .fill: $0 = $0.with(width: .some(nil), weight: .some($0.effectiveWeight ?? 1))
                        // Clear any lingering weight too, or blanking the width field later
                        // would silently flip the item back to Fill.
                        case .fixed: $0 = $0.with(width: .some(estimatedNaturalWidth($0)), weight: .some(nil))
                        }
                    }
                }
            )) {
                ForEach(modes, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
        }

        switch sizeMode(item) {
        case .fill:
            Slider(value: Binding(
                get: { item.effectiveWeight ?? 1 },
                set: { value in model.updateSelected { $0 = $0.with(weight: .some(value)) } }
            ), in: 0.2...8) {
                Text("Share of space: \(String(format: "%.1f", item.effectiveWeight ?? 1))×")
            }
            Text("Filling items split the bar's free space by their shares.")
                .font(.caption).foregroundStyle(.secondary)
        case .fixed:
            OptionalNumberField(label: "Width (points)", value: item.width, placeholder: "auto") { value in
                model.updateSelected {
                    // Blanking the field means "back to automatic" — clear weight as well so a
                    // stale share doesn't resurrect Fill.
                    $0 = value == nil ? $0.with(width: .some(nil), weight: .some(nil))
                                      : $0.with(width: .some(value))
                }
            }
            Text("Tip: drag the line between two buttons in the preview to resize by eye.")
                .font(.caption).foregroundStyle(.secondary)
        case .automatic:
            Text("Sized to its content.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: - Options

    @ViewBuilder
    private func optionsSection(_ row: EditorRow) -> some View {
        switch row.item.type {
        case .button(let title):
            Section("Options") {
                TextField("Title", text: Binding(
                    get: { title },
                    set: { value in model.updateSelected { $0 = $0.with(type: .button(title: value)) } }
                ))
                iconMenu(row)
                holdSlideControls(row)
            }

        case .shellButton(let script, let interval):
            Section("Options") {
                ShellButtonFields(script: script, interval: interval) { newScript, newInterval in
                    model.updateSelected { $0 = $0.with(type: .shellButton(script: newScript, interval: newInterval)) }
                }
            }

        case .clock(let format):
            Section("Options") {
                TextField("Time format", text: Binding(
                    get: { format },
                    set: { value in model.updateSelected { $0 = $0.with(type: .clock(format: value)) } }
                ))
                formatCaption
            }

        case .clockBattery(let format):
            Section("Options") {
                TextField("Time format", text: Binding(
                    get: { format },
                    set: { value in model.updateSelected { $0 = $0.with(type: .clockBattery(format: value)) } }
                ))
                formatCaption
                Text("Tap the clock on the bar to flip between 24-hour and tinted 12-hour.")
                    .font(.caption).foregroundStyle(.secondary)
            }

        case .spacer(let size):
            Section("Options") {
                Picker("Width", selection: Binding(
                    get: { size },
                    set: { value in model.updateSelected { $0 = $0.with(type: .spacer(size: value)) } }
                )) {
                    Text("Small (16pt)").tag(SpacerSize.small)
                    Text("Large (36pt)").tag(SpacerSize.large)
                    Text("Flexible (expands)").tag(SpacerSize.flexible)
                }
            }

        case .nowPlaying(let maxLength, let controls):
            Section("Options") {
                Stepper("Longest title: \(maxLength) characters", value: Binding(
                    get: { maxLength },
                    set: { value in
                        model.updateSelected {
                            $0 = $0.with(type: .nowPlaying(maxLength: min(100, max(1, value)), controls: controls))
                        }
                    }
                ), in: 1...100)
                Toggle("Show previous / next buttons", isOn: Binding(
                    get: { controls },
                    set: { value in
                        model.updateSelected { $0 = $0.with(type: .nowPlaying(maxLength: maxLength, controls: value)) }
                    }
                ))
            }
            Section("Lyrics timing") {
                Slider(value: Binding(
                    get: { UserDefaults.standard.double(forKey: "MyTouchBar.lyricsExtraDelay") },
                    set: { UserDefaults.standard.set(max(0, min(2, $0)), forKey: "MyTouchBar.lyricsExtraDelay") }
                ), in: 0...1, step: 0.05) {
                    Text("Extra delay before each line")
                } minimumValueLabel: {
                    Text("0s").font(.caption2).foregroundStyle(.secondary)
                } maximumValueLabel: {
                    Text("1s").font(.caption2).foregroundStyle(.secondary)
                }
                Text("LRCLIB's community timestamps can run slightly ahead of Spotify's own lyrics on some tracks. Raise this if the karaoke lines flip before Spotify's do — it applies to the very next line, no rebuild needed.")
                    .font(.caption).foregroundStyle(.secondary)
            }

        case .visualizer(let bars, let realtime, let sensitivity):
            Section("Options") {
                Stepper("Bars: \(bars)", value: Binding(
                    get: { bars },
                    set: { value in
                        model.updateSelected {
                            $0 = $0.with(type: .visualizer(bars: min(32, max(4, value)), realtime: realtime, sensitivity: sensitivity))
                        }
                    }
                ), in: 4...32)
                Toggle("React to real audio (asks for System Audio Recording)", isOn: Binding(
                    get: { realtime },
                    set: { value in
                        model.updateSelected {
                            $0 = $0.with(type: .visualizer(bars: bars, realtime: value, sensitivity: sensitivity))
                        }
                    }
                ))
                sensitivityControls(bars: bars, realtime: realtime, sensitivity: sensitivity)
            }

        case .appSwap(let apps):
            Section("Options") {
                AppSwapEditor(apps: apps) { newApps in
                    model.updateSelected { $0 = $0.with(type: .appSwap(apps: newApps)) }
                }
            }

        case .outputDevice(let showName):
            Section("Options") {
                Toggle("Show the output's name", isOn: Binding(
                    get: { showName },
                    set: { value in model.updateSelected { $0 = $0.with(type: .outputDevice(showName: value)) } }
                ))
                Text("Tap switches to the next output, the way Sound Devices' shortcut does.")
                    .font(.caption).foregroundStyle(.secondary)
            }

        case .systemStats(let readings, let interval):
            Section("Options") {
                statsControls(readings: readings, interval: interval)
            }

        case .agentUsage(let agent):
            Section("Options") {
                Picker("Agent", selection: Binding(
                    get: { AgentUsageFace.normalized(agent) },
                    set: { value in model.updateSelected { $0 = $0.with(type: .agentUsage(agent: value)) } }
                )) {
                    Text("Whichever is closest to a limit").tag("auto")
                    Text("Claude Code").tag("claude")
                    Text("Codex").tag("codex")
                }
                Text("Shows the share of its limit used, with a thin bar, or the tokens used today when it records no limit.")
                    .font(.caption).foregroundStyle(.secondary)
            }

        case .unknown(let name):
            Section("Options") {
                WarningLabel("“\(name)” isn't a widget this version knows. It stays in your config untouched.")
                    .font(.caption)
            }

        default:
            // escape, battery, volumeSlider, mediaControls, muteToggle, chromeControl,
            // terminalColor, albumArt, micMute, keepAwake, frontAppVolume, dictation — nothing to
            // configure beyond position/size.
            EmptyView()
        }
    }

    /// The hold-and-slide switch, for a button whose tap is a brightness or keyboard-backlight key.
    @ViewBuilder
    private func holdSlideControls(_ row: EditorRow) -> some View {
        if let target = row.item.holdSlideTarget {
            Toggle(target == .brightness ? "Hold and slide to set the brightness"
                                         : "Hold and slide to set the keyboard light", isOn: Binding(
                get: { row.item.holdSlide },
                set: { value in model.updateSelected { $0 = $0.with(holdSlide: value) } }
            ))
            Text("A still hold opens a slider over the bar; slide to set the level and lift to close it. It replaces the hold action. A quick drag still dims the screen.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Which System Monitor readings the stats widget shows (up to four), and how often.
    @ViewBuilder
    private func statsControls(readings: [StatsReading], interval: Int) -> some View {
        let chosen = StatsLayout.normalized(readings)
        ForEach(StatsReading.allCases, id: \.self) { reading in
            Toggle(reading.title, isOn: Binding(
                get: { chosen.contains(reading) },
                set: { on in
                    var next = chosen.filter { $0 != reading }
                    if on { next.append(reading) }
                    // Never empty (the widget would be blank) and never more than fit.
                    guard !next.isEmpty, next.count <= StatsLayout.maxReadings else { return }
                    model.updateSelected { $0 = $0.with(type: .systemStats(readings: next, interval: interval)) }
                }
            ))
            .disabled(!chosen.contains(reading) && chosen.count >= StatsLayout.maxReadings)
        }
        Stepper("Refresh every \(interval) s", value: Binding(
            get: { interval },
            set: { value in
                model.updateSelected {
                    $0 = $0.with(type: .systemStats(readings: chosen, interval: StatsLayout.clampInterval(Double(value))))
                }
            }
        ), in: StatsLayout.intervalRange)
        Text("Up to four readings. They are read only while the bar is showing, and System Monitor must be on.")
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func sensitivityControls(bars: Int, realtime: Bool, sensitivity: Float) -> some View {
        let setSensitivity: (Double) -> Void = { value in
            let s = Float(min(100, max(0, value)))
            model.updateSelected { $0 = $0.with(type: .visualizer(bars: bars, realtime: realtime, sensitivity: s)) }
        }
        HStack {
            Slider(value: Binding(get: { Double(min(5, sensitivity)) }, set: setSensitivity), in: 0...5) {
                Text("Sensitivity")
            }
            TextField("", value: Binding(get: { Double(sensitivity) }, set: setSensitivity),
                      format: .number.precision(.fractionLength(0...2)))
                .frame(width: 52)
                .multilineTextAlignment(.trailing)
            Text("×")
        }
        Text("How hard the bars react · slider up to 5×, type any higher number.")
            .font(.caption).foregroundStyle(.secondary)
    }

    /// Icon choice for a plain button: show its title, or one of the bundled template icons.
    private func iconMenu(_ row: EditorRow) -> some View {
        LabeledContent("Icon") {
            Menu {
                Button("None — show the title") {
                    model.updateSelected { $0 = $0.with(icon: .some(nil)) }
                }
                Divider()
                ForEach(TemplateIcons.names, id: \.self) { name in
                    Button {
                        model.updateSelected { $0 = $0.with(icon: .some(name)) }
                    } label: {
                        if let image = IconLibrary.image(named: name) {
                            Label { Text(IconLibrary.displayName(for: name)) } icon: { Image(nsImage: image) }
                        } else {
                            Text(IconLibrary.displayName(for: name))
                        }
                    }
                }
            } label: {
                Text(row.item.icon.map(IconLibrary.displayName(for:)) ?? "None — show the title")
            }
            .menuStyle(.borderlessButton)
            .frame(maxWidth: 220)
        }
    }

    private var formatCaption: some View {
        Text("HH:mm = 24-hour · hh:mm a = 12-hour · E dd MMM = day + date")
            .font(.caption).foregroundStyle(.secondary)
    }

    /// Only these widgets actually run tap/hold actions (see WidgetFactory) — everything else
    /// has built-in gestures, so offering action editors there would be a lie.
    ///
    /// Delegates to `WidgetRegistry`; an unrecognised type falls back to `false`.
    private func supportsActions(_ type: ItemType) -> Bool {
        WidgetRegistry.descriptor(for: type)?.supportsActions ?? false
    }

    // MARK: - Advanced

    /// Only widgets whose constructors actually take a background (see WidgetFactory) get the
    /// Advanced section — showing a colour field the widget ignores would be a dead control.
    ///
    /// Delegates to `WidgetRegistry`; an unrecognised type falls back to `false` (no section).
    @ViewBuilder
    private func advancedSection(_ row: EditorRow) -> some View {
        if WidgetRegistry.descriptor(for: row.item.type)?.supportsBackground ?? false {
            Section {
                DisclosureGroup("Advanced") {
                    OptionalTextField(label: "Background colour", value: row.item.background,
                                      placeholder: "#rrggbb") { value in
                        model.updateSelected { $0 = $0.with(background: .some(value)) }
                    }
                }
            }
        }
    }
}

private struct ShellButtonFields: View {
    let script: ScriptSource
    let interval: TimeInterval
    let onChange: (ScriptSource, TimeInterval) -> Void

    private var isFile: Bool { if case .file = script { return true } else { return false } }

    var body: some View {
        Picker("Script from", selection: Binding(
            get: { isFile },
            set: { onChange($0 ? .file("") : .inline(""), interval) }
        )) {
            Text("Typed here").tag(false)
            Text("A file").tag(true)
        }
        .pickerStyle(.segmented)

        switch script {
        case .inline(let text):
            TextField("Script", text: Binding(get: { text }, set: { onChange(.inline($0), interval) }),
                      axis: .vertical)
                .lineLimit(2...6)
                .font(.system(.body, design: .monospaced))
        case .file(let path):
            TextField("Path", text: Binding(get: { path }, set: { onChange(.file($0), interval) }))
                .font(.system(.body, design: .monospaced))
        }

        TextField("Refresh every (seconds)", value: Binding(
            get: { interval },
            set: { onChange(script, max(1, $0)) }
        ), format: .number)
    }
}

/// A text field bound to an optional String: empty text means nil.
private struct OptionalTextField: View {
    let label: String
    let value: String?
    let placeholder: String
    let onChange: (String?) -> Void

    var body: some View {
        TextField(label, text: Binding(
            get: { value ?? "" },
            set: { onChange($0.isEmpty ? nil : $0) }
        ), prompt: Text(placeholder))
    }
}

/// A number field bound to an optional Double: empty text means nil (i.e. "auto").
///
/// `Double("inf")`, `Double("nan")` and `Double("1e999")` all parse successfully, and JSON
/// cannot represent any of them — so reject non-finite and negative values here rather
/// than letting them reach the encoder.
private struct OptionalNumberField: View {
    let label: String
    let value: Double?
    let placeholder: String
    let onChange: (Double?) -> Void

    var body: some View {
        TextField(label, text: Binding(
            get: { value.map { String(format: "%g", $0) } ?? "" },
            set: { text in
                let trimmed = text.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { return onChange(nil) }
                guard let parsed = Double(trimmed), parsed.isFinite, parsed >= 0 else { return }
                onChange(parsed)
            }
        ), prompt: Text(placeholder))
    }
}
