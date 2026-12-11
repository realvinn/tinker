import AppKit
import TouchBarCore

/// A self-contained, custom-DRAWN three-line karaoke carousel. COMPLETELY STATELESS:
/// given (`lines`, `position`) every frame is derived from scratch — which row goes where,
/// its scale and opacity — so there is no internal state that can desync from playback.
///
///     index    = last line whose timestamp <= position
///     p        = smoothstep(fraction through that line)      // continuous morph
///     geometry = lerp(rest slots, one-slot-up slots, p)      // rows always gliding up
///
/// Crossing a boundary swaps which line is "current", but the geometry at p=1 (old next at
/// centre, full-size/bright) is IDENTICAL to the new arrangement's p=0 — the hand-off is
/// invisible. Pause freezes `position`, which freezes the drawing, automatically.
///
/// The owner drives it with one knob: set `position`. A 30fps timer in the owner advances it
/// while playing; this view never owns timers or animation objects, and only redraws when the
/// position or the sheet actually changed (a paused song costs nothing).
final class LyricsCarouselView: NSView {
    /// The sheet with its timing worked out once (see `LyricSheet`), not per line per frame.
    private(set) var sheet = LyricSheet.empty
    private var lines: [LyricLine] { sheet.lines }
    /// Playhead seconds. Setting a new value dirties the view.
    var position: Double = 0 {
        // The carousel is timer-driven at 30 Hz, but a line sits still until its last ~1.2 s, so
        // most frames would repeat the one before: skip those the sheet can prove identical.
        didSet { if position != oldValue, !sheet.isStill(from: oldValue, to: position) { needsDisplay = true } }
    }

    /// Sets the sheet, rebuilding its timing only when the lines or the extra delay changed (the
    /// owner re-sends both on every poll).
    func show(lines: [LyricLine], extraDelay: Double) {
        guard lines != sheet.lines || extraDelay != sheet.extraDelay else { return }
        let next = LyricSheet(lines: lines, extraDelay: extraDelay)
        guard next != sheet else { return }
        sheet = next
        needsDisplay = true
    }

    // Geometry constants (the Touch Bar field is ~30pt tall).
    private static let slot: CGFloat = 10          // vertical distance between row centres
    private static let neighbourScale: CGFloat = 0.72
    private static let neighbourAlpha: CGFloat = 0.35
    private static let fontSize: CGFloat = 11
    /// Instrumental-break detection: a gap longer than this to the next line shows a dancer.
    static let breakGapThreshold = LyricSheet.breakGapThreshold

    // MARK: - Break dancer (animated, drifting, unique per break)

    /// Dancing kaomoji pool — each break picks a random dancer so no two breaks feel alike.
    private static let dancers = [
        "♪\\(^▽^)ノ", "ヽ(^▽^)♪", "♪(⌒▽⌒)ノ", "\\(^o^)/ ♪", "♪ヽ(・∀・)ノ",
        "♪└(･ω･)┘", "┌(・。・)┘♪", "♪(´▽｀)", "└(￣∀￣)┐♪", "♪٩(◕‿◕)۶♪",
    ]
    /// Per-break random seed, derived from the break's identity (line index + its start
    /// time): one consistent characterisation per break — same dancer, sway speed, wander
    /// pattern — but every break differs from the last. Recomputed lazily on entry.
    private var breakSeed: UInt64 = 0
    private var breakSeedKey: Int?

    /// Deterministic PRNG step (SplitMix64) — stable sequence from a stable seed.
    private func nextRandom(_ state: inout UInt64) -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    /// Song-pace proxy for dancer speed. No BPM is available (Spotify's AppleScript exposes
    /// none, and the web API needs OAuth), so use LINE DENSITY from the lyric sheet: fast
    /// songs have short gaps (~2s), ballads long ones (~5s). ≈1.0× at a 3s median gap,
    /// clamped 0.7–1.4× so it flavours the dance rather than caricaturing it. Computed once per
    /// sheet by `LyricSheet`.
    private func tempoScale() -> Double { sheet.tempoScale }

    override var isFlipped: Bool { true }   // top-down math: negative Y = up

    // MARK: - Derived state (pure functions)

    private func lineIndex(at position: Double) -> Int? { sheet.lineIndex(at: position) }

    // Timing (takeover delays, the user's extra delay, the glide window) is `LyricSheet`'s. The extra
    // delay is user-tunable, since LRCLIB's community stamps vary per track relative to Spotify's
    // licensed lyrics, so when a sheet runs early, add delay live:
    //   defaults write dev.tinker.app MyTouchBar.lyricsExtraDelay -float 0.4
    // (0…2s clamp; the owner re-reads it each poll, so it lands within ~2s, no rebuild needed).

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let index = lineIndex(at: position) else {
            // Pre-song: a CALM dancer idles until the first line — half-speed sway, gentle
            // roam, dimmer than a break dancer. Seeded per sheet so each song gets its own
            // character. Position-driven, so pause freezes it mid-sway like everything else.
            let seedKey = lines.count * 7919 + Int((lines.first?.time ?? 0) * 10)
            if breakSeedKey != seedKey {
                breakSeedKey = seedKey
                breakSeed = UInt64(bitPattern: Int64(seedKey)) &* 0x9E3779B97F4A7C15
                _ = nextRandom(&breakSeed)
            }
            var rng = breakSeed
            let figure = Self.dancers[Int(nextRandom(&rng) % UInt64(Self.dancers.count))]
            let swayHz = (2.2 + Double(nextRandom(&rng) % 18) / 10) * 0.5 * Double(tempoScale())
            let wanderAmp = CGFloat(nextRandom(&rng) % 6)            // 0–5pt gentle roam
            let phase = Double(nextRandom(&rng) % 628) / 100
            let t = position * swayHz + phase
            drawCentred(figure, centerY: 0, fontSize: Self.fontSize * 0.9,
                        alpha: 0.7, dx: CGFloat(sin(t)) * wanderAmp / 2)
            return
        }

        // Effective timeline (`LyricSheet.timeline`): spans run between TAKEOVER-DELAYED stamps,
        // so the glide toward the next line completes exactly when its delayed takeover
        // fires — the p=1/p=0 hand-off stays seamless.
        let (_, effEnd, morphStart) = sheet.timeline(of: index)
        // Morph window = the LAST ~1.2s of the line's effective span, TIME-anchored (not a
        // fraction of the span). The line sits fully centred while it's being sung, then
        // glides up only in its final second so the next line arrives at its (delayed)
        // timestamp. Short lines (<1.2s) fall back to morphing across the whole line.
        let morphF = max(0, min(1, (position - morphStart) / max(0.001, effEnd - morphStart)))
        let p = CGFloat(morphF * morphF * (3 - 2 * morphF))

        let hasPrev = index > 0
        let hasNext = index + 1 < lines.count

        // Is the gap to the next line an instrumental break? (Long hole in timestamps,
        // measured on the effective timeline like everything else.)
        let inBreak = sheet.isInBreak(line: index, at: position)
        var nextText = hasNext ? lines[index + 1].text : ""
        var breakDx: CGFloat = 0, breakBounce: CGFloat = 0, breakScale: CGFloat = 1
        if inBreak {
            // Unique-per-break dancer: seed off the NEXT line's timestamp + index, so each
            // instrumental gets its own characterisation. Position drives the motion, so a
            // pause freezes the dancer mid-groove like everything else.
            let key = index * 100_000 + Int(lines[index + 1].time)
            if breakSeedKey != key {
                breakSeedKey = key
                breakSeed = UInt64(bitPattern: Int64(key)) &* 0x9E3779B97F4A7C15
                _ = nextRandom(&breakSeed)
            }
            var rng = breakSeed
            let figure = Self.dancers[Int(nextRandom(&rng) % UInt64(Self.dancers.count))]
            let swayHz = (2.2 + Double(nextRandom(&rng) % 18) / 10) * Double(tempoScale())
            let wanderAmp = CGFloat(nextRandom(&rng) % 12)               // 0–11pt roam
            let bounceAmp = CGFloat(nextRandom(&rng) % 4) + 1            // 1–4pt hop
            let phase = Double(nextRandom(&rng) % 628) / 100             // 0–2π

            let t = position * swayHz + phase
            let halfWander = wanderAmp / 2
            breakDx = CGFloat(sin(t)) * halfWander                       // sway about centre
            breakBounce = -abs(sin(t * 2.7)) * bounceAmp                 // hoppy vertical bounce
            breakScale = 1 + CGFloat(sin(t * 1.3)) * 0.07                // subtle breathing
            nextText = figure
        }

        // Row layout: each row interpolates UP one slot as p goes 0→1.
        //   prev:   -slot → -2.6*slot  (slides out the top, fading)
        //   centre:  0    → -slot      (becomes the small dim upper row)
        //   next:   +slot →  0         (becomes THE bright centred line)
        func lerp(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * p }
        let slot = Self.slot

        if hasPrev {
            drawCentred(
                lines[index - 1].text,
                centerY: lerp(-slot, -slot * 2.6),
                fontSize: Self.fontSize * lerp(Self.neighbourScale, Self.neighbourScale * 0.85),
                alpha: Self.neighbourAlpha * (1 - p))
        }
        drawCentred(
            lines[index].text,
            centerY: lerp(0, -slot),
            fontSize: Self.fontSize * lerp(1, Self.neighbourScale),
            alpha: lerp(1, Self.neighbourAlpha))
        if hasNext || inBreak {
            // The dancer gets extra life: horizontal sway, vertical hop, breathing scale.
            let baseY = lerp(slot, 0)
            drawCentred(
                nextText,
                centerY: baseY + breakBounce,
                fontSize: Self.fontSize * lerp(Self.neighbourScale, 1) * breakScale,
                alpha: lerp(Self.neighbourAlpha, 1),
                dx: breakDx)
        }
    }

    /// Draws one row, horizontally centred (plus an optional x offset for the dancer),
    /// vertically at `centerY` offset from view centre. Long lines shrink to fit the field
    /// width (floored at 8pt) instead of clipping — the widest line sets the scale for
    /// itself alone, so short lines keep full size.
    private func drawCentred(_ text: String, centerY: CGFloat, fontSize: CGFloat, alpha: CGFloat, dx: CGFloat = 0) {
        guard alpha > 0.01 else { return }
        var size = fontSize
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: size > Self.fontSize * 0.9 ? .medium : .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(alpha),
        ]
        let nsText = text as NSString
        var textSize = nsText.size(withAttributes: attrs)
        let maxWidth = bounds.width - 8
        if textSize.width > maxWidth, textSize.width > 0 {
            size = max(8, size * maxWidth / textSize.width)
            let fitted: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: size, weight: size > Self.fontSize * 0.9 ? .medium : .regular),
                .foregroundColor: NSColor.white.withAlphaComponent(alpha),
            ]
            textSize = nsText.size(withAttributes: fitted)
            let x = (bounds.width - textSize.width) / 2 + dx
            let y = bounds.height / 2 + centerY - textSize.height / 2
            nsText.draw(in: NSRect(x: x, y: y, width: textSize.width + 2, height: textSize.height + 2),
                        withAttributes: fitted)
            return
        }
        let x = (bounds.width - textSize.width) / 2 + dx
        let y = bounds.height / 2 + centerY - textSize.height / 2
        nsText.draw(in: NSRect(x: x, y: y, width: textSize.width + 2, height: textSize.height + 2),
                    withAttributes: attrs)
    }
}
