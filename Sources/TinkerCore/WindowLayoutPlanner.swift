import CoreGraphics
import Foundation

// Window Layout's bookkeeping, pure and clock-free: which window a press is about, where a
// repeated press is in its cycle, what the window looked like before Tinker first moved it, and
// the rectangle a press asks for. The app layer reads the window and the displays, calls `plan`,
// writes the window through Accessibility, then calls `commit` with the frame it actually ended up
// with. Confined to whichever queue owns it; it holds no lock.

/// A window as the planner tells windows apart: the owning process and its CGWindowID (the app
/// layer falls back to a hash of the AX element when the OS will not give an id).
public struct WindowKey: Hashable, Sendable {
    public let pid: Int32
    public let windowID: UInt32
    public init(pid: Int32, windowID: UInt32) { self.pid = pid; self.windowID = windowID }
}

/// What `plan` decided.
public enum WindowLayoutOutcome: Equatable, Sendable {
    /// Put the window here.
    case move(WindowLayoutMove)
    /// A display move with no other display to go to.
    case onlyOneDisplay
    /// Restore with no frame remembered for this window.
    case nothingToRestore
    /// No displays were given.
    case noDisplays
}

/// One planned move. Carries what `commit` needs, so the app layer passes it back untouched.
public struct WindowLayoutMove: Equatable, Sendable {
    public let key: WindowKey
    public let action: WindowLayoutAction
    /// The cycle step this press landed on (0 for a layout that does not cycle).
    public let step: Int
    /// The window's frame before the move.
    public let original: CGRect
    /// The rectangle to ask for.
    public let target: CGRect
    /// The visible frame of the display the window is going to; a window that refuses the size is
    /// pulled back inside it (`WindowGeometry.settledOrigin`).
    public let bounds: CGRect
    /// True when the window changes display, so the app layer moves it before sizing it (a window
    /// resized while still on the old display is clamped to that display's limits).
    public let crossesDisplay: Bool
    /// What the HUD calls it.
    public let title: String
}

/// Where repeated presses of one halves layout are. The next press of the same layout on the
/// same, untouched window within `window` seconds takes the next step.
public struct WindowLayoutCycle: Equatable, Sendable {
    /// How long a press stays part of a cycle. Long enough to tap through three steps while
    /// looking at where the window goes, short enough that a layout pressed a minute later starts
    /// over at the half.
    public static let window: TimeInterval = 3
    /// How far the window may be from where the last press left it before the user is taken to
    /// have moved it themselves (whole points; windows land a point off now and then).
    public static let tolerance: CGFloat = 3

    struct Entry: Equatable, Sendable {
        let key: WindowKey
        let action: WindowLayoutAction
        let step: Int
        /// The frame the window actually had after that press.
        let frame: CGRect
        let at: TimeInterval
    }

    private var last: Entry?

    public init() {}

    /// The step a press of `action` on `key` takes now: the step after the last one when it is the
    /// same layout on the same window, still where it was left and recent, else the first.
    public func step(for action: WindowLayoutAction, key: WindowKey, frame: CGRect, now: TimeInterval) -> Int {
        guard action.cycles, let last, last.action == action, last.key == key,
              now >= last.at, now - last.at <= Self.window,
              Self.near(last.frame, frame) else { return 0 }
        return (last.step + 1) % action.cycleLength
    }

    mutating func record(action: WindowLayoutAction, key: WindowKey, step: Int, frame: CGRect, now: TimeInterval) {
        last = action.cycles ? Entry(key: key, action: action, step: step, frame: frame, at: now) : nil
    }

    /// A different action came in (anything that is not a cycle) or the window went away.
    mutating func reset() { last = nil }

    private static func near(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }
}

/// The frame each window had before Tinker's first move of it, for Restore. A window's entry is
/// written once (later moves keep the oldest), and dropped by Restore, so the next move starts a
/// new memory. Bounded: only the most recent windows are kept, because CGWindowIDs of closed
/// windows are never told about.
public struct WindowRestoreStore: Equatable, Sendable {
    public static let capacity = 32
    private var entries: [(key: WindowKey, frame: CGRect)] = []

    public init() {}

    public static func == (a: Self, b: Self) -> Bool {
        a.entries.count == b.entries.count && zip(a.entries, b.entries).allSatisfy { $0.key == $1.key && $0.frame == $1.frame }
    }

    public var count: Int { entries.count }

    public func original(for key: WindowKey) -> CGRect? { entries.first { $0.key == key }?.frame }

    /// Remembers `frame` for `key` unless something is already remembered.
    public mutating func remember(_ frame: CGRect, for key: WindowKey) {
        guard !entries.contains(where: { $0.key == key }) else { return }
        entries.append((key, frame))
        if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
    }

    public mutating func forget(_ key: WindowKey) { entries.removeAll { $0.key == key } }
}

/// Decides what a press does. Value type: the app layer owns one, on one queue.
public struct WindowLayoutPlanner: Equatable, Sendable {
    public private(set) var cycle = WindowLayoutCycle()
    public private(set) var restore = WindowRestoreStore()

    public init() {}

    /// What `action` does to the window `key` whose frame is `frame`, on `displays` (the window's
    /// own display is the one holding most of it).
    public mutating func plan(_ action: WindowLayoutAction, key: WindowKey, frame: CGRect,
                              displays: [WindowDisplay], gap: Int, almostInset: Int,
                              now: TimeInterval) -> WindowLayoutOutcome {
        guard let here = WindowGeometry.displayIndex(for: frame, in: displays) else { return .noDisplays }
        let visible = displays[here].visible

        switch action {
        case .restore:
            guard let original = restore.original(for: key) else { return .nothingToRestore }
            // Displays may have come and gone since: the old frame is pulled onto the display
            // nearest it, and the window is shrunk if that display is smaller.
            let there = WindowGeometry.displayIndex(for: original, in: displays) ?? here
            let bounds = displays[there].visible
            return .move(WindowLayoutMove(key: key, action: action, step: 0, original: frame,
                                          target: WindowGeometry.clamped(original, into: bounds),
                                          bounds: bounds, crossesDisplay: there != here,
                                          title: action.menuTitle))
        case .nextDisplay, .previousDisplay:
            guard let there = WindowGeometry.adjacentDisplayIndex(from: here, forward: action == .nextDisplay,
                                                                  in: displays) else { return .onlyOneDisplay }
            let bounds = displays[there].visible
            return .move(WindowLayoutMove(key: key, action: action, step: 0, original: frame,
                                          target: WindowGeometry.mapped(frame, from: visible, to: bounds),
                                          bounds: bounds, crossesDisplay: true, title: action.menuTitle))
        case .centre:
            return .move(WindowLayoutMove(key: key, action: action, step: 0, original: frame,
                                          target: WindowGeometry.centred(size: frame.size, in: visible, gap: gap),
                                          bounds: visible, crossesDisplay: false, title: action.menuTitle))
        default:
            let step = cycle.step(for: action, key: key, frame: frame, now: now)
            guard let target = WindowGeometry.rect(for: action, step: step, in: visible,
                                                   gap: gap, almostInset: almostInset) else { return .noDisplays }
            return .move(WindowLayoutMove(key: key, action: action, step: step, original: frame,
                                          target: target, bounds: visible, crossesDisplay: false,
                                          title: action.title(step: step)))
        }
    }

    /// Records a move that happened. `frame` is where the window really ended up (it may have
    /// refused the size), which is what the next press of the same layout compares against.
    public mutating func commit(_ move: WindowLayoutMove, resultingFrame frame: CGRect, now: TimeInterval) {
        if move.action == .restore {
            restore.forget(move.key)
            cycle.reset()
            return
        }
        restore.remember(move.original, for: move.key)
        cycle.record(action: move.action, key: move.key, step: move.step, frame: frame, now: now)
    }
}
