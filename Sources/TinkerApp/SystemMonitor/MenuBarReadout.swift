import AppKit
import TinkerCore

/// The optional menu-bar readout: its own status item showing the chosen readings as text, tiny
/// bars or both. Off by default, and the only thing in System Monitor that costs anything at rest:
/// while it exists it holds one hub subscription at the chosen interval (default 5 s, never under
/// 2 s), which is what wakes the Mac every N seconds. `stop()` cancels it and removes the item, and
/// the sampler stops with it. It also sleeps while nobody could be looking (displays asleep, Mac
/// asleep, screen locked, another user on the console: `Presence.userPresent`) and picks up again,
/// with fresh values, when someone is back.
///
/// The item is a fixed width, reserved from the widest form each reading can take
/// (`SystemReadout.segments(…, widest: true)`), so the other menu-bar items do not shuffle as the
/// numbers change. Clicking it opens `SystemMonitorMenu`'s menu with the live rows.
@MainActor
final class MenuBarReadout {
    private let hub: SystemMonitorHub
    private let menu: SystemMonitorMenu
    private var item: NSStatusItem?
    private var subscription: CancelHandle?
    private var settings = SystemMonitorSettings()
    private var last: SystemSnapshot?
    /// What the button shows now, so a tick that would draw the same thing does nothing.
    private var drawn: (segments: [ReadoutSegment], spoken: String, style: ReadoutStyle)?
    private var presence: CancelHandle?
    private var userPresent = true

    init(hub: SystemMonitorHub, menu: SystemMonitorMenu) {
        self.hub = hub
        self.menu = menu
    }

    /// Show, change or remove the readout to match `settings`.
    func apply(_ settings: SystemMonitorSettings) {
        self.settings = settings
        guard settings.showsInMenuBar else { stop(); return }
        let item = self.item ?? makeItem()
        item.length = ReadoutRenderer.reservedWidth(readings: settings.menuBarReadings, style: settings.style)
        drawn = nil   // the style, readings or width may have changed: draw for certain
        render()
        if presence == nil {
            // Follows system notifications (no polling). Calls back at once with the current state,
            // which subscribes.
            presence = PresenceMonitor.shared.observe(\.userPresent) { [weak self] present in
                self?.userPresent = present
                self?.resubscribe()
            }
        } else {
            resubscribe()
        }
    }

    /// A fresh subscription (the readings or the interval may both have changed, and the sampler
    /// takes the new ones as soon as the old one is gone), or none while nobody is looking.
    private func resubscribe() {
        subscription?.cancel()
        subscription = nil
        guard settings.showsInMenuBar, userPresent else { return }
        subscription = hub.subscribe(settings.menuBarReadings, interval: TimeInterval(settings.refreshSeconds)) { [weak self] snapshot in
            self?.last = snapshot
            self?.render()
        }
    }

    func stop() {
        presence?.cancel()
        presence = nil
        subscription?.cancel()
        subscription = nil
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
        last = nil
        drawn = nil
    }

    private func makeItem() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "dev.tinker.system-monitor"
        item.menu = menu.makeStatusItemMenu()
        item.button?.imagePosition = .imageOnly
        self.item = item
        return item
    }

    private func render() {
        guard let button = item?.button else { return }
        let segments = SystemReadout.segments(for: settings.menuBarReadings, style: settings.style, snapshot: last)
        // The tooltip and VoiceOver label carry more digits than the segments (bytes, totals,
        // temperatures), so they are compared too: they can change while the segments do not.
        let spoken = SystemReadout.spoken(for: settings.menuBarReadings, snapshot: last)
        if let drawn, drawn.style == settings.style, drawn.spoken == spoken,
           drawn.segments.drawSame(as: segments, barSteps: ReadoutRenderer.barPixelSteps) { return }
        drawn = (segments, spoken, settings.style)
        switch settings.style {
        case .text:
            button.image = nil
            button.imagePosition = .noImage
            button.attributedTitle = ReadoutRenderer.attributedText(segments)
        case .bars, .both:
            button.attributedTitle = NSAttributedString()
            button.imagePosition = .imageOnly
            button.image = ReadoutRenderer.image(segments)
        }
        button.toolTip = spoken
        button.setAccessibilityLabel("System Monitor: \(spoken)")
    }
}

/// Draws the readout's segments: text with tone colours, or a template image of bars (and numbers).
/// The image is a template so the system tints it for light, dark and a busy wallpaper, which means
/// tone is shown by colour in the text style only; the words and the tooltip carry it elsewhere.
enum ReadoutRenderer {
    private static let fontSize: CGFloat = 12
    private static let segmentGap: CGFloat = 8
    private static let barSize = NSSize(width: 5, height: 13)
    /// A bar's height in device pixels (at 2x): two fractions that round to the same step draw the same.
    static let barPixelSteps = Int(barSize.height) * 2
    private static let barTextGap: CGFloat = 3
    private static let imageHeight: CGFloat = 16
    private static let sidePadding: CGFloat = 8

    private static var font: NSFont { ReadoutFont.monospacedDigits(size: fontSize, weight: .medium) }

    static func attributedText(_ segments: [ReadoutSegment]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, segment) in segments.enumerated() {
            if index > 0 { result.append(NSAttributedString(string: "  ", attributes: [.font: font])) }
            var attributes: [NSAttributedString.Key: Any] = [.font: font]
            switch segment.tone {
            case .normal: break
            case .caution: attributes[.foregroundColor] = NSColor.systemOrange
            case .critical: attributes[.foregroundColor] = NSColor.systemRed
            }
            result.append(NSAttributedString(string: [segment.label, segment.text].compactMap { $0 }.joined(separator: " "),
                                             attributes: attributes))
        }
        return result
    }

    static func image(_ segments: [ReadoutSegment]) -> NSImage {
        let size = NSSize(width: contentWidth(segments), height: imageHeight)
        let image = NSImage(size: size, flipped: false) { _ in
            var x: CGFloat = 0
            for segment in segments {
                if let fraction = segment.fraction {
                    drawBar(fraction: fraction, at: NSPoint(x: x, y: (imageHeight - barSize.height) / 2))
                    x += barSize.width + (segment.text == nil ? 0 : barTextGap)
                }
                if let text = segment.text {
                    let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.black])
                    let s = string.size()
                    string.draw(at: NSPoint(x: x, y: (imageHeight - s.height) / 2))
                    x += ceil(s.width)
                }
                x += segmentGap
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    /// A bar: a faint outline with the fill rising from the bottom.
    private static func drawBar(fraction: Double, at origin: NSPoint) {
        let frame = NSRect(origin: origin, size: barSize)
        NSColor.black.withAlphaComponent(0.4).setFill()
        NSBezierPath(roundedRect: frame, xRadius: 1.5, yRadius: 1.5).fill()
        let filled = NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: max(1.5, frame.height * fraction))
        NSColor.black.setFill()
        NSBezierPath(roundedRect: filled, xRadius: 1.5, yRadius: 1.5).fill()
    }

    private static func contentWidth(_ segments: [ReadoutSegment]) -> CGFloat {
        var x: CGFloat = 0
        for segment in segments {
            if segment.fraction != nil { x += barSize.width + (segment.text == nil ? 0 : barTextGap) }
            if let text = segment.text {
                x += ceil(NSAttributedString(string: text, attributes: [.font: font]).size().width)
            }
            x += segmentGap
        }
        return max(1, x - segmentGap)
    }

    /// The status item's length: the widest form of every reading plus the button's padding.
    static func reservedWidth(readings: Set<SystemReading>, style: ReadoutStyle) -> CGFloat {
        let widest = SystemReadout.segments(for: readings, style: style, snapshot: nil, widest: true)
        let width: CGFloat
        switch style {
        case .text: width = ceil(attributedText(widest).size().width)
        case .bars, .both: width = contentWidth(widest)
        }
        return width + sidePadding * 2
    }
}
