// Self-test input for Tools/glass-lint.awk: this file never names the AppKit glass view, so a
// `tintColor` here belongs to something else (NSRefreshController has one) and passes.
import AppKit

@MainActor func style(_ refresh: AnyObject & NSObjectProtocol, color: NSColor) {
    (refresh as? NSView)?.setValue(color, forKey: "tintColor")
    var target: (tintColor: NSColor?, x: Int) = (nil, 0)
    target.tintColor = color
}
