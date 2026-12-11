import AppKit
import SwiftUI
import TinkerCore

/// Dictation's floating pill: one Liquid Glass panel at the bottom centre of the screen the pointer
/// is on, showing the state (getting ready, listening, finishing, or an error), the newest words of
/// the live transcript and an input-level meter. `GlassHUD` is one line of text in a corner, which
/// can't carry a transcript, so Dictation has its own; the rules are the same (see
/// Support/Glass.swift): a single untinted glass shape with nothing glass inside it.
///
/// Never takes focus or clicks (a borderless non-activating panel that ignores the mouse), so the
/// app being dictated into keeps the cursor. Hidden, it holds nothing: the panel and its SwiftUI
/// view are freed at once. Main thread only.
@MainActor
final class DictationPill {
    enum Kind: Equatable {
        case preparing, listening, finishing
        case failure(DictationFailure)
    }

    struct Content: Equatable {
        var kind: Kind
        /// The live transcript, the settled text and the current guess.
        var text = ""
        /// Input level, 0...1.
        var level: Float = 0
    }

    static let width: CGFloat = 380

    private var panel: DictationPillPanel?
    private var host: NSHostingView<DictationPillView>?
    private var content: Content?

    /// Shows the pill, or updates it in place when it is already up.
    func show(_ next: Content) {
        let kindChanged = next.kind != content?.kind
        guard next != content else { return }
        content = next
        if let host, panel?.isVisible == true {
            host.rootView = DictationPillView(content: next)
            layout(repositioning: false)
        } else {
            let panel = self.panel ?? DictationPillPanel()
            self.panel = panel
            let host = NSHostingView(rootView: DictationPillView(content: next))
            panel.contentView = host
            self.host = host
            layout(repositioning: true)
            panel.alphaValue = 1
            panel.orderFrontRegardless()   // never makeKey: the pill must not take focus
        }
        if kindChanged { announce(next.kind) }
    }

    func hide() {
        content = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        host = nil
        panel = nil
    }

    private func layout(repositioning: Bool) {
        guard let panel, let host else { return }
        let size = CGSize(width: Self.width, height: ceil(host.fittingSize.height))
        let frame: CGRect
        if repositioning {
            let screens = NSScreen.screens
            guard let index = HUDLayout.screenIndex(containing: NSEvent.mouseLocation, in: screens.map(\.frame)) else { return }
            frame = DictationPillLayout.frame(size: size, in: screens[index].visibleFrame)
        } else {
            frame = DictationPillLayout.resized(panel.frame, to: size)
        }
        guard frame != panel.frame else { return }
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    /// The panel is never focused, so VoiceOver wouldn't read it: say what changed instead.
    private func announce(_ kind: Kind) {
        guard VoiceOver.isOn else { return }
        let text: String
        switch kind {
        case .preparing: text = "Getting ready"
        case .listening: text = "Listening"
        case .finishing: text = "Finishing"
        case .failure(let failure): text = "\(failure.title). \(failure.detail)"
        }
        VoiceOver.announce(text)
    }
}

/// Borderless, non-activating, click-through, on every Space and over full-screen apps.
private final class DictationPillPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: DictationPill.width, height: 60),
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
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct DictationPillView: View {
    let content: DictationPill.Content

    /// The transcript keeps its newest words: about three lines' worth.
    private static let visibleCharacters = 130

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            icon
                .frame(width: 26, height: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if content.kind == .listening {
                        Text("Esc cancels")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                secondaryLine
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(width: DictationPill.width)
        .glassEffect(.regular, in: .rect(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var secondaryLine: some View {
        switch content.kind {
        case .preparing:
            EmptyView()
        case .listening, .finishing:
            if content.text.isEmpty {
                if content.kind == .listening {
                    Text("Say something")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(DictationText.tail(content.text, maxCharacters: Self.visibleCharacters))
                    .font(.system(size: 13))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .failure(let failure):
            Text(failure.detail)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var title: String {
        switch content.kind {
        case .preparing: return "Getting ready…"
        case .listening: return "Listening"
        case .finishing: return "Finishing…"
        case .failure(let failure): return failure.title
        }
    }

    @ViewBuilder private var icon: some View {
        switch content.kind {
        case .preparing, .finishing:
            ProgressView().controlSize(.small)
        case .listening:
            DictationLevelBars(level: content.level)
        case .failure(let failure):
            Image(systemName: failure.symbol)
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 18, weight: .medium))
        }
    }
}

/// Five bars that rise with the input level: the middle one most. Plain values, redrawn about a
/// dozen times a second while listening; Reduce Motion drops the easing and nothing else moves.
private struct DictationLevelBars: View {
    let level: Float
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let weights: [CGFloat] = [0.55, 0.8, 1, 0.8, 0.55]

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(Self.weights.indices, id: \.self) { index in
                Capsule()
                    .fill(Color.primary)
                    .frame(width: 3, height: 4 + 20 * CGFloat(level) * Self.weights[index])
            }
        }
        .frame(height: 26)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: level)
    }
}
