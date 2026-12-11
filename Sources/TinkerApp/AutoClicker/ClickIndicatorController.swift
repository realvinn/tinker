import AppKit
import SwiftUI
import TinkerCore

/// A small always-on-top HUD shown while the Auto Clicker is running: a red dot
/// and the word "Clicking", parked in the top-right corner of the main screen where GlassHUD
/// appears (`HUDLayout`), which then shows below it instead of over it.
///
/// The window never becomes key/main and ignores mouse events, so it can't
/// absorb the synthetic clicks the engine posts at the live cursor. `show()`
/// and `hide()` are main-thread and idempotent.
///
/// The SwiftUI view exists only while the HUD is up: `hide()` drops the hosting view, so the
/// pulse animation (and its display-link ticks) can't keep running in an ordered-out window.
final class ClickIndicatorController {
    private var panel: IndicatorPanel?

    /// Size of the floating pill, in points.
    private static let pillSize = NSSize(width: 120, height: 34)

    /// Show the HUD, creating and positioning the window if needed. Idempotent.
    func show() {
        let panel = panel ?? IndicatorPanel(contentRect: NSRect(origin: .zero, size: Self.pillSize))
        self.panel = panel
        if panel.contentView as? NSHostingView<ClickIndicatorView> == nil {
            let host = NSHostingView(rootView: ClickIndicatorView())
            host.frame = NSRect(origin: .zero, size: Self.pillSize)
            host.autoresizingMask = [.width, .height]
            panel.contentView = host
        }
        positionTopRight(panel)
        panel.orderFrontRegardless()   // never makeKeyAndOrderFront — must not steal focus
    }

    /// Hide the HUD. Idempotent; keeps the empty window around for cheap reuse.
    func hide() {
        MainActor.assumeIsolated { GlassHUD.occupiedCorner = nil }
        guard let panel else { return }
        panel.orderOut(nil)
        panel.contentView = nil
    }

    // MARK: - Private

    /// Park the pill in the top-right of the main screen's visible area, where GlassHUD goes
    /// (`HUDLayout.inset` from the corner), and tell GlassHUD so it shows below. Guards nil screen.
    private func positionTopRight(_ panel: NSPanel) {
        guard let visible = NSScreen.main?.visibleFrame else { return }
        let frame = HUDLayout.frame(size: Self.pillSize, in: visible)
        panel.setFrameOrigin(frame.origin)
        MainActor.assumeIsolated { GlassHUD.occupiedCorner = frame }
    }
}

/// Borderless, non-activating panel that hosts the HUD. Never key/main, ignores
/// mouse events, and floats above normal windows on every Space.
private final class IndicatorPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .statusBar
        // Over a full-screen app too, like GlassHUD: clicks are still being posted there.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true          // synthetic clicks pass straight through
        hidesOnDeactivate = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The pill contents: a gently pulsing red dot and the word "Clicking", on one untinted
/// Liquid Glass capsule. It's a small floating overlay, which is what explicit glass is for.
/// Glass draws its own edge (so no outline) and adapts to Reduce Transparency and Increase
/// Contrast by itself. Not `.interactive()`: the panel ignores the mouse. With Reduce Motion on,
/// the dot holds still.
private struct ClickIndicatorView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateBox private var pulsing = false

    var body: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(Color.red)
                .frame(width: 9, height: 9)
                .opacity(pulsing ? 0.35 : 1)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.7).repeatForever(autoreverses: true),
                           value: pulsing)
            Text("Clicking")
                .font(.callout.weight(.medium))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Auto Clicker is clicking")
        .onAppear { pulsing = !reduceMotion }
        // Turning Reduce Motion on mid-run stops the pulse (a nil animation replaces the
        // repeating one); turning it off starts it.
        .onChange(of: reduceMotion) { _, reduce in pulsing = !reduce }
    }
}
