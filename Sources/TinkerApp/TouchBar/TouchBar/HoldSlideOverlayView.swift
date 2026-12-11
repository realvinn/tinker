import AppKit
import TouchBarCore

/// The slider that appears over the bar while a hold-and-slide is active: a dark pill with a
/// speaker glyph, a track, a fill and a knob. Purely visual — it is a subview of the bar's root
/// (`PanContainerView`) placed by frame, outside the widgets' constraint chain, so showing it
/// moves nothing; and `hitTest` returns nil so it can never receive or steal a touch, which keeps
/// the interpreter the bar's sole toucher (it hit-tests THROUGH the overlay to the widget below).
///
/// The track is `HoldSlide.trackWidth` points long, so the knob travels as far as the finger.
/// The bar is always black, so the colours are fixed rather than following the appearance.
@MainActor
final class HoldSlideOverlayView: NSView {
    private static let glyphSize: CGFloat = 20
    private static let leadingPad: CGFloat = 10
    private static let glyphGap: CGFloat = 12
    private static let trailingPad: CGFloat = 18
    private static let trackHeight: CGFloat = 4
    private static let knobSize: CGFloat = 20
    /// Fades are quick enough to read as instant (the brief allows 120 ms at most).
    private static let showDuration: TimeInterval = 0.08
    private static let hideDuration: TimeInterval = 0.1

    /// Width of the whole pill.
    static var pillWidth: CGFloat {
        leadingPad + glyphSize + glyphGap + HoldSlide.trackWidth + trailingPad
    }

    private let trackLayer = CALayer()
    private let fillLayer = CALayer()
    private let knobLayer = CALayer()
    private let glyphView = NSImageView()
    private var glyphName: String?
    private var wantsVisible = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        isHidden = true
        alphaValue = 0
        layer?.backgroundColor = NSColor(white: 0.06, alpha: 0.96).cgColor
        layer?.cornerRadius = 9
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor(white: 1, alpha: 0.18).cgColor

        trackLayer.backgroundColor = NSColor(white: 1, alpha: 0.28).cgColor
        trackLayer.cornerRadius = Self.trackHeight / 2
        fillLayer.backgroundColor = NSColor.white.cgColor
        fillLayer.cornerRadius = Self.trackHeight / 2
        knobLayer.backgroundColor = NSColor.white.cgColor
        knobLayer.cornerRadius = Self.knobSize / 2
        knobLayer.shadowColor = NSColor.black.cgColor
        knobLayer.shadowOpacity = 0.5
        knobLayer.shadowRadius = 2
        knobLayer.shadowOffset = .zero
        [trackLayer, fillLayer, knobLayer].forEach { layer?.addSublayer($0) }

        glyphView.imageScaling = .scaleProportionallyDown
        glyphView.contentTintColor = .white
        addSubview(glyphView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used — this app builds its UI in code")
    }

    /// Never a touch target: the interpreter reads the raw touches and hit-tests past this.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Shows the pill centred on `anchor` (the held button, in the bar's coordinates), clamped to
    /// `bar` so it never hangs off either end, at the bar's full height.
    func present(around anchor: CGRect, in bar: CGRect, display: HoldSlide.Display) {
        let width = Self.pillWidth
        let x = min(max(anchor.midX - width / 2, bar.minX), max(bar.minX, bar.maxX - width))
        frame = CGRect(x: x, y: bar.minY, width: width, height: bar.height)
        layoutPill()
        update(display)

        wantsVisible = true
        guard isHidden || alphaValue < 1 else { return }
        isHidden = false
        fade(to: 1, over: Self.showDuration)
    }

    /// Moves the knob and fill, and swaps the glyph, for a new level.
    func update(_ display: HoldSlide.Display) {
        let level = CGFloat(min(1, max(0, display.level)))
        let x0 = trackOriginX
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fillLayer.frame = CGRect(x: x0, y: trackY, width: HoldSlide.trackWidth * level, height: Self.trackHeight)
        knobLayer.frame = CGRect(x: x0 + HoldSlide.trackWidth * level - Self.knobSize / 2,
                                 y: (bounds.height - Self.knobSize) / 2,
                                 width: Self.knobSize, height: Self.knobSize)
        CATransaction.commit()
        setGlyph(display.glyph)
    }

    func dismiss() {
        wantsVisible = false
        guard !isHidden else { return }
        fade(to: 0, over: Self.hideDuration) { [weak self] in
            // A new hold may have started while this faded out: leave it visible.
            guard let self, !self.wantsVisible else { return }
            self.isHidden = true
        }
    }

    private var trackOriginX: CGFloat { Self.leadingPad + Self.glyphSize + Self.glyphGap }
    private var trackY: CGFloat { (bounds.height - Self.trackHeight) / 2 }

    private func layoutPill() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.frame = CGRect(x: trackOriginX, y: trackY, width: HoldSlide.trackWidth, height: Self.trackHeight)
        CATransaction.commit()
        glyphView.frame = CGRect(x: Self.leadingPad, y: (bounds.height - Self.glyphSize) / 2,
                                 width: Self.glyphSize, height: Self.glyphSize)
    }

    private func setGlyph(_ name: String) {
        guard name != glyphName else { return }
        glyphName = name
        glyphView.image = IconLibrary.image(named: name)
    }

    /// Instant with Reduce Motion, or when the fade would only repeat what is already shown.
    private func fade(to alpha: CGFloat, over duration: TimeInterval,
                      completion: (@MainActor @Sendable () -> Void)? = nil) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            alphaValue = alpha
            completion?()
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            animator().alphaValue = alpha
        }, completionHandler: completion.map { done -> @Sendable () -> Void in
            // AppKit runs the handler on the main thread; its type just doesn't say so.
            { @Sendable in MainActor.assumeIsolated { done() } }
        })
    }
}
