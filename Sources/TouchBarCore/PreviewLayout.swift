import Foundation

/// Pure layout maths for the editor's Touch Bar preview, mirroring `BarContainerItem`'s real
/// geometry so the preview matches the hardware: items bucket into left/center/right groups,
/// fixed items take a natural (or pinned `width`) size, the flexible widgets (nowPlaying /
/// visualizer / other fill-capable items) absorb leftover width at their weight ratio, and any
/// remaining slack is split evenly into two side gaps flanking the center group.
///
/// Everything is computed in "bar points" (the layout totals exactly `barWidth`); the view
/// scales that to the on-screen strip. Kept free of AppKit/SwiftUI so it can be unit-tested.

/// An item's pinned width, honoured only for types whose real widget reads `width` — the
/// preview must not show a resize the hardware would ignore.
public func previewPinnedWidth(_ item: Item) -> Double? {
    item.type.supportsPinnedWidth ? item.width : nil
}

/// A rough natural width, in bar points, for an item that isn't filling. An explicit `width`
/// wins where the hardware honours it. These approximate the real widgets closely enough for a
/// faithful proportional preview (the hardware's exact fitting sizes aren't knowable outside a
/// live bar).
public func estimatedNaturalWidth(_ item: Item) -> Double {
    if let w = previewPinnedWidth(item) { return w }
    // Delegates to WidgetRegistry; an unrecognised type falls back to unknown's width (44).
    guard let descriptor = WidgetRegistry.descriptor(for: item.type) else { return 44 }
    return Double(descriptor.previewWidth(item))
}

public struct PreviewSegment: Equatable {
    /// Index into the `items` array passed to `computePreviewLayout`.
    public let index: Int
    /// Left edge and width in bar points.
    public let x: Double
    public let width: Double
    /// True for a fill widget (nowPlaying/visualizer/…): the "main" part, not drag-resizable.
    public let flexible: Bool

    public init(index: Int, x: Double, width: Double, flexible: Bool) {
        self.index = index; self.x = x; self.width = width; self.flexible = flexible
    }
}

public struct PreviewDivider: Equatable {
    public let leftIndex: Int
    public let rightIndex: Int
    /// Centre of the gap between the two items, in bar points.
    public let x: Double
    /// Draggable only when both neighbours are fixed — flexible widgets stay auto-sized.
    public let draggable: Bool

    public init(leftIndex: Int, rightIndex: Int, x: Double, draggable: Bool) {
        self.leftIndex = leftIndex; self.rightIndex = rightIndex; self.x = x; self.draggable = draggable
    }
}

public struct PreviewLayout: Equatable {
    public let segments: [PreviewSegment]
    public let dividers: [PreviewDivider]
    public let barWidth: Double

    public init(segments: [PreviewSegment], dividers: [PreviewDivider], barWidth: Double) {
        self.segments = segments; self.dividers = dividers; self.barWidth = barWidth
    }
}

/// Smallest width a resized button can be dragged to, and the smallest a flexible widget renders.
public let previewMinItemWidth: Double = 24
private let previewIntraGap: Double = 16
/// The bar uses a uniform 16pt rhythm between buttons and between groups, but NO edge inset —
/// the Touch Bar's own black bezel frames the strip, so the first/last widget sits flush to the
/// physical edge (BarContainerItem pins its layout to pan with a 0 edge constant). The preview
/// mirrors that: 16pt between/around groups, flush at the two outer edges.
private let previewMinSideGap: Double = 16
private let previewEdgeInset: Double = 0

/// Lays out `items` across a bar `barWidth` points wide. `items` is the full ordered list (as
/// the bar receives it); grouping by alignment is done here, preserving order within each group.
public func computePreviewLayout(items: [Item], barWidth: Double) -> PreviewLayout {
    func indices(_ a: Alignment) -> [Int] { items.indices.filter { items[$0].align == a } }
    let groups = [indices(.left), indices(.center), indices(.right)]

    // Fill only happens in the CENTER group on the real bar (BarContainerItem casts only its
    // center members to FlexibleWidthWidget), so the preview must not stretch left/right items.
    func isFlex(_ i: Int) -> Bool {
        items[i].align == .center && previewPinnedWidth(items[i]) == nil && items[i].effectiveWeight != nil
    }
    func weight(_ i: Int) -> Double { max(0.1, items[i].effectiveWeight ?? 1) }

    var totalFixed = 0.0
    var intraGaps = 0.0
    var flexIndices: [Int] = []
    var totalWeight = 0.0
    for g in groups {
        if g.count > 1 { intraGaps += Double(g.count - 1) * previewIntraGap }
        for i in g {
            if isFlex(i) { flexIndices.append(i); totalWeight += weight(i) }
            else { totalFixed += estimatedNaturalWidth(items[i]) }
        }
    }

    let leftover = barWidth - 2 * previewEdgeInset - totalFixed - intraGaps
    let hasFlex = !flexIndices.isEmpty
    let sideGap: Double
    let flexSpace: Double
    if hasFlex {
        // Flexibles absorb the surplus and stay the main element; gaps collapse to a minimum.
        sideGap = previewMinSideGap
        flexSpace = max(Double(flexIndices.count) * previewMinItemWidth, leftover - 2 * previewMinSideGap)
    } else {
        // No flexible widget → spread the slack evenly into the two side gaps.
        sideGap = max(previewMinSideGap, leftover / 2)
        flexSpace = 0
    }
    func flexWidth(_ i: Int) -> Double {
        max(previewMinItemWidth, flexSpace * weight(i) / max(0.1, totalWeight))
    }

    var segments: [PreviewSegment] = []
    var dividers: [PreviewDivider] = []
    var x = previewEdgeInset
    for (gi, g) in groups.enumerated() {
        for (local, i) in g.enumerated() {
            let flex = isFlex(i)
            let w = flex ? flexWidth(i) : estimatedNaturalWidth(items[i])
            segments.append(PreviewSegment(index: i, x: x, width: w, flexible: flex))
            if local < g.count - 1 {
                let next = g[local + 1]
                // Draggable only when BOTH neighbours are fixed AND their widgets actually
                // honour a pinned width — otherwise the drag would change nothing on the bar.
                let resizable = !flex && !isFlex(next)
                    && items[i].type.supportsPinnedWidth && items[next].type.supportsPinnedWidth
                dividers.append(PreviewDivider(
                    leftIndex: i, rightIndex: next, x: x + w + previewIntraGap / 2,
                    draggable: resizable))
                x += w + previewIntraGap
            } else {
                x += w
            }
        }
        if gi < 2 { x += sideGap }   // side gaps after the left and center groups
    }
    return PreviewLayout(segments: segments, dividers: dividers, barWidth: barWidth)
}
