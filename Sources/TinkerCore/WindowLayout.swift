import CoreGraphics
import Foundation

// Window Layout's pure half: which layouts exist, the rectangle each one asks for, and how a
// frame moves between displays. No AppKit and no Accessibility: every rectangle here is in
// ONE coordinate space, the one Accessibility (and CGWindowList) use: global, origin at the top
// left of the primary display, y growing downwards. `NSScreen` frames are bottom-left, so the app
// layer converts them once with `WindowCoordinates.fromAppKit` and nothing else in this file or
// `WindowLayoutPlanner` has to know. Whole points throughout: a window never lands on half a
// point, and two tiles that meet share the very same edge.

/// One of the layouts, in the order the menu and Settings list them. Each is also a
/// `ToyShortcutSpec` id (`WindowLayoutToy.descriptor`), declared with no default key.
public enum WindowLayoutAction: String, CaseIterable, Sendable {
    case leftHalf, rightHalf, topHalf, bottomHalf
    case topLeft, topRight, bottomLeft, bottomRight
    case leftThird, centreThird, rightThird, leftTwoThirds, rightTwoThirds
    case maximise, almostMaximise, centre, restore
    case nextDisplay, previousDisplay

    /// The menu's and Settings' groups.
    public enum Group: String, CaseIterable, Sendable {
        case halves, quarters, thirds, size, displays

        public var title: String {
            switch self {
            case .halves: return "Halves"
            case .quarters: return "Quarters"
            case .thirds: return "Thirds"
            case .size: return "Size and place"
            case .displays: return "Displays"
            }
        }
    }

    public var group: Group {
        switch self {
        case .leftHalf, .rightHalf, .topHalf, .bottomHalf: return .halves
        case .topLeft, .topRight, .bottomLeft, .bottomRight: return .quarters
        case .leftThird, .centreThird, .rightThird, .leftTwoThirds, .rightTwoThirds: return .thirds
        case .maximise, .almostMaximise, .centre, .restore: return .size
        case .nextDisplay, .previousDisplay: return .displays
        }
    }

    /// The menu item's title and the HUD's, for the layout when it is pressed once. A cycle's
    /// later steps are named by `title(step:)`.
    public var menuTitle: String {
        switch self {
        case .leftHalf: return "Left Half"
        case .rightHalf: return "Right Half"
        case .topHalf: return "Top Half"
        case .bottomHalf: return "Bottom Half"
        case .topLeft: return "Top Left"
        case .topRight: return "Top Right"
        case .bottomLeft: return "Bottom Left"
        case .bottomRight: return "Bottom Right"
        case .leftThird: return "Left Third"
        case .centreThird: return "Centre Third"
        case .rightThird: return "Right Third"
        case .leftTwoThirds: return "Left Two-Thirds"
        case .rightTwoThirds: return "Right Two-Thirds"
        case .maximise: return "Maximise"
        case .almostMaximise: return "Almost Maximise"
        case .centre: return "Centre"
        case .restore: return "Restore"
        case .nextDisplay: return "Move to Next Display"
        case .previousDisplay: return "Move to Previous Display"
        }
    }

    /// The `ToyShortcutSpec` title: a row label in Settings' Shortcuts section and the Touch Bar's
    /// Tinker-shortcut picker, so sentence case and the toy's name left out.
    public var shortcutTitle: String {
        switch self {
        case .leftHalf: return "Left half"
        case .rightHalf: return "Right half"
        case .topHalf: return "Top half"
        case .bottomHalf: return "Bottom half"
        case .topLeft: return "Top left quarter"
        case .topRight: return "Top right quarter"
        case .bottomLeft: return "Bottom left quarter"
        case .bottomRight: return "Bottom right quarter"
        case .leftThird: return "Left third"
        case .centreThird: return "Centre third"
        case .rightThird: return "Right third"
        case .leftTwoThirds: return "Left two-thirds"
        case .rightTwoThirds: return "Right two-thirds"
        case .maximise: return "Maximise"
        case .almostMaximise: return "Almost maximise"
        case .centre: return "Centre, keeping its size"
        case .restore: return "Restore the original size and place"
        case .nextDisplay: return "Move to the next display"
        case .previousDisplay: return "Move to the previous display"
        }
    }

    /// An SF Symbol for the HUD (all present in SF Symbols 6, checked against the OS catalogue).
    public var symbol: String {
        switch self {
        case .leftHalf: return "rectangle.lefthalf.inset.filled"
        case .rightHalf: return "rectangle.righthalf.inset.filled"
        case .topHalf: return "rectangle.tophalf.inset.filled"
        case .bottomHalf: return "rectangle.bottomhalf.inset.filled"
        case .topLeft: return "rectangle.inset.topleft.filled"
        case .topRight: return "rectangle.inset.topright.filled"
        case .bottomLeft: return "rectangle.inset.bottomleft.filled"
        case .bottomRight: return "rectangle.inset.bottomright.filled"
        case .leftThird: return "rectangle.leadingthird.inset.filled"
        case .centreThird: return "rectangle.center.inset.filled"
        case .rightThird: return "rectangle.trailingthird.inset.filled"
        case .leftTwoThirds: return "rectangle.lefthalf.inset.filled"
        case .rightTwoThirds: return "rectangle.righthalf.inset.filled"
        case .maximise: return "arrow.up.left.and.arrow.down.right"
        case .almostMaximise: return "rectangle.inset.filled"
        case .centre: return "rectangle.center.inset.filled"
        case .restore: return "arrow.uturn.backward"
        case .nextDisplay, .previousDisplay: return "display.2"
        }
    }

    /// One line for the Settings page.
    public var settingsDescription: String {
        switch self {
        case .leftHalf, .rightHalf, .topHalf, .bottomHalf:
            return "Fills that half of the screen. Press it again to cycle half, third, two-thirds."
        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            return "Fills that corner, a quarter of the screen."
        case .leftThird, .centreThird, .rightThird:
            return "A full-height column, a third of the screen wide."
        case .leftTwoThirds, .rightTwoThirds:
            return "A full-height column, two-thirds of the screen wide."
        case .maximise:
            return "Fills the whole usable screen. Not full screen: the menu bar and Dock stay."
        case .almostMaximise:
            return "Fills the screen but for a margin you choose."
        case .centre:
            return "Puts the window in the middle of its screen at the size it has."
        case .restore:
            return "Back to the size and place it had before Tinker first moved it."
        case .nextDisplay, .previousDisplay:
            return "Moves the window to the neighbouring display, keeping its relative size and place."
        }
    }

    /// How many steps repeated presses cycle through: the four halves go half, third, two-thirds
    /// on their side; every other layout is a single step.
    public var cycleLength: Int {
        switch self {
        case .leftHalf, .rightHalf, .topHalf, .bottomHalf: return 3
        default: return 1
        }
    }

    public var cycles: Bool { cycleLength > 1 }

    /// The grid cell the layout fills at a cycle `step` (taken modulo `cycleLength`), or nil for the
    /// layouts that are not a cell: almost maximise, centre, restore and the display moves.
    public func cell(step: Int = 0) -> WindowLayoutCell? {
        let s = ((step % cycleLength) + cycleLength) % cycleLength
        typealias C = WindowLayoutCell
        switch self {
        case .leftHalf: return [C.columns(2, 0..<1), C.columns(3, 0..<1), C.columns(3, 0..<2)][s]
        case .rightHalf: return [C.columns(2, 1..<2), C.columns(3, 2..<3), C.columns(3, 1..<3)][s]
        case .topHalf: return [C.rows(2, 0..<1), C.rows(3, 0..<1), C.rows(3, 0..<2)][s]
        case .bottomHalf: return [C.rows(2, 1..<2), C.rows(3, 2..<3), C.rows(3, 1..<3)][s]
        case .topLeft: return C(cols: 2, colRange: 0..<1, rows: 2, rowRange: 0..<1)
        case .topRight: return C(cols: 2, colRange: 1..<2, rows: 2, rowRange: 0..<1)
        case .bottomLeft: return C(cols: 2, colRange: 0..<1, rows: 2, rowRange: 1..<2)
        case .bottomRight: return C(cols: 2, colRange: 1..<2, rows: 2, rowRange: 1..<2)
        case .leftThird: return C.columns(3, 0..<1)
        case .centreThird: return C.columns(3, 1..<2)
        case .rightThird: return C.columns(3, 2..<3)
        case .leftTwoThirds: return C.columns(3, 0..<2)
        case .rightTwoThirds: return C.columns(3, 1..<3)
        case .maximise: return C.whole
        case .almostMaximise, .centre, .restore, .nextDisplay, .previousDisplay: return nil
        }
    }

    /// The HUD's name for the layout at a cycle step: "Left Half", then "Left Third", then
    /// "Left Two-Thirds".
    public func title(step: Int) -> String {
        guard cycles else { return menuTitle }
        let side: String
        switch self {
        case .leftHalf: side = "Left"
        case .rightHalf: side = "Right"
        case .topHalf: side = "Top"
        default: side = "Bottom"
        }
        switch ((step % 3) + 3) % 3 {
        case 0: return "\(side) Half"
        case 1: return "\(side) Third"
        default: return "\(side) Two-Thirds"
        }
    }
}

/// A rectangle of an equal-columns, equal-rows grid laid over a display's visible frame: columns
/// `colRange` of `cols`, rows `rowRange` of `rows`, rows counted from the top.
public struct WindowLayoutCell: Equatable, Sendable {
    public let cols: Int
    public let colRange: Range<Int>
    public let rows: Int
    public let rowRange: Range<Int>

    public init(cols: Int, colRange: Range<Int>, rows: Int, rowRange: Range<Int>) {
        self.cols = cols; self.colRange = colRange; self.rows = rows; self.rowRange = rowRange
    }

    /// Full height, `range` of `cols` columns.
    public static func columns(_ cols: Int, _ range: Range<Int>) -> WindowLayoutCell {
        WindowLayoutCell(cols: cols, colRange: range, rows: 1, rowRange: 0..<1)
    }

    /// Full width, `range` of `rows` rows, counted from the top.
    public static func rows(_ rows: Int, _ range: Range<Int>) -> WindowLayoutCell {
        WindowLayoutCell(cols: 1, colRange: 0..<1, rows: rows, rowRange: range)
    }

    /// The whole display.
    public static let whole = WindowLayoutCell(cols: 1, colRange: 0..<1, rows: 1, rowRange: 0..<1)
}

/// A display in the shared (top-left, global) coordinate space.
public struct WindowDisplay: Equatable, Sendable {
    /// The whole display.
    public let frame: CGRect
    /// What a window may use: the frame without the menu bar and Dock.
    public let visible: CGRect
    public init(frame: CGRect, visible: CGRect) { self.frame = frame; self.visible = visible }
}

public enum WindowCoordinates {
    /// An AppKit rectangle (global, bottom-left origin, as `NSScreen.frame`/`visibleFrame` report)
    /// as an Accessibility one. `primaryHeight` is the height of the primary display, the one
    /// whose bottom-left corner is AppKit's origin and whose top-left is the AX one: a display
    /// above it has AppKit y beyond that height and a negative AX y; one below has the reverse.
    public static func fromAppKit(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// The flip is its own inverse, so an Accessibility rectangle goes back to AppKit through this
    /// same function.
}

public enum WindowGeometry {
    /// A gap is whole points, 0 to this many.
    public static let maxGap = 16
    /// The margin "Almost maximise" may be asked for.
    public static let maxAlmostInset = 100

    // MARK: Tiles

    /// The rectangle a `cell` of `visible` takes, with `gap` points between a window and the
    /// screen's edges and between two tiles that meet. Every grid line is rounded to a whole point
    /// in global coordinates, so neighbouring cells share it exactly; a window edge on the screen
    /// edge is then pulled in by `gap`, one on an inner line by half of it (the left or top tile
    /// by the smaller half when `gap` is odd), so two tiles end up exactly `gap` apart.
    public static func rect(for cell: WindowLayoutCell, in visible: CGRect, gap: Int) -> CGRect {
        let g = CGFloat(clampedGap(gap))
        let xs = edges(visible.minX, visible.width, cell.cols)
        let ys = edges(visible.minY, visible.height, cell.rows)
        let (x0, x1) = span(xs, cell.colRange, gap: g)
        let (y0, y1) = span(ys, cell.rowRange, gap: g)
        return CGRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }

    /// `n + 1` grid lines from `origin` over `length`, rounded to whole points.
    private static func edges(_ origin: CGFloat, _ length: CGFloat, _ n: Int) -> [CGFloat] {
        (0...n).map { (origin + length * CGFloat($0) / CGFloat(n)).rounded() }
    }

    private static func span(_ lines: [CGFloat], _ range: Range<Int>, gap: CGFloat) -> (CGFloat, CGFloat) {
        let last = lines.count - 1
        let lo = range.lowerBound, hi = range.upperBound
        let inLow = lo == 0 ? gap : (gap / 2).rounded(.up)
        let inHigh = hi == last ? gap : (gap / 2).rounded(.down)
        return (lines[lo] + inLow, lines[hi] - inHigh)
    }

    /// The layout's rectangle in `visible`, or nil for the actions that are not a rectangle of
    /// `visible` alone (centre needs the window's size; restore and display moves need state).
    public static func rect(for action: WindowLayoutAction, step: Int = 0, in visible: CGRect,
                            gap: Int, almostInset: Int) -> CGRect? {
        if action == .almostMaximise {
            // The margin is on top of the gap it replaces, never smaller than it.
            let margin = CGFloat(max(clampedGap(gap), min(max(almostInset, 0), maxAlmostInset)))
            return insetRect(visible.rounded(), by: margin)
        }
        guard let cell = action.cell(step: step) else { return nil }
        return rect(for: cell, in: visible, gap: gap)
    }

    /// `size` placed in the middle of `visible`, shrunk first if it does not fit inside the gap.
    public static func centred(size: CGSize, in visible: CGRect, gap: Int) -> CGRect {
        let g = CGFloat(clampedGap(gap))
        let w = min(size.width, max(1, visible.width - 2 * g)).rounded()
        let h = min(size.height, max(1, visible.height - 2 * g)).rounded()
        return CGRect(x: (visible.midX - w / 2).rounded(), y: (visible.midY - h / 2).rounded(),
                      width: w, height: h)
    }

    public static func clampedGap(_ gap: Int) -> Int { min(max(gap, 0), maxGap) }

    private static func insetRect(_ r: CGRect, by amount: CGFloat) -> CGRect {
        // Never inverted: a margin larger than half the screen leaves a 1 pt window in the middle.
        let dx = min(amount, max(0, (r.width - 1) / 2))
        let dy = min(amount, max(0, (r.height - 1) / 2))
        return CGRect(x: r.minX + dx, y: r.minY + dy, width: r.width - 2 * dx, height: r.height - 2 * dy)
    }

    // MARK: Settling

    /// Where to put a window that did not take the size it was asked for. A window with a minimum
    /// size (or a fixed-size one) ends up larger than its tile: leaving its origin on the tile's
    /// would push the overhang off the screen. So on each axis it keeps the screen edge its tile
    /// touches (left tile, left edge; right tile, right edge), is centred on the tile when the
    /// tile touches neither or both, and is finally pulled inside `bounds` (the visible frame); a
    /// window larger than `bounds` is pinned to its top left.
    public static func settledOrigin(target: CGRect, size: CGSize, bounds: CGRect) -> CGPoint {
        CGPoint(x: settled(target.minX, target.maxX, size.width, bounds.minX, bounds.maxX),
                y: settled(target.minY, target.maxY, size.height, bounds.minY, bounds.maxY))
    }

    private static func settled(_ lo: CGFloat, _ hi: CGFloat, _ length: CGFloat,
                                _ boundsLo: CGFloat, _ boundsHi: CGFloat) -> CGFloat {
        // The tile "touches" an edge when it is within the largest gap of it.
        let slack = CGFloat(maxGap)
        let touchesLow = lo - boundsLo <= slack
        let touchesHigh = boundsHi - hi <= slack
        var origin: CGFloat
        if touchesLow && !touchesHigh {
            origin = lo
        } else if touchesHigh && !touchesLow {
            origin = hi - length
        } else {
            origin = ((lo + hi) / 2 - length / 2).rounded()
        }
        origin = min(origin, boundsHi - length)
        origin = max(origin, boundsLo)
        return origin
    }

    /// `rect` moved (never resized) to lie inside `bounds`; one larger than `bounds` is shrunk to it.
    public static func clamped(_ rect: CGRect, into bounds: CGRect) -> CGRect {
        let w = min(rect.width, bounds.width), h = min(rect.height, bounds.height)
        let x = min(max(rect.minX, bounds.minX), bounds.maxX - w)
        let y = min(max(rect.minY, bounds.minY), bounds.maxY - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    // MARK: Displays

    /// The display a window is on: the one holding most of its area, else (a window off every
    /// display, say after one was unplugged) the one whose frame is nearest the window's centre.
    /// The first wins a tie. Nil only for no displays.
    public static func displayIndex(for window: CGRect, in displays: [WindowDisplay]) -> Int? {
        var best: (index: Int, area: CGFloat)?
        for (i, d) in displays.enumerated() {
            let overlap = window.intersection(d.frame)
            let area = overlap.isNull ? 0 : overlap.width * overlap.height
            if area > 0, best == nil || area > best!.area { best = (i, area) }
        }
        if let best { return best.index }
        let centre = CGPoint(x: window.midX, y: window.midY)
        return displays.indices.min { distance(centre, displays[$0].frame) < distance(centre, displays[$1].frame) }
    }

    /// The display after (or before) `index` in reading order, wrapping round: left to right, and
    /// top to bottom between displays that share a left edge. Nil when there is no other display.
    public static func adjacentDisplayIndex(from index: Int, forward: Bool, in displays: [WindowDisplay]) -> Int? {
        guard displays.count > 1, displays.indices.contains(index) else { return nil }
        let order = displays.indices.sorted {
            let a = displays[$0].frame, b = displays[$1].frame
            return (a.minX, a.minY, $0) < (b.minX, b.minY, $1)
        }
        guard let at = order.firstIndex(of: index) else { return nil }
        let next = (at + (forward ? 1 : order.count - 1)) % order.count
        return order[next]
    }

    /// `frame`, which sits on a display whose usable area is `source`, moved to the same relative
    /// place and size within `destination`, in whole points and inside it. Displays differ in size,
    /// scale and origin; both are in points, so a window half the width of one is half the width of
    /// the other.
    public static func mapped(_ frame: CGRect, from source: CGRect, to destination: CGRect) -> CGRect {
        guard source.width > 0, source.height > 0 else { return clamped(frame, into: destination) }
        let fx = (frame.minX - source.minX) / source.width
        let fy = (frame.minY - source.minY) / source.height
        let fw = frame.width / source.width
        let fh = frame.height / source.height
        let mapped = CGRect(x: (destination.minX + fx * destination.width).rounded(),
                            y: (destination.minY + fy * destination.height).rounded(),
                            width: max(1, (fw * destination.width).rounded()),
                            height: max(1, (fh * destination.height).rounded()))
        return clamped(mapped, into: destination)
    }

    private static func distance(_ p: CGPoint, _ r: CGRect) -> CGFloat {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX)
        let dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }
}

private extension CGRect {
    /// Each edge rounded to a whole point.
    func rounded() -> CGRect {
        let x0 = minX.rounded(), y0 = minY.rounded(), x1 = maxX.rounded(), y1 = maxY.rounded()
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}
