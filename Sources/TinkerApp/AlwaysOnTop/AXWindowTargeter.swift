import AppKit
import ApplicationServices
import TinkerCore

/// Resolves the frontmost app's focused window into a `TargetWindow`.
/// Primary CGWindowID path is `_AXUIElementGetWindow`; falls back to matching
/// the AX frame against `CGWindowListCopyWindowInfo` (zero private API).
final class AXWindowTargeter: WindowTargeter {
    func focusedWindow() -> TargetWindow? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = app.processIdentifier
        let appEl = AXUIElementCreateApplication(pid)

        var focused: AnyObject?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &focused) == .success,
              let windowRef = focused, CFGetTypeID(windowRef) == AXUIElementGetTypeID() else { return nil }
        let axWindow = windowRef as! AXUIElement   // checked just above

        var wid = CGWindowID(0)
        var windowID: UInt32? = (_AXUIElementGetWindow(axWindow, &wid) == .success) ? wid : nil

        // The same reader Window Layout uses: it checks the attribute is an AXValue, where a bare
        // cast traps on an app that answers with anything else.
        let frame = WindowLayoutAX.frame(of: axWindow) ?? .zero
        if windowID == nil { windowID = fallbackWindowID(pid: pid, frame: frame) }
        guard let finalID = windowID else { return nil }

        let title = axString(axWindow, kAXTitleAttribute) ?? ""
        return TargetWindow(windowID: finalID, pid: pid, frame: frame,
                            title: title, appName: app.localizedName ?? "")
    }

    private func axString(_ el: AXUIElement, _ attr: String) -> String? {
        var v: AnyObject?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
        return v as? String
    }

    private func fallbackWindowID(pid: pid_t, frame: CGRect) -> UInt32? {
        guard let infos = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for info in infos {
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let b = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let num = info[kCGWindowNumber as String] as? UInt32 else { continue }
            let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            if abs(r.width - frame.width) < 2, abs(r.height - frame.height) < 2 { return num }
        }
        return nil
    }
}
