import AppKit
import TouchBarCore
import SwiftUI

/// A resize in progress: the two neighbouring rows and their widths (bar points) when the drag
/// began, so each `onChanged` sets an absolute width from the cumulative translation.
private struct ResizeDrag {
    let leftID: EditorRow.ID
    let rightID: EditorRow.ID
    let baseLeft: Double
    let baseRight: Double
}

/// A tile reorder-drag in progress, scoped to the strip it started in.
private struct ReorderDrag: Equatable {
    let rowID: EditorRow.ID
    let strip: String?
}

/// While a tile-drag is live: which strip it's in and the on-screen x of the prospective
/// insertion point, drawn as a vertical accent caret between the tiles.
private struct InsertionCaret: Equatable {
    let strip: String?
    let x: CGFloat
}

/// The reference bar width (bar points) the preview lays out in before scaling to the strip.
/// Roughly the usable width a third-party Touch Bar item gets, so fixed vs fill proportions read
/// realistically.
private let previewBarWidth: Double = 780
private let previewBarHeight: CGFloat = 30
/// Vertical room above each strip for the item-name captions (the names sit ON TOP of the
/// tiles, so the tiles themselves can render like the real bar).
private let previewLabelZone: CGFloat = 14

/// The preview-first editor: the strips ARE the editor. One interactive strip per real bar
/// state (the bar looks different in Chrome / Terminal / Zed / everywhere else), a plain-English
/// "+ Add item" catalog, and a friendly detail panel (InspectorView) below for the selection.
///
/// Tahoe layout: "Add item" and "New button" live in the window's unified glass toolbar (the
/// hosting view bridges `.toolbar` and `.navigationTitle` into the NSWindow). The preview strips
/// and the status line are safe-area bars pinned over the inspector, whose Form scrolls under
/// them behind a soft scroll-edge effect instead of stopping at hard dividers.
struct EditorView: View {
    @ObservedObject var model: EditorModel
    @StateBox private var resize: ResizeDrag?
    /// The tile mid-reorder, scoped to one strip — the same row renders in several state strips,
    /// and only the copy actually being dragged should dim.
    @StateBox private var reorder: ReorderDrag?
    /// The live insertion point for the tile-drag above: which strip it's in and where it would
    /// land, so the caret only draws in the strip actually being dragged.
    @StateBox private var reorderCaret: InsertionCaret?
    @StateBox private var addingItem = false
    @StateBox private var showingWizard = false

    var body: some View {
        InspectorView(model: model)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            .safeAreaBar(edge: .top) { previewCanvas }
            .safeAreaBar(edge: .bottom) { statusLine }
            .toolbar { editorToolbar }
            .navigationTitle("Touch Bar Editor")
            .sheet(isPresented: $showingWizard) {
                NewButtonWizard(model: model)
            }
            .frame(minWidth: 860, minHeight: 560)
    }

    // MARK: - Toolbar

    /// The two ways to add to the bar, as the window's primary actions. "New button" (the
    /// custom-button wizard) is the prominent one; "Add item" opens the built-in catalog as a
    /// popover anchored to its toolbar item. Both keep their titles: two "+" icons side by
    /// side would be ambiguous.
    @ToolbarContentBuilder
    private var editorToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                addingItem = true
            } label: {
                Label("Add item", systemImage: "plus")
                    .labelStyle(.titleAndIcon)
            }
            .help("Add a built-in item: clock, battery, media controls, visualizer…")
            .popover(isPresented: $addingItem, arrowEdge: .bottom) { addCatalog }

            Button {
                showingWizard = true
            } label: {
                Label("New button", systemImage: "plus.rectangle.on.rectangle")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.glassProminent)
            .help("Make your own button: a shortcut, an app, a script…")
        }
    }

    // MARK: - Preview canvas

    private var previewCanvas: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Your Touch Bar").font(.headline)
                Text("Click an item to edit · drag an item to reorder it within its side · drag the line between two buttons to resize")
                    .font(.caption).foregroundStyle(.secondary)
            }

            ForEach(barStates, id: \.label) { state in
                labeledStrip(state.label, rows: state.rows)
            }
        }
        .padding(12)
    }

    /// The real states the bar switches between. The app-context buttons are mutually exclusive
    /// faces of one slot: Chrome's control only shows while Chrome is frontmost, Terminal's only
    /// in Terminal, Zed's only in Zed, and the Desktop button only everywhere else — so with any
    /// of them present the bar has multiple looks, one strip each. With none, a single unlabeled
    /// strip is the whole story.
    private var barStates: [(label: String?, rows: [EditorRow])] {
        func has(_ match: (ItemType) -> Bool) -> Bool { model.rows.contains { match($0.item.type) } }
        let hasChrome = has { if case .chromeControl = $0 { return true } else { return false } }
        let hasTerminal = has { if case .terminalColor = $0 { return true } else { return false } }
        let hasZed = has { if case .zedControl = $0 { return true } else { return false } }
        let hasDesktop = has { if case .desktopControl = $0 { return true } else { return false } }
        func visible(chrome: Bool, terminal: Bool, zed: Bool) -> [EditorRow] {
            model.rows.filter { row in
                switch row.item.type {
                case .chromeControl: return chrome
                case .terminalColor: return terminal
                case .zedControl: return zed
                case .desktopControl: return !chrome && !terminal && !zed   // the "everywhere else" face
                default: return true
                }
            }
        }
        guard hasChrome || hasTerminal || hasZed || hasDesktop else { return [(nil, model.rows)] }
        var states: [(label: String?, rows: [EditorRow])] = []
        if hasChrome { states.append(("In Chrome", visible(chrome: true, terminal: false, zed: false))) }
        if hasTerminal { states.append(("In Terminal", visible(chrome: false, terminal: true, zed: false))) }
        if hasZed { states.append(("In Zed", visible(chrome: false, terminal: false, zed: true))) }
        states.append((Self.defaultStripLabel, visible(chrome: false, terminal: false, zed: false)))
        return states
    }

    /// The label of the strip shown outside Chrome, Terminal and Zed.
    private static let defaultStripLabel = "Everywhere else"

    /// False only for the four widgets `barStates` treats as mutually exclusive faces of one
    /// slot — every other row renders identically whichever app-context strip it's shown in.
    private func isSameInEveryContext(_ item: Item) -> Bool {
        switch item.type {
        case .chromeControl, .terminalColor, .zedControl, .desktopControl: return false
        default: return true
        }
    }

    @ViewBuilder
    private func labeledStrip(_ label: String?, rows: [EditorRow]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let label {
                Text(label).font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            }
            barStrip(label, rows: rows)
        }
    }

    /// One interactive bar strip: tap selects, tile-drag reorders within the item's zone,
    /// divider-drag resizes two fixed neighbours. Selection is shared across all strips.
    @ViewBuilder
    private func barStrip(_ stripLabel: String?, rows stripRows: [EditorRow]) -> some View {
        GeometryReader { geo in
            let items = stripRows.map(\.item)
            let layout = computePreviewLayout(items: items, barWidth: previewBarWidth)
            let scale = geo.size.width / layout.barWidth
            let barMidY = previewLabelZone + previewBarHeight / 2
            ZStack(alignment: .topLeading) {
                // Fully opaque: the strip depicts the hardware, and the inspector scrolls under it.
                RoundedRectangle(cornerRadius: 6).fill(Color.black)
                    .frame(width: geo.size.width, height: previewBarHeight)
                    .offset(y: previewLabelZone)
                if stripRows.isEmpty {
                    Text("Empty — use “Add item” to get started.")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.4))
                        .position(x: geo.size.width / 2, y: barMidY)
                }
                ForEach(layout.segments, id: \.index) { seg in
                    let row = stripRows[seg.index]
                    let dragging = ReorderDrag(rowID: row.id, strip: stripLabel)
                    let centerX = (seg.x + seg.width / 2) * scale
                    let tileWidth = max(6, seg.width * scale - 3)
                    // In an app strip ("In Chrome"/"In Terminal"/"In Zed"), every tile but the one
                    // context widget repeats the "Everywhere else" strip — dim those so the tile
                    // that actually changes stands out. "Everywhere else" is the bar most of the
                    // time, so it stays at full strength, and so does whatever is selected.
                    let dimmed = stripLabel != nil && stripLabel != Self.defaultStripLabel
                        && row.id != model.selection && isSameInEveryContext(row.item)
                    // The item's name sits ABOVE its tile (borrowing a little of the gap), so
                    // the tile itself can render like the real bar.
                    Text(tileTitle(row.item))
                        .font(.system(size: 7.5))
                        .foregroundStyle(row.id == model.selection ? Color.accentColor : Color.secondary)
                        .lineLimit(1).truncationMode(.tail)
                        .frame(width: tileWidth + 12)
                        .position(x: centerX, y: previewLabelZone / 2)
                    PreviewTile(row: row,
                                isSelected: row.id == model.selection,
                                help: previewTileHelp(row.item, flexible: seg.flexible),
                                select: { model.selection = row.id },
                                content: { tileContent(row.item) })
                        .frame(width: tileWidth, height: previewBarHeight)
                        .position(x: centerX, y: barMidY)
                        .opacity(reorder == dragging ? 0.55 : (dimmed ? 0.35 : 1))
                        .gesture(DragGesture(minimumDistance: 8)
                            .onChanged { g in
                                if reorder != dragging { reorder = dragging; model.selection = row.id }
                                reorderCaret = insertionCaret(rowID: row.id, strip: stripLabel,
                                                              dxBar: Double(g.translation.width) / Double(scale),
                                                              scale: scale, layout: layout, stripRows: stripRows)
                            }
                            .onEnded { g in
                                applyReorder(rowID: row.id,
                                             dxBar: Double(g.translation.width) / Double(scale),
                                             layout: layout, stripRows: stripRows)
                                reorder = nil
                                reorderCaret = nil
                            })
                }
                ForEach(layout.dividers, id: \.leftIndex) { divider in
                    dividerHandle(divider, layout: layout, stripRows: stripRows,
                                  scale: scale, midY: barMidY)
                }
                // Live insertion point for a tile-drag in this strip: an accent caret in the gap
                // where the item would land if released now.
                if let caret = reorderCaret, caret.strip == stripLabel {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.accentColor)
                        .frame(width: 2.5, height: previewBarHeight + 8)
                        .position(x: caret.x, y: barMidY)
                }
            }
        }
        .frame(height: previewLabelZone + previewBarHeight + 6)
    }

    // MARK: - Add catalog

    private var addCatalog: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(ItemCatalog.groups, id: \.title) { group in
                    Text(group.title)
                        .font(.caption).bold().foregroundStyle(.secondary)
                        .padding(.top, 10).padding(.horizontal, 12)
                    ForEach(Array(group.entries.enumerated()), id: \.offset) { _, type in
                        AddCatalogRow(name: ItemCatalog.name(type), blurb: ItemCatalog.blurb(type)) {
                            model.append(type)
                            addingItem = false
                        }
                    }
                }
            }
            .padding(.bottom, 10)
        }
        .frame(width: 360, height: 440)
    }

    // MARK: - Reorder

    /// The same-alignment siblings visible in one strip, as (strip index, row) pairs in strip
    /// order — the candidates a drag within that strip can land between.
    private typealias AlignmentGroup = [(offset: Int, element: EditorRow)]

    /// Where a tile-drag currently points: the clamped drop slot among the item's alignment
    /// siblings, plus that sibling group. Shared by the live insertion caret and the drop itself,
    /// so what the user sees while dragging is exactly what happens on release.
    private func reorderTargetSlot(rowID: EditorRow.ID, dxBar: Double,
                                   layout: TouchBarCore.PreviewLayout,
                                   stripRows: [EditorRow]) -> (slot: Int, group: AlignmentGroup)? {
        guard let stripIdx = stripRows.firstIndex(where: { $0.id == rowID }) else { return nil }
        // Same-alignment siblings visible in this strip, in strip order — pairs of (strip
        // index, row). Never empty: the dragged row itself always matches its own alignment.
        let group: AlignmentGroup = stripRows.enumerated()
            .filter { $0.element.item.align == stripRows[stripIdx].item.align }
        guard let localIdx = group.firstIndex(where: { $0.element.id == rowID }) else { return nil }
        func center(_ stripIndex: Int) -> Double {
            layout.segments.first { $0.index == stripIndex }.map { $0.x + $0.width / 2 } ?? .infinity
        }
        let targetX = center(stripIdx) + dxBar
        // Insertion slot = how many *other* visible siblings sit left of the drop point.
        let targetLocal = group.enumerated()
            .filter { $0.offset != localIdx && center($0.element.offset) < targetX }
            .count
        return (max(0, min(group.count - 1, targetLocal)), group)
    }

    /// Screen-space x of the insertion caret for a drag in progress: midway through the gap at
    /// the prospective slot, or just past the outer edge at either end. nil while the drag
    /// hasn't left its own slot — the caret only appears once it means something.
    private func insertionCaret(rowID: EditorRow.ID, strip stripLabel: String?, dxBar: Double,
                                scale: CGFloat, layout: TouchBarCore.PreviewLayout,
                                stripRows: [EditorRow]) -> InsertionCaret? {
        guard let (slot, group) = reorderTargetSlot(rowID: rowID, dxBar: dxBar,
                                                    layout: layout, stripRows: stripRows),
              let localIdx = group.firstIndex(where: { $0.element.id == rowID }),
              slot != localIdx
        else { return nil }
        func segment(_ stripIndex: Int) -> TouchBarCore.PreviewSegment? {
            layout.segments.first { $0.index == stripIndex }
        }
        let x: Double?
        if slot == 0, let first = segment(group[0].offset) {
            x = max(4, first.x - 8)                              // just left of the first sibling
        } else if slot >= group.count - 1, let last = segment(group[group.count - 1].offset) {
            x = min(layout.barWidth - 4, last.x + last.width + 8) // just right of the last sibling
        } else if let left = segment(group[slot - 1].offset),
                  let right = segment(group[slot].offset) {
            x = (left.x + left.width + right.x) / 2              // middle of the gap between them
        } else {
            x = nil
        }
        guard let x else { return nil }
        return InsertionCaret(strip: stripLabel, x: CGFloat(x) * scale)
    }

    /// Moves the dragged row within its alignment zone to the slot nearest the drop position.
    /// Positions come from this strip's layout; indices map back through `stripRows` (a strip
    /// only shows the rows visible in its state) to global model indices for `model.move`.
    private func applyReorder(rowID: EditorRow.ID, dxBar: Double,
                              layout: TouchBarCore.PreviewLayout, stripRows: [EditorRow]) {
        guard let (clamped, group) = reorderTargetSlot(rowID: rowID, dxBar: dxBar,
                                                       layout: layout, stripRows: stripRows),
              let localIdx = group.firstIndex(where: { $0.element.id == rowID }),
              clamped != localIdx,
              let fromGlobal = model.rows.firstIndex(where: { $0.id == rowID }),
              let targetGlobal = model.rows.firstIndex(where: { $0.id == group[clamped].element.id })
        else { return }
        let toGlobal = targetGlobal + (clamped > localIdx ? 1 : 0)
        model.move(from: IndexSet(integer: fromGlobal), to: toGlobal)
    }

    // MARK: - Resize

    /// The draggable (or decorative) line between two adjacent items. Draggable only between two
    /// fixed buttons — a flexible neighbour auto-sizes and isn't resized by hand.
    @ViewBuilder
    private func dividerHandle(_ divider: PreviewDivider, layout: TouchBarCore.PreviewLayout,
                               stripRows: [EditorRow], scale: CGFloat, midY: CGFloat) -> some View {
        let x = divider.x * scale
        if divider.draggable {
            let leftRow = stripRows[divider.leftIndex]
            let rightRow = stripRows[divider.rightIndex]
            let baseLeft = layout.segments.first { $0.index == divider.leftIndex }?.width ?? 0
            let baseRight = layout.segments.first { $0.index == divider.rightIndex }?.width ?? 0
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Color.accentColor.opacity(resize == nil ? 0.55 : 0.9))
                .frame(width: 3, height: previewBarHeight + 4)
                .frame(width: 14, height: previewBarHeight + 8)   // wider invisible hit area
                .contentShape(Rectangle())
                .position(x: x, y: midY)
                .onHover { inside in
                    if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                }
                .gesture(
                    DragGesture(minimumDistance: 1)
                        .onChanged { g in
                            if resize == nil {
                                resize = ResizeDrag(leftID: leftRow.id, rightID: rightRow.id,
                                                    baseLeft: baseLeft, baseRight: baseRight)
                            }
                            applyResize(deltaBar: Double(g.translation.width) / Double(scale))
                        }
                        .onEnded { _ in resize = nil }
                )
        } else {
            RoundedRectangle(cornerRadius: 0.5).fill(Color.white.opacity(0.12))
                .frame(width: 1, height: previewBarHeight - 8)
                .position(x: x, y: midY)
        }
    }

    /// Resizes the two rows captured at drag start by a cumulative bar-point delta: the left grows
    /// and the right shrinks (or vice-versa), each clamped, and both written as explicit widths.
    private func applyResize(deltaBar: Double) {
        guard let r = resize else { return }
        func clamp(_ w: Double) -> Double { max(previewMinItemWidth, min(500, w)) }
        let newLeft = clamp(r.baseLeft + deltaBar)
        let newRight = clamp(r.baseRight - deltaBar)
        model.updateItem(id: r.leftID) { $0 = $0.with(width: newLeft) }
        model.updateItem(id: r.rightID) { $0 = $0.with(width: newRight) }
    }

    // MARK: - Tiles

    /// One widget as a to-scale tile that renders like the real bar: glyphs and text float
    /// directly on black (the hardware pills are transparent — `ChipStyle.color` is clear), an
    /// item's Advanced background colour paints exactly where the hardware would paint it, and
    /// spacers get a faint dashed outline because they're invisible on the bar yet must stay
    /// clickable here. Hovering washes the tile slightly — an editor affordance, not part of the
    /// bar look — and the selected tile keeps an accent ring. The item's NAME lives in the
    /// caption above the tile, not inside it.
    private struct PreviewTile<Content: View>: View {
        let row: EditorRow
        let isSelected: Bool
        let help: String
        let select: () -> Void
        @ViewBuilder let content: () -> Content
        @StateBox private var hovering = false

        var body: some View {
            ZStack {
                if let hex = row.item.background, let color = NSColor.fromHex(hex) {
                    // The real widget paints this same colour behind itself (ChipStyle.background).
                    RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: color))
                } else if isSelected || hovering {
                    RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(isSelected ? 0.22 : 0.10))
                }
                if case .spacer = row.item.type {
                    // Spacers are invisible on the bar — a dashed outline keeps them clickable.
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(Color.white.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
                content()
            }
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture(perform: select)
            .help(help)
        }
    }

    /// The inside of a tile, approximating the real widget's face.
    @ViewBuilder
    private func tileContent(_ item: Item) -> some View {
        switch item.type {
        case .button(let title):
            if let icon = item.icon {
                iconOrText(icon, fallback: title.isEmpty ? "…" : title)
            } else {
                barText(title.isEmpty ? "…" : title)
            }
        case .escape:
            barText("esc")
        case .shellButton:
            barText("$ …", mono: true)
        case .clock(let format):
            barText(clockTitle(date: Date(), format: format), mono: true)
        case .battery:
            barText("79%", mono: true)
        case .clockBattery(let format):
            barText("\(clockTitle(date: Date(), format: format)) · 79%", mono: true)
        case .volumeSlider:
            miniVolumeSlider
        case .mediaControls:
            barText("⏮ ⏯ ⏭")
        case .muteToggle:
            iconOrText("volume-2", fallback: "mute")
        case .chromeControl:
            iconOrText("googlechrome", fallback: "chrome")
        case .desktopControl:
            iconOrText("monitor", fallback: "desk")
        case .terminalColor:
            barText(">_", mono: true)
        case .zedControl:
            // The real chip shows Zed's greyscaled app icon, not text (see ZedControlItem).
            iconOrText("app:dev.zed.Zed", fallback: "zed", mono: true)
        case .albumArt:
            iconOrText("disc", fallback: "♪")
        case .nowPlaying:
            VStack(spacing: 0) {
                Text("artist · album").font(.system(size: 6.5)).foregroundStyle(.white.opacity(0.55))
                Text("Song Title").font(.system(size: 9, weight: .semibold)).foregroundStyle(.white)
            }
            .lineLimit(1)
        case .visualizer:
            miniVisualizer
        case .appSwap(let apps):
            if let first = apps.first {
                if let name = first.icon, IconLibrary.image(named: name) != nil {
                    iconOrText(name, fallback: "app")
                } else if let icon = AppTargetDisplay.icon(first.target) {
                    Image(nsImage: icon).resizable().scaledToFit().frame(height: 18)
                } else {
                    barText("app")
                }
            } else {
                barText("app")
            }
        // The toy widgets: their idle faces, as the bar draws them with the toy on and nothing
        // happening (the live numbers are not the editor's to know).
        case .outputDevice(let showName):
            if showName {
                HStack(spacing: 3) {
                    iconOrText(OutputKind.speakers.glyph, fallback: "out")
                    barText("MacBook Pro Sp…")
                }
            } else {
                iconOrText(OutputKind.speakers.glyph, fallback: "out")
            }
        case .micMute:
            iconOrText(MicMuteFace.glyph(muted: false), fallback: "mic")
        case .keepAwake:
            iconOrText(KeepAwakeFace.glyph, fallback: "awake")
        case .frontAppVolume:
            VStack(spacing: 1.5) {
                iconOrText("volume-2", fallback: "vol")
                Capsule().fill(.white.opacity(0.9)).frame(width: 18, height: 1.5)
            }
        case .systemStats(let readings, _):
            HStack(spacing: 5) {
                ForEach(StatsLayout.normalized(readings), id: \.self) { reading in
                    VStack(spacing: 0) {
                        Text(reading.label).font(.system(size: 5.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                        Text(statsSample(reading)).font(.system(size: 8, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                    }
                }
            }
            .lineLimit(1).minimumScaleFactor(0.5)
        case .agentUsage:
            VStack(spacing: 1) {
                Text("Claude").font(.system(size: 5.5, weight: .medium)).foregroundStyle(.white.opacity(0.55))
                Text("62%").font(.system(size: 8, weight: .semibold, design: .monospaced)).foregroundStyle(.white)
                Capsule().fill(.white.opacity(0.9)).frame(width: 30, height: 1.5)
            }
        case .dictation:
            iconOrText(DictationFace.glyph, fallback: "dictate")
        case .spacer:
            EmptyView()
        case .unknown:
            barText("?")
        }
    }

    /// A made-up value for a stats reading's tile, in the shape the bar shows.
    private func statsSample(_ reading: StatsReading) -> String {
        switch reading {
        case .cpu: return "12%"
        case .memory: return "61%"
        case .temperature: return "54°"
        case .power: return "+12W"
        case .network: return "↓1M"
        }
    }

    /// Renders a bundled icon name the way the real bar would: a template (lucide) icon tints white
    /// like every other glyph on the bar, but an `"app:"` name's own (already desaturated) colours
    /// stay as they are (see ZedControlItem/AppSwapButtonItem) — template-rendering an app icon
    /// paints its whole opaque square one flat colour, which read as a blank white tile. Falls back
    /// to `fallback` text when the name doesn't resolve (running the bare binary, no bundle
    /// resources) or the app it names isn't installed on this Mac.
    @ViewBuilder
    private func iconOrText(_ name: String, fallback: String, mono: Bool = false) -> some View {
        if let image = IconLibrary.image(named: name) {
            if image.isTemplate {
                templateIcon(image)
            } else {
                Image(nsImage: image).resizable().scaledToFit().frame(height: 14)
            }
        } else {
            barText(fallback, mono: mono)
        }
    }

    private func barText(_ text: String, mono: Bool = false) -> some View {
        Text(text)
            .font(mono ? .system(size: 9, weight: .medium, design: .monospaced)
                       : .system(size: 9, weight: .medium))
            .foregroundStyle(.white)
            .lineLimit(1).minimumScaleFactor(0.5)
            .padding(.horizontal, 3)
    }

    private func templateIcon(_ image: NSImage) -> some View {
        Image(nsImage: image)
            .renderingMode(.template)
            .resizable().scaledToFit()
            .frame(height: 14)
            .foregroundStyle(.white)
    }

    /// A static miniature of the audio visualizer's bars.
    private var miniVisualizer: some View {
        HStack(spacing: 1.5) {
            ForEach(Array([0.45, 0.7, 1.0, 0.6, 0.85, 0.5, 0.95, 0.65, 0.8, 0.4, 0.75, 0.55].enumerated()),
                    id: \.offset) { _, level in
                Capsule().fill(Color.accentColor)
                    .frame(width: 3, height: CGFloat(level) * (previewBarHeight - 10))
            }
        }
    }

    /// A static miniature of the volume slider — a track with a knob at ~65%, like the real
    /// widget (a plain NSSlider), instead of the volume glyph it used to show.
    private var miniVolumeSlider: some View {
        GeometryReader { geo in
            ZStack {
                Capsule().fill(Color.white.opacity(0.25))
                    .frame(width: max(4, geo.size.width - 14), height: 3)
                Circle().fill(Color.white).frame(width: 10, height: 10)
                    .position(x: geo.size.width * 0.65, y: geo.size.height / 2)
            }
        }
    }

    /// Tile caption (shown ABOVE the tile): a button shows its own title/icon name; everything
    /// else its friendly name.
    private func tileTitle(_ item: Item) -> String {
        if case .button(let title) = item.type {
            return item.icon.map(IconLibrary.displayName(for:)) ?? (title.isEmpty ? "Button" : title)
        }
        return ItemCatalog.name(item.type)
    }

    /// Tooltip: the widget name plus its sizing (fill share, pinned px) and any app-condition.
    private func previewTileHelp(_ item: Item, flexible: Bool) -> String {
        var parts = [ItemCatalog.name(item.type)]
        if let w = item.width { parts.append("\(Int(w))pt wide") }
        else if let weight = item.effectiveWeight { parts.append("fills space ×\(String(format: "%.1f", weight))") }
        else if flexible { parts.append("fills space") }
        parts.append(ItemCatalog.blurb(item.type))
        return parts.joined(separator: " · ")
    }

    // MARK: - Status

    private var statusLine: some View {
        HStack(spacing: 8) {
            switch model.saveState {
            case .saved:
                Circle().fill(.green).frame(width: 8, height: 8)
                Text("Saved")
            case .unsaved:
                Circle().fill(.orange).frame(width: 8, height: 8)
                Text("Saving…")
            case .failed(let message):
                Circle().fill(.red).frame(width: 8, height: 8)
                Text(message).foregroundStyle(.red)
            }

            Text(model.configPath)
                .foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)

            Spacer()

            if model.diskChangedExternally {
                WarningLabel("changed on disk")
                Button("Reload") { model.loadFromDisk() }
            }
        }
        .font(.caption)
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
}

/// One row of the "+ Add item" catalog: name + one-line description, hover highlight.
private struct AddCatalogRow: View {
    let name: String
    let blurb: String
    let add: () -> Void
    @StateBox private var hovering = false

    var body: some View {
        Button(action: add) {
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                Text(blurb).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background { HoverHighlight(isOn: hovering) }
        .onHover { hovering = $0 }
    }
}

/// A row's hover highlight inside a popover: the system's tertiary fill (it follows Increase
/// Contrast and the popover's glass) as an inset continuous rounded rect, like a Tahoe menu
/// item's, rather than a flat full-width wash.
struct HoverHighlight: View {
    let isOn: Bool

    var body: some View {
        if isOn {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(.fill.tertiary)
                .padding(.horizontal, 5)
        }
    }
}
