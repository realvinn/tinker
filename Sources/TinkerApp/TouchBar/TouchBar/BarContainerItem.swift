import AppKit
import TouchBarCore

/// Conformers expose the one part of their view that should flex to absorb leftover bar
/// width, weighted against sibling conformers — e.g. NowPlayingItem's text field (weight 2)
/// and VisualizerItem's bars (weight 1) split any leftover space at a fixed 2:1 ratio,
/// enforced by BarContainerItem via a direct width-multiplier constraint between them (equal
/// content-hugging priorities alone would just split it ~evenly, not at a given ratio).
protocol FlexibleWidthWidget {
    var flexibleView: NSView { get }
    var flexibleWeight: CGFloat { get }
}

/// A single full-width Touch Bar item holding every widget, so multi-finger pan gestures can
/// be captured anywhere across the bar. The root is a `PanContainerView` (which reads live
/// touch counts, and pins ITSELF to the real Touch Bar window's width — see its own doc
/// comment); the widgets' views are laid out inside it.
///
/// Layout is an explicit left-to-right CONSTRAINT CHAIN of the widget views directly in pan —
/// not nested stacks, not a `.fill` stack, not gravity areas. Each of those was tried and
/// measured to fail (see git history): a nested NSStackView ignores hugging set on itself so
/// `.fill` stretched the wrong group (383pt leftStack); freezing widths at init squished
/// buttons to nothing because icon images hadn't resolved (the "left buttons vanished"
/// regression); gravity areas leave the slack as an uncontrollable gap BETWEEN areas that no
/// member expands into (widgets summed to 814 of 1004pt).
///
/// The chain is deterministic: widget[0].leading = pan.leading, each next widget's leading =
/// previous.trailing + spacing, last.trailing = pan.trailing. Every non-flexible widget keeps
/// its content width (required hugging + a content-determined intrinsic/pinned width) while the
/// flexible ones (nowPlaying/visualizer) get low hugging, so the chain — which spans exactly
/// pan.width — routes the entire remainder into the flexibles, split at their weight ratio. An
/// earlier deferred "lock every non-flexible to its measured fittingSize" pass is gone: with
/// the chain, non-flexible widths are already content-determined, so the lock was redundant and
/// its fragile timing (a one-shot 0.3s delay that silently no-op'd if the bar wasn't in a
/// window yet) caused intermittent bad layouts.
final class BarContainerItem: NSCustomTouchBarItem {
    init(
        identifier: NSTouchBarItem.Identifier,
        left: [NSTouchBarItem],
        center: [NSTouchBarItem],
        right: [NSTouchBarItem],
        gestures: GestureConfig
    ) {
        super.init(identifier: identifier)

        func views(_ items: [NSTouchBarItem]) -> [NSView] { items.compactMap { $0.view } }

        // Gap between adjacent buttons within a group. Wider than the outer group gap so the
        // controls breathe instead of reading as one crammed block.
        let buttonSpacing: CGFloat = 16
        let leftStack = NSStackView(views: views(left)); leftStack.spacing = buttonSpacing
        let centerStack = NSStackView(views: views(center)); centerStack.spacing = buttonSpacing
        let rightStack = NSStackView(views: views(right)); rightStack.spacing = buttonSpacing
        centerStack.distribution = .fill

        // An empty alignment group would still contribute the outer stack's 16pt spacing on its
        // side (doubling the gap there against the edge/neighbour). Hide it so the outer stack —
        // whose detachesHiddenViews defaults to true — drops it and its spacing entirely.
        for (stack, items) in [(leftStack, left), (centerStack, center), (rightStack, right)] where items.isEmpty {
            stack.isHidden = true
        }
        // The outer stack must stretch centerStack (not the gaps) — hug it lower than the gaps.
        centerStack.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)

        // Flexible center members (nowPlaying/visualizer) hug at priority 1 — LOWER than the
        // spacer gaps (defaultLow, 250) — so the surplus width flows into THEM first and the
        // gaps stay minimal, giving a packed look instead of a big empty middle gap. The
        // width-multiplier holds their fixed ratio.
        // Only members with a positive weight flex; a conformer with weight 0 (an
        // unweighted button/slider) keeps its natural width like any fixed widget.
        let flexibles = center.compactMap { $0 as? FlexibleWidthWidget }.filter { $0.flexibleWeight > 0 }
        for flexible in flexibles {
            flexible.flexibleView.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        }
        if let reference = flexibles.first {
            for other in flexibles.dropFirst() {
                other.flexibleView.widthAnchor.constraint(
                    equalTo: reference.flexibleView.widthAnchor,
                    multiplier: other.flexibleWeight / reference.flexibleWeight
                ).isActive = true
            }
        }

        // Two empty spacer views (no intrinsic width) between the three groups. Their
        // indefinite width is what makes the Touch Bar allocate our item the FULL bar (~1004pt)
        // instead of the ~814pt a fixed-width layout would declare — verified: every non-spacer
        // approach (equalSpacing, plain fill, soft floors) collapsed the allocation. The groups
        // then spread across the whole bar. left+center are kept adjacent (leftGap removed) so
        // the surplus pools on ONE side as a single trailing gap before the right group, rather
        // than isolating the left buttons with a lopsided middle gap.
        let midGap = NSView()
        midGap.setContentHuggingPriority(.defaultLow, for: .horizontal)
        midGap.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let layout = NSStackView(views: [leftStack, centerStack, midGap, rightStack])
        layout.orientation = .horizontal
        // Match the 16pt within-group button spacing so the seam between the left group and the
        // first centre item (e.g. mute → album art) isn't tighter than the gaps inside a group.
        layout.spacing = buttonSpacing
        // The centre→right seam crosses BOTH sides of midGap (16 + gap + 16 = 32 even when the
        // gap collapses). Zero the spacing on midGap's leading side so that seam is the same
        // 16pt as every other gap on the bar.
        layout.setCustomSpacing(0, after: centerStack)
        layout.distribution = .fill
        layout.alignment = .centerY
        layout.translatesAutoresizingMaskIntoConstraints = false

        let pan = PanContainerView(config: gestures)
        pan.addSubview(layout)
        NSLayoutConstraint.activate([
            // No left/right edge inset: the Touch Bar hardware already frames the strip with its
            // own black bezel, so the first/last widget sits flush to the physical edge. This also
            // removes the dead tap-margin that used to sit outside the rightmost button and swallow
            // taps aimed at the very edge.
            layout.leadingAnchor.constraint(equalTo: pan.leadingAnchor),
            layout.trailingAnchor.constraint(equalTo: pan.trailingAnchor),
            layout.topAnchor.constraint(equalTo: pan.topAnchor),
            layout.bottomAnchor.constraint(equalTo: pan.bottomAnchor),
        ])

        self.view = pan
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used — this app builds its UI in code")
    }
}
