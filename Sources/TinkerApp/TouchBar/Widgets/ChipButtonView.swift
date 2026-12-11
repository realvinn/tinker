import AppKit
import TouchBarCore

/// A passive chip that looks like a tappable pill but never handles touches itself — the bar's
/// single interpreter hit-tests it and calls `handleTap` / `handleHoldBegan`. Replaces the old
/// `NSButton` (whose cell tracking swallowed `.direct` touches, killing multi-finger slides).
final class ChipButtonView: NSView, BarTouchTarget {
    var onTap: (() -> Void)?
    var onHold: (() -> Void)?

    private let label: NSTextField?
    private let stack: NSStackView
    private var iconView: NSImageView?

    init(title: String, icon: String?, width: Double?, background: String?) {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = ChipStyle.iconLabelSpacing
        stack.translatesAutoresizingMaskIntoConstraints = false

        var iconViewRef: NSImageView?
        var labelRef: NSTextField?

        if let icon, let image = IconLibrary.image(named: icon) {
            let imageView = ChipButtonView.makeIconView(image: image)
            iconViewRef = imageView
            stack.addArrangedSubview(imageView)
        } else {
            let l = NSTextField(labelWithString: title)
            l.alignment = .center
            l.font = ChipStyle.labelFont
            l.translatesAutoresizingMaskIntoConstraints = false
            labelRef = l
            stack.addArrangedSubview(l)
        }

        self.label = labelRef
        self.stack = stack
        self.iconView = iconViewRef
        super.init(frame: .zero)

        ChipStyle.applyPill(to: self, hex: background)

        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            // Taller pill that fills more of the 30pt bar, so the tap target is bigger vertically
            // as well as wider.
            heightAnchor.constraint(equalToConstant: ChipStyle.height),
        ])
        if iconViewRef != nil {
            // Icon-only chips CENTRE their glyph instead of taking the text inset. `hInset` is
            // padding for text: applied to an icon button it left 44 - 14 - 14 = 16pt of content
            // width for a 24pt glyph, so Auto Layout squeezed it (measured on-device: a 24pt icon
            // rendering at 16pt, visibly smaller than the same glyph in the mute/app-swap buttons,
            // which centre theirs). Loose bounds keep the glyph inside the pill without fighting
            // the width constraint.
            NSLayoutConstraint.activate([
                stack.centerXAnchor.constraint(equalTo: centerXAnchor),
                stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
                stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            ])
        } else {
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: ChipStyle.hInset),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -ChipStyle.hInset),
            ])
        }
        if let width {
            widthAnchor.constraint(equalToConstant: CGFloat(width)).isActive = true
        } else if iconViewRef != nil {
            // Icon-only buttons all share one width so every glyph button on the bar matches;
            // text buttons keep their natural content width.
            widthAnchor.constraint(equalToConstant: ChipStyle.iconButtonWidth).isActive = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used — built in code") }

    private static func makeIconView(image: NSImage) -> NSImageView {
        let imageView = NSImageView()
        imageView.image = image
        imageView.imageScaling = .scaleProportionallyDown
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.widthAnchor.constraint(equalToConstant: ChipStyle.iconSize).isActive = true
        imageView.heightAnchor.constraint(equalToConstant: ChipStyle.iconSize).isActive = true
        return imageView
    }

    func setTitle(_ title: String) { label?.stringValue = title }

    /// Sets (or clears) a leading icon alongside the label. Chips built with a title only (no
    /// `icon` at init, e.g. `BatteryItem`) lazily gain an `NSImageView` inserted before the label
    /// on first non-nil call; chips already showing an icon just have its image swapped, or hidden
    /// when `image` is nil.
    func setIcon(_ image: NSImage?) {
        if let iconView {
            iconView.image = image
            iconView.isHidden = image == nil
        } else if let image {
            let imageView = ChipButtonView.makeIconView(image: image)
            stack.insertArrangedSubview(imageView, at: 0)
            iconView = imageView
        }
    }

    /// Hold-and-slide for a brightness or keyboard-backlight button (opt-in, `Item.holdSlide`). When
    /// set it replaces the long-press: a still hold opens the slider over the bar, sliding sets the
    /// level and lifting closes it without a tap. Built by `ButtonItem`, which owns the choice.
    var holdSlide: HoldSlideDriver?

    // BarTouchTarget — a plain button is brightness-intent; tap fires its action, a still hold
    // fires its optional long-press. With a hold-and-slide a quick drag still dims the screen
    // (`.holdGated`) and only a deliberate hold takes the drag for the slider.
    var singleFingerIntent: SingleFingerIntent { holdSlide == nil ? .brightness : .holdGated }
    func handleTap() { onTap?() }
    func handleHoldBegan() {
        if let holdSlide { holdSlide.begin(anchor: self) } else { onHold?() }
    }
    func handleHoldChanged(x: CGFloat, width: CGFloat) { holdSlide?.changed(x: x) }
    func handleHoldEnded() { holdSlide?.end() }
    func handleHoldCancelled() { holdSlide?.abort() }

    /// A bar rebuilt or hidden mid-hold takes the button out of its window: the slider closes.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { holdSlide?.abort() }
    }
}
