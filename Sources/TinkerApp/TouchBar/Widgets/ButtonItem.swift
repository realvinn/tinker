import AppKit
import TouchBarCore

extension NSColor {
    /// Parses "#rrggbb" or "rrggbb". Returns nil on anything else.
    static func fromHex(_ hex: String) -> NSColor? {
        var cleaned = hex.trimmingCharacters(in: .whitespaces)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else { return nil }
        return NSColor(
            srgbRed: CGFloat((value >> 16) & 0xff) / 255,
            green: CGFloat((value >> 8) & 0xff) / 255,
            blue: CGFloat(value & 0xff) / 255,
            alpha: 1
        )
    }
}

/// Shared geometry for the bar's buttons — size, spacing, corner radius and (optional) fill.
/// A per-button `background` hex from config overrides the default fill.
enum ChipStyle {
    /// Chip fill — transparent, so a button is just its glyph floating on the bar's black.
    ///
    /// The bar used to draw a translucent rounded chip behind every widget. Removing it is
    /// deliberate: on a strip this small the chip competed with the icon it framed, and now that
    /// the icons are monochrome the glyph alone carries the button. The chip GEOMETRY is still in
    /// force — `height`/`iconButtonWidth` still size the tap target, and `cornerRadius` +
    /// `masksToBounds` still clip the widgets that collapse to zero width — only the fill is gone.
    /// Setting this back to `NSColor.white.withAlphaComponent(0.18)` restores the old look
    /// everywhere at once.
    static let color = NSColor.clear.cgColor
    /// Corner radius — deliberately small relative to the 30pt height. Measured from a Touch Bar
    /// capture, an 8pt radius left a pill at full width for only 57% of its height (rows 13-46 of
    /// 60px), so even a full-height pill read as a short chip floating in a black band. At 5pt the
    /// solid full-width band covers ~2/3 of the height and the button looks like it fills the bar —
    /// which, at `height` = the bar's full 30pt, it already did.
    static let cornerRadius: CGFloat = 5
    /// Pill height. The Touch Bar row is 30pt and the pills fill it edge to edge, so a button is
    /// the full height of the bar — the biggest possible tap target, and it reads as a deliberate
    /// row of controls rather than small chips floating in a black band.
    static let height: CGFloat = 30
    /// Glyph size for icon buttons — 80% of the bar's 30pt height. Filling the full height was
    /// tried and read as too heavy: the full-bleed marks (Discord, Claude) then ran edge to edge
    /// with no breathing room at all. 24 leaves 3pt clear top and bottom, which is what lets the
    /// row read as buttons rather than a solid band of artwork.
    static let iconSize: CGFloat = 24
    /// Horizontal padding between the pill edge and its icon/label.
    static let hInset: CGFloat = 14
    /// The one uniform width every single-glyph button on the bar uses (plain icon buttons, the
    /// app-swap launcher, chrome / terminal / desktop controls, mute), so they're all the same
    /// size instead of each hard-coding its own. Text buttons keep their content width.
    static let iconButtonWidth: CGFloat = 44
    /// Text-button label font. Explicit rather than `NSTextField`'s default so button text matches
    /// the weight of the bar's other labels instead of being the one unstyled string on the bar.
    static let labelFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    /// Gap between an icon and its adjacent label inside a pill (buttons and the clock/battery
    /// cluster share it, so the rhythm inside every pill is identical).
    static let iconLabelSpacing: CGFloat = 5
    static func background(from hex: String?) -> CGColor {
        (hex.flatMap(NSColor.fromHex)?.cgColor) ?? color
    }
    /// Applies the shared pill look — layer-backed, rounded, translucent fill, clipped — to any
    /// view. Six widgets used to repeat these lines; they differ only in their superclass and touch
    /// protocol, so a helper (rather than a shared base class) removes the duplication without
    /// touching how any of them handles touches. `masksToBounds` is always on: the widgets that
    /// collapse to zero width rely on it to clip their icon.
    static func applyPill(to view: NSView, hex: String? = nil) {
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        view.layer?.cornerRadius = cornerRadius
        view.layer?.backgroundColor = background(from: hex)
    }
}

/// A tappable Touch Bar button. Base class for every text-driven widget.
class ButtonItem: NSCustomTouchBarItem, FlexibleWidthWidget {
    private(set) var chip: ChipButtonView!
    var flexibleView: NSView { chip }
    let flexibleWeight: CGFloat

    init(
        identifier: NSTouchBarItem.Identifier,
        title: String,
        icon: String? = nil,
        width: Double? = nil,
        background: String? = nil,
        tap: Action? = nil,
        longTap: Action? = nil,
        weight: Double? = nil,
        holdSlide: HoldSlideTarget? = nil
    ) {
        self.flexibleWeight = CGFloat(weight ?? 0)
        super.init(identifier: identifier)

        let chip = ChipButtonView(title: title, icon: icon, width: width, background: background)
        chip.onTap = ActionDispatcher.closure(for: tap)
        chip.onHold = ActionDispatcher.closure(for: longTap)
        switch holdSlide {
        case .brightness?: chip.holdSlide = HoldSlideDriver(backend: BrightnessSlideBackend())
        case .keyboardLight?: chip.holdSlide = HoldSlideDriver(backend: KeyboardLightSlideBackend())
        case nil: break
        }
        self.chip = chip
        self.view = chip
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used — this app builds its UI in code")
    }

    func setTitle(_ title: String) {
        chip?.setTitle(title)
    }

    func setIcon(_ image: NSImage?) {
        chip?.setIcon(image)
    }
}

/// The Escape key. Posts virtual keycode 53 — needs Accessibility permission.
func escapeItem(identifier: NSTouchBarItem.Identifier, width: Double?) -> ButtonItem {
    ButtonItem(
        identifier: identifier,
        title: "esc",
        width: width ?? 64,
        tap: .keyPress(keyCode: escapeKeyCode, modifiers: [])
    )
}

/// Shown in place of a config item whose "type" we don't recognise.
func unknownItem(identifier: NSTouchBarItem.Identifier, typeName: String) -> ButtonItem {
    ButtonItem(identifier: identifier, title: "?\(typeName)")
}
