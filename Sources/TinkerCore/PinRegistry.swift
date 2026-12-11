import Foundation

/// Tracks active pins, keyed by window id (a window is pinned at most once).
/// Preserves insertion order for stable menu display.
public final class PinRegistry {
    private var order: [UInt32] = []
    private var byWindow: [UInt32: Pin] = [:]
    public init() {}

    public var pins: [Pin] { order.compactMap { byWindow[$0] } }
    public func isPinned(windowID: UInt32) -> Bool { byWindow[windowID] != nil }
    public func pin(forWindow windowID: UInt32) -> Pin? { byWindow[windowID] }

    public func add(_ pin: Pin) {
        if byWindow[pin.windowID] == nil { order.append(pin.windowID) }
        byWindow[pin.windowID] = pin
    }

    public func remove(windowID: UInt32) {
        byWindow[windowID] = nil
        order.removeAll { $0 == windowID }
    }
}
