import Foundation
import TouchBarCore

func runPreviewLayoutTests() {
    suite("computePreviewLayout")

    // Empty bar → nothing to lay out.
    let empty = computePreviewLayout(items: [], barWidth: 800)
    expect(empty.segments.isEmpty, "no items → no segments")
    expect(empty.dividers.isEmpty, "no items → no dividers")

    // Fixed-only items spread to fill the whole bar via even side gaps.
    let fixed = [
        Item(type: .button(title: "a"), align: .left),
        Item(type: .clock(format: "HH:mm"), align: .center),
        Item(type: .battery, align: .right),
    ]
    let fl = computePreviewLayout(items: fixed, barWidth: 800)
    expect(fl.segments.count == 3, "one segment per item", "\(fl.segments.count)")
    expect(fl.segments.allSatisfy { !$0.flexible }, "no fill widget → nothing flexible")
    if let last = fl.segments.last {
        let end = last.x + last.width
        expect(abs(end - 800) < 0.5, "fixed items spread flush to the right edge", "\(end)")
    }
    expect(abs(fl.segments.first?.x ?? -1) < 0.5, "the first item sits flush to the left edge")
    // Different alignments live in different groups → no divider between them.
    expect(fl.dividers.isEmpty, "items in different groups have no divider between them")

    // A single flexible widget absorbs the surplus and is marked flexible.
    let withFlex = [
        Item(type: .button(title: "a"), align: .left),
        Item(type: .nowPlaying(maxLength: 30, controls: false), align: .center),
    ]
    let fx = computePreviewLayout(items: withFlex, barWidth: 800)
    let np = fx.segments.first { $0.index == 1 }
    expect(np?.flexible == true, "nowPlaying is flexible")
    expect((np?.width ?? 0) > 300, "the flexible widget soaks up most of the bar", "\(np?.width ?? 0)")

    // Two flexibles split surplus at their weight ratio (nowPlaying 2 : visualizer 1).
    let two = [
        Item(type: .nowPlaying(maxLength: 30, controls: false), align: .center),
        Item(type: .visualizer(bars: 16, realtime: false, sensitivity: 0.5), align: .center),
    ]
    let tw = computePreviewLayout(items: two, barWidth: 800)
    let npW = tw.segments.first { $0.index == 0 }?.width ?? 0
    let vizW = tw.segments.first { $0.index == 1 }?.width ?? 0
    expect(abs(npW / vizW - 2) < 0.15, "nowPlaying:visualizer widths hold ~2:1", "\(npW/vizW)")

    // Dividers between two fixed buttons are draggable; a divider next to a flexible is not.
    let mixed = [
        Item(type: .button(title: "a"), align: .center),
        Item(type: .button(title: "b"), align: .center),
        Item(type: .visualizer(bars: 16, realtime: false, sensitivity: 0.5), align: .center),
    ]
    let mx = computePreviewLayout(items: mixed, barWidth: 800)
    expect(mx.dividers.count == 2, "two gaps between three same-group items", "\(mx.dividers.count)")
    let d0 = mx.dividers.first { $0.leftIndex == 0 && $0.rightIndex == 1 }
    let d1 = mx.dividers.first { $0.leftIndex == 1 && $0.rightIndex == 2 }
    expect(d0?.draggable == true, "button|button divider is draggable")
    expect(d1?.draggable == false, "button|flexible divider is not draggable")

    // An explicit width pins items whose real widget honours it (button does)…
    let pinnedButton = [Item(type: .button(title: "a"), align: .center, width: 120)]
    let pb = computePreviewLayout(items: pinnedButton, barWidth: 800)
    expect(abs((pb.segments.first?.width ?? 0) - 120) < 0.5, "a button's pinned width is used verbatim")

    // …but is IGNORED for widgets the hardware never resizes (nowPlaying keeps filling), so the
    // preview can't show a resize the real bar would ignore.
    let pinnedNP = [Item(type: .nowPlaying(maxLength: 30, controls: false), align: .center, width: 120)]
    let pn = computePreviewLayout(items: pinnedNP, barWidth: 800)
    expect(pn.segments.first?.flexible == true, "nowPlaying ignores a pinned width and stays flexible")

    // Fill only happens in the centre group on the real bar — a left-aligned nowPlaying is fixed.
    let leftNP = [Item(type: .nowPlaying(maxLength: 30, controls: false), align: .left)]
    let ln = computePreviewLayout(items: leftNP, barWidth: 800)
    expect(ln.segments.first?.flexible == false, "a left-aligned nowPlaying does not fill")

    // A divider between two widgets that don't honour width isn't draggable.
    let unresizable = [
        Item(type: .muteToggle, align: .left),
        Item(type: .clockBattery(format: "HH:mm"), align: .left),
    ]
    let un = computePreviewLayout(items: unresizable, barWidth: 800)
    expect(un.dividers.first?.draggable == false, "mute|clockBattery divider is not draggable")
}
