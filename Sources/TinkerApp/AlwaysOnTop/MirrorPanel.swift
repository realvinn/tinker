import AppKit

/// A borderless, always-on-top panel that hosts the live mirror layer.
/// Never becomes key (so it doesn't steal focus) and floats above fullscreen
/// apps and across all Spaces.
///
/// The mirror is content, not chrome, so it gets no glass: an opaque black host with the
/// continuous (squircle) corners of a Tahoe window, clipping the captured window's own
/// transparent corners so no black wedges show. The one exception is the hover overlay
/// (`MirrorOverlayBar`): a small floating control over that content, which is what explicit glass
/// is for (Support/Glass.swift).
final class MirrorPanel: NSPanel {
    let hostLayer = CALayer()
    private let hostView: MirrorHostView

    /// - Parameters:
    ///   - appIcon: shown in the hover overlay; nil draws no icon (just the label).
    ///   - label: "App — Window title" (`Pin.label`), for the overlay and the panel's own
    ///     accessibility label.
    ///   - onUnpin: the overlay's close button. The caller wires this to the same unpin path the
    ///     Tinker menu's "Unpin …" item uses.
    init(contentRect: NSRect, appIcon: NSImage? = nil, label: String = "", onUnpin: @escaping () -> Void = {}) {
        hostView = MirrorHostView(frame: contentRect, appIcon: appIcon, label: label, onUnpin: onUnpin)
        super.init(contentRect: contentRect,
                   styleMask: [.nonactivatingPanel, .resizable, .fullSizeContentView, .borderless],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hasShadow = true
        isMovableByWindowBackground = true
        backgroundColor = .clear
        isOpaque = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        // VoiceOver and Mission Control both read a panel's own title; borderless draws none.
        title = label

        hostLayer.frame = hostView.bounds
        hostLayer.contentsGravity = .resizeAspect
        hostLayer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        // Under, not among, the view's own sublayers (the hover overlay): added first, and pinned
        // to zPosition 0 so a later re-sync of the view's layer tree can't reorder it on top.
        hostLayer.zPosition = 0
        hostView.layer?.addSublayer(hostLayer)
        hostView.autoresizingMask = [.width, .height]
        contentView = hostView
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The panel's black, corner-clipped backing view. On macOS 26 the corners are a fixed continuous
/// radius. On 27 the view declares its corners through `cornerConfiguration` so AppKit owns them.
/// A borderless panel has no container corners, so the concentric radius always resolves to its
/// 16 pt minimum, which matches a titled window's 16 pt on 27 (measured). The radius comes from
/// `windowCornerRadius`, not from the system.
///
/// Also hosts the hover overlay: a `MirrorOverlayBar` pinned to the top edge, shown while the
/// pointer is over the mirror and hidden otherwise (`updateTrackingAreas`).
private final class MirrorHostView: NSView {
    /// A Tahoe titled window's corner radius (every titled style on 27 resolves to 16 pt).
    static let windowCornerRadius: CGFloat = 16
    static let overlayMargin: CGFloat = 8

    let overlay: MirrorOverlayBar
    private var trackingArea: NSTrackingArea?

    init(frame: NSRect, appIcon: NSImage?, label: String, onUnpin: @escaping () -> Void) {
        overlay = MirrorOverlayBar(icon: appIcon, label: label, onUnpin: onUnpin)
        super.init(frame: frame)
        wantsLayer = true
        guard let layer else { return }
        layer.backgroundColor = NSColor.black.cgColor
        layer.cornerCurve = .continuous
        layer.cornerRadius = Self.windowCornerRadius
        layer.masksToBounds = true

        addSubview(overlay)
        overlay.layer?.zPosition = 1   // above hostLayer, which MirrorPanel adds after this init

        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        // What this floating copy is, for VoiceOver and the Accessibility Inspector: the panel
        // itself carries no title bar or label of its own otherwise.
        setAccessibilityLabel(label.isEmpty ? "Mirrored window" : "Mirror of \(label)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @available(macOS 27.0, *)
    override var cornerConfiguration: NSViewCornerConfiguration? {
        .uniformCorners(radius: .containerConcentric(Self.windowCornerRadius))
    }

    @available(macOS 27.0, *)
    override func viewDidChangeEffectiveCornerRadii() {
        super.viewDidChangeEffectiveCornerRadii()
        guard let radii = effectiveCornerRadii else { return }
        layer?.cornerRadius = radii.topLeft
        // The shadow follows the window's alpha, so recut it for the new corners.
        window?.invalidateShadow()
    }

    override func layout() {
        super.layout()
        let margin = Self.overlayMargin
        overlay.frame = NSRect(x: margin, y: bounds.height - MirrorOverlayBar.height - margin,
                               width: max(0, bounds.width - margin * 2), height: MirrorOverlayBar.height)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        // .activeAlways: the panel never becomes key, so .activeInKeyWindow would never fire.
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { overlay.setVisible(true, animated: !reduceMotion) }
    override func mouseExited(with event: NSEvent) { overlay.setVisible(false, animated: !reduceMotion) }

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}

/// A translucent bar over the top of the mirror, like the system Picture in Picture window's own:
/// the mirrored app's icon, "App — Window title", and a close button that unpins. Fades in while
/// the pointer is over the mirror, out when it leaves (`setVisible`); instant with Reduce Motion.
///
/// A subclass of `NSGlassEffectView` itself, not a plain view with one added as a decoration: the
/// glass only guarantees its own `contentView` sits properly composited within the effect (its
/// docs say so explicitly), and a first attempt at a sibling subview learned why — the glass, being
/// added on top, blurred the hand-drawn icon and text sitting behind it into an unreadable smear.
private final class MirrorOverlayBar: NSGlassEffectView {
    static let height: CGFloat = 44

    private let content: MirrorOverlayContent

    init(icon: NSImage?, label: String, onUnpin: @escaping () -> Void) {
        content = MirrorOverlayContent(icon: icon, label: label, onUnpin: onUnpin)
        super.init(frame: .zero)
        cornerRadius = 14
        contentView = content
        alphaValue = 0
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        content.frame = bounds
    }

    func setVisible(_ visible: Bool, animated: Bool) {
        guard (alphaValue > 0) != visible else { return }
        if visible { isHidden = false }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = animated ? 0.15 : 0
            animator().alphaValue = visible ? 1 : 0
        }, completionHandler: { [weak self] in
            guard let self, self.alphaValue == 0 else { return }
            self.isHidden = true
        })
    }
}

/// The glass's own content: the mirrored app's icon and "App — Window title", drawn directly
/// (rather than through `NSImageView`/`NSTextField`, both `NSControl`s that by default claim a
/// click without moving the window) so a click anywhere on the bar but the close button still
/// drags the panel — `mouseDown` here calls `performDrag` directly, and AppKit's own hit-testing
/// already routes a click on the button to the button first.
private final class MirrorOverlayContent: NSView {
    private static let iconSize: CGFloat = 20
    private static let closeSize: CGFloat = 22

    private let closeButton: NSButton
    private let icon: NSImage?
    private let label: String
    private let onUnpin: () -> Void

    init(icon: NSImage?, label: String, onUnpin: @escaping () -> Void) {
        self.icon = icon
        self.label = label
        self.onUnpin = onUnpin
        closeButton = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil)
                                ?? NSImage(), target: nil, action: nil)
        super.init(frame: .zero)
        closeButton.isBordered = false
        closeButton.imageScaling = .scaleProportionallyDown
        closeButton.contentTintColor = .labelColor
        closeButton.target = self
        closeButton.action = #selector(unpinTapped)
        closeButton.toolTip = "Unpin"
        closeButton.setAccessibilityLabel("Unpin")
        addSubview(closeButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        let size = Self.closeSize
        closeButton.frame = NSRect(x: bounds.width - size - 11, y: (bounds.height - size) / 2, width: size, height: size)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let leading: CGFloat = 14
        var x = leading
        if let icon {
            let size = Self.iconSize
            icon.draw(in: NSRect(x: x, y: (bounds.height - size) / 2, width: size, height: size))
            x += size + 8
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.labelColor,
        ]
        let maxWidth = max(0, closeButton.frame.minX - 8 - x)
        let size = (label as NSString).size(withAttributes: attrs)
        (label as NSString).draw(with: NSRect(x: x, y: (bounds.height - size.height) / 2, width: maxWidth, height: size.height),
                                 options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
    }

    /// A click anywhere but the button (which claims it first) drags the panel, same as clicking
    /// the mirrored content itself.
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }

    @objc private func unpinTapped() { onUnpin() }
}
