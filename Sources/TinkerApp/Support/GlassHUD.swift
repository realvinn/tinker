import AppKit
import SwiftUI
import TinkerCore

/// Transient on-screen feedback for a hotkey: one Liquid Glass capsule with a symbol, a title, an
/// optional subtitle and an optional level bar, in the top-right corner of the screen the pointer
/// is on (where macOS 26 shows its own volume HUD).
///
///     GlassHUD.shared.show(symbol: "speaker.wave.2.fill", title: "Spotify",
///                          subtitle: "Volume 150%", level: 1.5, maxLevel: 2)
///
/// - A call while it is up updates it in place (one window, no restacking, no flicker) and keeps it
///   up 1.2 s longer; then it fades out over 0.25 s. With Reduce Motion it just goes.
/// - It never takes focus or clicks: a borderless non-activating panel that ignores the mouse,
///   floats above full-screen apps and joins every Space.
/// - Hidden costs nothing: the panel is ordered out at once, and 10 s later the panel and its
///   SwiftUI view are freed. Timing and placement live in TinkerCore (`HUDTimeline`, `HUDLayout`,
///   `HUDLevel`), which the tests drive.
/// - Reduce Transparency and Increase Contrast need nothing here: the system glass follows them.
///
/// Main thread only.
@MainActor
final class GlassHUD {
    static let shared = GlassHUD()

    /// Fixed so the capsule doesn't jump as a percentage gains a digit; the height follows the
    /// content (a subtitle or a level bar adds a row).
    static let width: CGFloat = 280
    /// Another overlay in the top-right corner (the Auto Clicker's "Clicking" pill) while it
    /// shows; a HUD that appears then sits below it.
    static var occupiedCorner: CGRect?

    private var panel: GlassHUDPanel?
    private var host: NSHostingView<GlassHUDView>?
    private var content: GlassHUDContent?
    private lazy var timeline: HUDTimeline = {
        let timeline = HUDTimeline(scheduler: QueueScheduler(queue: .main)) { [weak self] step in
            self?.perform(step)
        }
        timeline.animatesFade = { !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        return timeline
    }()

    private init() {}

    /// Shows the HUD, or updates it in place if it is already up.
    /// - Parameters:
    ///   - symbol: an SF Symbol name.
    ///   - level: draws a bar filled to `level` on a 0…`maxLevel` track; nil for none. Clamped.
    ///   - maxLevel: the track's end, at least 1. Above 1 (a 200% boost) a tick marks 1.0 and the
    ///     fill past it is drawn as boost.
    ///   - announce: whether VoiceOver says a change. A bar that fills over half a second would be
    ///     read out at every step; the caller says it once, on the first show, and passes false after.
    func show(symbol: String, title: String, subtitle: String? = nil, level: Double? = nil,
              maxLevel: Double = 1, announce: Bool = true) {
        let next = GlassHUDContent(symbol: symbol, title: title, subtitle: subtitle,
                                   level: HUDLevel(level, maxLevel: maxLevel))
        let changed = next != content
        content = next
        if changed, let host, panel?.isVisible == true {
            host.rootView = GlassHUDView(content: next)
            layout(repositioning: false)
        }
        timeline.show()   // when it isn't up, .appear builds, fills, positions and orders it in
        if changed && announce { self.announce(next) }
    }

    /// Takes it down now, with the usual fade unless `animated` is false.
    func hide(animated: Bool = true) {
        timeline.hide(animated: animated)
    }

    // MARK: Steps

    private func perform(_ step: HUDTimeline.Step) {
        switch step {
        case .appear:
            guard let content else { return }
            let panel = self.panel ?? GlassHUDPanel()
            self.panel = panel
            if let host {
                host.rootView = GlassHUDView(content: content)
            } else {
                let host = NSHostingView(rootView: GlassHUDView(content: content))
                panel.contentView = host
                self.host = host
            }
            layout(repositioning: true)
            setAlpha(1, over: 0)
            panel.orderFrontRegardless()   // never makeKey: the HUD must not take focus
        case .cancelFade:
            setAlpha(1, over: 0.12)
        case .fadeOut(let duration):
            setAlpha(0, over: duration)
        case .orderOut:
            panel?.orderOut(nil)
        case .release:
            panel?.orderOut(nil)
            panel?.contentView = nil
            host = nil
            panel = nil
        }
    }

    /// Sizes the panel to the content and pins it to the top-right corner. Only a fresh appearance
    /// picks the screen again: an update keeps the HUD where it is, anchored at its top-right.
    private func layout(repositioning: Bool) {
        guard let panel, let host else { return }
        let size = CGSize(width: Self.width, height: ceil(host.fittingSize.height))
        let frame: CGRect
        if repositioning {
            let frames = NSScreen.screens.map(\.frame)
            guard let index = HUDLayout.screenIndex(containing: NSEvent.mouseLocation, in: frames) else { return }
            frame = HUDLayout.frame(size: size, in: NSScreen.screens[index].visibleFrame, below: Self.occupiedCorner)
        } else {
            let old = panel.frame
            frame = CGRect(x: old.maxX - size.width, y: old.maxY - size.height,
                           width: size.width, height: size.height)
        }
        guard frame != panel.frame else { return }
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    /// Through the animator even when instant: a new animator value replaces a fade still running,
    /// where a plain assignment would be overwritten by the fade's next frame.
    private func setAlpha(_ alpha: CGFloat, over duration: TimeInterval) {
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = alpha
        }
    }

    /// The panel is never focused, so VoiceOver wouldn't read it: say what changed instead.
    private func announce(_ content: GlassHUDContent) {
        guard VoiceOver.isOn else { return }
        var text = [content.title, content.subtitle].compactMap { $0 }.joined(separator: ", ")
        if let level = content.level, content.subtitle == nil { text += ", \(level.percent)%" }
        VoiceOver.announce(text)
    }
}

/// What one HUD shows.
private struct GlassHUDContent: Equatable {
    let symbol: String
    let title: String
    let subtitle: String?
    let level: HUDLevel?
}

/// Borderless, non-activating, click-through, on every Space and over full-screen apps. Never
/// key or main, so showing it can't take focus from the app the hotkey was pressed in.
private final class GlassHUDPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: GlassHUD.width, height: 44),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none   // no system zoom-in; appearing is instant, leaving fades
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The capsule: one untinted Liquid Glass shape (small floating overlay, so explicit glass is
/// right here; see Support/Glass.swift). Not `.interactive()`: the panel ignores the mouse.
private struct GlassHUDView: View {
    let content: GlassHUDContent

    /// Compact, about as tall as macOS 26's own volume banner: with a level bar the subtitle
    /// (a device, a percentage) shares the title's line, right-aligned, so a volume or
    /// brightness change is two short rows — name, then bar — not three.
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: content.symbol)
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 17, weight: .medium))
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: content.level == nil ? 1 : 5) {
                if content.level != nil {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        title
                        Spacer(minLength: 0)
                        if let subtitle = content.subtitle {
                            Text(subtitle)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                } else {
                    title
                    if let subtitle = content.subtitle {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                if let level = content.level {
                    GlassHUDLevelBar(level: level)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 14)
        .padding(.trailing, 20)   // the capsule's round end eats into the right edge
        .padding(.vertical, 9)
        .frame(width: GlassHUD.width)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .combine)
        .accessibilityValue(content.level.map { "\($0.percent) percent" } ?? "")
    }

    private var title: some View {
        Text(content.title)
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            // The subtitle gives way first: a long device name truncates, the title doesn't.
            .layoutPriority(1)
    }
}

/// A 5 pt track filled to the level. Past 1.0 on a boost track the fill turns orange, and a tick
/// marks where 1.0 is.
private struct GlassHUDLevelBar: View {
    let level: HUDLevel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let unity = level.unityFraction.map { width * $0 } ?? width
            let fill = width * level.fraction
            let bar = ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(contrast == .increased ? 0.35 : 0.15))
                if level.isBoosted {
                    Capsule().fill(Color.orange).frame(width: fill)
                }
                Capsule().fill(Color.primary).frame(width: min(fill, unity))
                if level.unityFraction != nil {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.primary.opacity(0.6))
                        .frame(width: 2, height: 9)
                        .offset(x: unity - 1)
                }
            }
            // Only the boosted track needs `vibrancyProof()`, and then on the bar as a whole, not
            // just the orange fill: it stacks the primary fill straight over the orange one
            // (pre-unity), and rasterizing only the orange leaf left the still-vibrant primary
            // sampling *its* rendered pixels as backdrop instead of the capsule's real one,
            // tinting white to peach and blurring the unity tick into it. One layer for track,
            // fill and tick keeps every colour as SwiftUI resolved it. An unboosted bar has no
            // orange to stack over, so it is left to blend with the glass as before.
            Group {
                if level.isBoosted {
                    bar.vibrancyProof()
                } else {
                    bar
                }
            }
            .frame(height: 5)
            .frame(maxHeight: .infinity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: level.fraction)
        }
        .frame(height: 9)
        .accessibilityHidden(true)
    }
}
