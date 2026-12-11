import AppKit
import ApplicationServices
import os
import TinkerCore

private let log = Logger(subsystem: "dev.tinker.app", category: "window-layout")

/// Why a layout could not be applied, in the words `WindowLayoutToy` turns into a HUD.
enum WindowLayoutFailure: Error, Equatable {
    /// No app, or the app has no focused window (a Finder with only the desktop, a menu-bar app).
    case noWindow
    /// Native full screen: the OS owns the window's frame, so moving it fights the Space.
    case fullScreen
    /// The app did not answer inside the AX timeout (0.35 s, set in `AppDelegate`).
    case unresponsive
    /// The window's position cannot be set (a panel or a window the app pins).
    case cannotMove
    /// Accessibility is not granted (revoked after launch, or a stale grant).
    case notTrusted
}

/// A window Accessibility handed over, with what was read from it up front.
struct WindowLayoutWindow {
    let element: AXUIElement
    let pid: pid_t
    let key: WindowKey
    let frame: CGRect
    let canSetSize: Bool
}

/// What a layout press did, for the HUD.
enum WindowLayoutReport {
    case moved(WindowLayoutMove, pid: pid_t)
    case failed(WindowLayoutFailure, pid: pid_t?)
    case nothingToRestore(pid: pid_t)
    case onlyOneDisplay
}

/// Accessibility reads and writes for Window Layout. Everything here may block on another app, so
/// it only ever runs on `WindowLayoutEngine`'s queue, never the main thread; every call is bounded
/// by the process-wide 0.35 s AX messaging timeout, and nothing loops on a failure: a hung app
/// fails the press once and says so.
///
/// Coordinates are AX's (global, top-left origin, y down), the same space `WindowLayoutPlanner`
/// works in, so a frame read here goes straight into the planner and the rectangle it returns goes
/// straight back.
///
/// AXEnhancedUserInterface: some apps animate AX position and size changes while it is on (VoiceOver
/// and some assistive tools turn it on, and a few apps such as Terminal and Chrome then slow every
/// AX resize). Tinker leaves it alone. Switching another app's accessibility mode off and on
/// again around each move (the trick some tilers use) flickers VoiceOver's focus and writes to
/// an app that did not ask for it. Instead the size is read back, and if it is not what was asked
/// for it is read once more after a short wait (`settleDelay`), which also covers a slow resize;
/// an animation longer than that leaves the window where its last write put it.
enum WindowLayoutAX {
    /// One short wait, on the engine's queue, for an app that is still resizing.
    static let settleDelay: TimeInterval = 0.08

    // MARK: Target

    /// The pid whose window to arrange: the frontmost app. From the Tinker menu, while Tinker
    /// itself is frontmost (Settings open) it is the topmost on-screen window of another app, which
    /// is what the person had in front before they opened the menu. A hotkey acts on whatever has
    /// the keyboard, including Tinker's own windows.
    ///
    /// `front` is the frontmost app's pid, read on the main thread when the key was pressed
    /// (NSWorkspace is a main-thread object, and by the time the queue runs the person may have
    /// switched apps again).
    static func targetPID(front: pid_t?, fromMenu: Bool) -> pid_t? {
        let own = ProcessInfo.processInfo.processIdentifier
        if let front, front != own || !fromMenu { return front }
        // Front to back; layer 0 is a normal window. No Screen Recording needed for owner and layer.
        guard let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                     kCGNullWindowID) as? [[String: Any]] else { return front }
        for info in infos {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != own,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  (bounds["Width"] ?? 0) > 60, (bounds["Height"] ?? 0) > 60 else { continue }
            return pid
        }
        return front
    }

    // MARK: Reading

    static func focusedWindow(pid: pid_t) -> Result<WindowLayoutWindow, WindowLayoutFailure> {
        guard AXIsProcessTrusted() else { return .failure(.notTrusted) }
        let app = AXUIElementCreateApplication(pid)

        var ref: CFTypeRef?
        var error = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &ref)
        if error != .success {
            // Some apps report no focused window while one is main (a palette has the focus).
            error = AXUIElementCopyAttributeValue(app, kAXMainWindowAttribute as CFString, &ref)
        }
        switch error {
        case .success: break
        case .cannotComplete: return .failure(.unresponsive)
        case .apiDisabled: return .failure(.notTrusted)
        default: return .failure(.noWindow)
        }
        guard let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return .failure(.noWindow) }
        let window = ref as! AXUIElement

        if isTrue(window, kAXMinimizedAttribute) { return .failure(.noWindow) }
        // "AXFullScreen" has no constant in the public headers but is what AppKit windows answer.
        if isTrue(window, "AXFullScreen") { return .failure(.fullScreen) }
        guard let frame = frame(of: window) else { return .failure(.unresponsive) }

        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &settable) == .success,
              settable.boolValue else { return .failure(.cannotMove) }
        var sizeSettable: DarwinBoolean = false
        _ = AXUIElementIsAttributeSettable(window, kAXSizeAttribute as CFString, &sizeSettable)

        var id = CGWindowID(0)
        let windowID: UInt32 = _AXUIElementGetWindow(window, &id) == .success && id != 0
            ? id : UInt32(truncatingIfNeeded: CFHash(window))
        return .success(WindowLayoutWindow(element: window, pid: pid, key: WindowKey(pid: pid, windowID: windowID),
                                           frame: frame, canSetSize: sizeSettable.boolValue))
    }

    // MARK: Writing

    /// Moves and sizes the window for `move`, and returns the frame it really ended up with.
    ///
    /// Position, then size, then position again. The first position puts the window on its
    /// destination display before it is resized (a window resized while still on another display
    /// is clamped to that display's limits, and a window grown in place can be clamped by the
    /// screen edge it would cross); the last one corrects for a window that did not take the size.
    /// A window with a minimum size, or a fixed one, ends up larger than the target: it is then
    /// put where `WindowGeometry.settledOrigin` says, so the overhang does not leave the screen.
    static func apply(_ move: WindowLayoutMove, to window: WindowLayoutWindow) -> Result<CGRect, WindowLayoutFailure> {
        let target = move.target
        switch set(window.element, position: target.origin) {
        case .success: break
        case .cannotComplete: return .failure(.unresponsive)
        default: return .failure(.cannotMove)
        }

        var size = target.size
        if window.canSetSize {
            if set(window.element, size: target.size) == .cannotComplete { return .failure(.unresponsive) }
        }
        size = self.size(of: window.element) ?? size
        // A window whose size cannot be set will not change by waiting.
        if window.canSetSize, !near(size, target.size) {
            // Still resizing, or slow to answer: look once more, never again.
            Thread.sleep(forTimeInterval: settleDelay)
            size = self.size(of: window.element) ?? size
        }

        let origin = near(size, target.size)
            ? target.origin
            : WindowGeometry.settledOrigin(target: target, size: size, bounds: move.bounds)
        if set(window.element, position: origin) == .cannotComplete { return .failure(.unresponsive) }

        let final = frame(of: window.element) ?? CGRect(origin: origin, size: size)
        log.debug("\(move.action.rawValue, privacy: .public) step \(move.step) target \(NSStringFromRect(target), privacy: .public) got \(NSStringFromRect(final), privacy: .public)")
        return .success(final)
    }

    // MARK: Attribute helpers

    private static func near(_ a: CGSize, _ b: CGSize) -> Bool {
        abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
    }

    private static func isTrue(_ element: AXUIElement, _ attribute: String) -> Bool {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == CFBooleanGetTypeID() else { return false }
        return CFBooleanGetValue((ref as! CFBoolean))
    }

    static func frame(of element: AXUIElement) -> CGRect? {
        guard let origin = point(of: element), let size = size(of: element) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private static func point(of element: AXUIElement) -> CGPoint? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(ref as! AXValue, .cgPoint, &p) ? p : nil
    }

    private static func size(of element: AXUIElement) -> CGSize? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &ref) == .success,
              let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(ref as! AXValue, .cgSize, &s) ? s : nil
    }

    private static func set(_ element: AXUIElement, position: CGPoint) -> AXError {
        var p = position
        guard let value = AXValueCreate(.cgPoint, &p) else { return .failure }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
    }

    private static func set(_ element: AXUIElement, size: CGSize) -> AXError {
        var s = size
        guard let value = AXValueCreate(.cgSize, &s) else { return .failure }
        return AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value)
    }
}

/// Runs presses one at a time on a private serial queue and owns the planner (the cycle and the
/// restore memory), which only that queue touches. The main thread never waits on it: a press
/// hands over a snapshot of the displays and settings and gets a `WindowLayoutReport` back on main.
final class WindowLayoutEngine: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.tinker.app.window-layout", qos: .userInitiated)
    private var planner = WindowLayoutPlanner()

    /// `displays` and `settings` are read on main by the caller; AppKit's screens are main-only.
    func run(_ action: WindowLayoutAction, fromMenu: Bool, front: pid_t?, displays: [WindowDisplay],
             settings: WindowLayoutSettings, completion: @escaping @MainActor (WindowLayoutReport) -> Void) {
        queue.async { [self] in
            let report = perform(action, fromMenu: fromMenu, front: front, displays: displays, settings: settings)
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(report) } }
        }
    }

    private func perform(_ action: WindowLayoutAction, fromMenu: Bool, front: pid_t?, displays: [WindowDisplay],
                         settings: WindowLayoutSettings) -> WindowLayoutReport {
        guard let pid = WindowLayoutAX.targetPID(front: front, fromMenu: fromMenu) else { return .failed(.noWindow, pid: nil) }
        let window: WindowLayoutWindow
        switch WindowLayoutAX.focusedWindow(pid: pid) {
        case .success(let w): window = w
        case .failure(let failure): return .failed(failure, pid: pid)
        }

        let now = ProcessInfo.processInfo.systemUptime
        let outcome = planner.plan(action, key: window.key, frame: window.frame, displays: displays,
                                   gap: settings.gap, almostInset: settings.almostMaximiseInset, now: now)
        switch outcome {
        case .noDisplays: return .failed(.noWindow, pid: pid)
        case .onlyOneDisplay: return .onlyOneDisplay
        case .nothingToRestore: return .nothingToRestore(pid: pid)
        case .move(let move):
            switch WindowLayoutAX.apply(move, to: window) {
            case .failure(let failure): return .failed(failure, pid: pid)
            case .success(let final):
                planner.commit(move, resultingFrame: final, now: ProcessInfo.processInfo.systemUptime)
                return .moved(move, pid: pid)
            }
        }
    }
}
