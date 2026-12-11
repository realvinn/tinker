import AppKit
import TinkerCore

/// Synthesizes mouse clicks at the live cursor position on a fixed interval.
///
/// Runs a `DispatchSourceTimer` on a dedicated serial queue. Every tick reads the
/// current cursor location (CG global, top-left origin — no manual Y-flip) and posts
/// a mouseDown + mouseUp pair for the chosen button to the HID event tap.
final class ClickEngine {
    private let queue = DispatchQueue(label: "com.tinker.auto-clicker.timer")
    private var timer: DispatchSourceTimer?

    /// True while a timer is scheduled.
    var isRunning: Bool { timer != nil }

    /// Starts clicking every `interval` seconds with `button`. Restarts if already running.
    func start(interval: TimeInterval, button: ClickButton) {
        stop()
        let ms = max(1, Int((interval * 1000).rounded()))
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + .milliseconds(ms),
                   repeating: .milliseconds(ms),
                   leeway: .milliseconds(2))
        t.setEventHandler { ClickEngine.click(button: button) }
        timer = t
        t.resume()
    }

    /// Cancels and clears the timer.
    func stop() {
        timer?.cancel()
        timer = nil
    }

    deinit { timer?.cancel() }

    /// Posts a single down/up click for `button` at the live cursor position.
    private static func click(button: ClickButton) {
        let pos = CGEvent(source: nil)?.location ?? .zero   // CG global coords, top-left origin — no Y flip needed
        let source = CGEventSource(stateID: .combinedSessionState)
        let (down, up, btn): (CGEventType, CGEventType, CGMouseButton) = button == .left
            ? (.leftMouseDown, .leftMouseUp, .left)
            : (.rightMouseDown, .rightMouseUp, .right)
        CGEvent(mouseEventSource: source, mouseType: down, mouseCursorPosition: pos, mouseButton: btn)?.post(tap: .cghidEventTap)
        CGEvent(mouseEventSource: source, mouseType: up,   mouseCursorPosition: pos, mouseButton: btn)?.post(tap: .cghidEventTap)
    }
}
