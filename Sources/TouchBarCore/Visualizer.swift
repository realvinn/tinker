import Foundation

/// The clamped, smoothed bar heights of the equaliser. Pure: the effectful part (random
/// targets in decorative mode, FFT bins in realtime mode) is computed by the caller and fed
/// in as `targets`. This makes the animation's smoothing and decay behaviour testable.
public struct VisualizerLevels: Equatable {
    public private(set) var bars: [Float]
    /// How far each bar moves toward its target per frame (0…1). Higher = snappier.
    public let smoothing: Float

    public init(count: Int, smoothing: Float = 0.35) {
        self.bars = Array(repeating: 0, count: max(1, count))
        self.smoothing = min(1, max(0.01, smoothing))
    }

    /// Move each bar a fraction `smoothing` toward its target, clamped to 0…1. If `targets`
    /// is shorter than `bars`, missing targets are treated as 0 (so the tail decays).
    public mutating func advance(towards targets: [Float]) {
        for i in bars.indices {
            let target = i < targets.count ? clamp01(targets[i]) : 0
            bars[i] += (target - bars[i]) * smoothing
            bars[i] = clamp01(bars[i])
        }
    }

    /// Convenience: decay every bar toward zero (paused/stopped).
    public mutating func decay() {
        advance(towards: [])
    }

    public var isEffectivelySilent: Bool {
        bars.allSatisfy { $0 < 0.01 }
    }
}

/// True when every value is within `threshold` of zero: nothing a frame could draw would show.
public func isVisuallyFlat(_ values: [Float], threshold: Float = 0.01) -> Bool {
    values.allSatisfy { abs($0) < threshold || !$0.isFinite }
}

/// When the visualizer can stop its frame timer. Fed every frame it draws, it tracks how many
/// frames in a row were flat (bars and the displayed wave): one flat frame is enough for the bars
/// and wave looks, but the spectrogram still scrolls earlier frames across the bar, so it is blank
/// only after `historyLength` flat frames in a row.
public struct VisualizerRest: Equatable {
    /// Frames the spectrogram keeps on screen.
    public let historyLength: Int
    public let threshold: Float
    /// Flat frames in a row, capped at `historyLength`.
    public private(set) var flatFrames: Int

    /// Starts at rest: nothing drawn yet is a blank canvas.
    public init(historyLength: Int, threshold: Float = 0.01) {
        self.historyLength = max(1, historyLength)
        self.threshold = threshold
        self.flatFrames = self.historyLength
    }

    /// Records one drawn frame: the bar heights (0…1) and the wave as displayed (−1…1).
    public mutating func note(bars: [Float], wave: [Float]) {
        if isVisuallyFlat(bars, threshold: threshold) && isVisuallyFlat(wave, threshold: threshold / 2) {
            flatFrames = min(historyLength, flatFrames + 1)
        } else {
            flatFrames = 0
        }
    }

    /// The history was cleared, so only the current frame matters.
    public mutating func historyCleared() {
        if flatFrames > 0 { flatFrames = historyLength }
    }

    /// The latest frame drew nothing (the bars and wave looks are at rest).
    public var isFlat: Bool { flatFrames > 0 }
    /// Every frame the spectrogram still shows was flat.
    public var historyIsFlat: Bool { flatFrames >= historyLength }
}

/// Reduces an FFT magnitude array to `count` normalised bars (0…1) for a music spectrum:
/// bass on the left, treble on the right. Pure. Empirically tuned against live audio.
///
/// The defaults matter — a naive linear scale makes bass clip to full and treble vanish,
/// because music has far more energy in the low end (it looked like "just a wave"). So:
///  • log-spaced bands from `minBin` to `maxBin` (skip the DC bin and the noisy top octave
///    near Nyquist, which otherwise pins the last bar),
///  • a `tiltPerBand` dB boost that rises with frequency to counter the natural bass-heavy
///    falloff, so treble bars are actually visible,
///  • dB (not linear) amplitude, mapped from `floorDb…ceilDb` to 0…1 — matching how loudness
///    is perceived — so each band uses its dynamic range instead of clipping.
public func spectrumBins(
    _ magnitudes: [Float],
    count: Int,
    minBin: Int = 2,
    maxBin: Int? = nil,
    floorDb: Float = -60,
    ceilDb: Float = -6,
    tiltPerBand: Float = 4.0
) -> [Float] {
    let count = max(1, count)
    let n = magnitudes.count
    // Default top ≈ 2/3 of Nyquist — drops the noisy high octave with little musical content.
    let top = min(n, maxBin ?? max(minBin + 1, n * 2 / 3))
    guard n >= 4, top > max(1, minBin), ceilDb > floorDb else {
        return Array(repeating: 0, count: count)
    }

    let lo = Double(max(1, minBin)), hi = Double(top)
    var result = [Float](repeating: 0, count: count)
    for band in 0..<count {
        let e0 = Int(lo * pow(hi / lo, Double(band) / Double(count)))
        let e1 = max(e0 + 1, Int(lo * pow(hi / lo, Double(band + 1) / Double(count))))
        var peak: Float = 0
        for i in e0..<min(e1, n) { peak = max(peak, magnitudes[i]) }
        let tilted = peak * powf(10, (Float(band) * tiltPerBand) / 20)
        let db = 20 * log10f(max(tilted, 1e-9))
        result[band] = clamp01((db - floorDb) / (ceilDb - floorDb))
    }
    return result
}

/// Maps sensitivity to the `floorDb` passed to `spectrumBins`. A LOWER floor widens the mapped dB
/// range downward, so a fixed quiet signal lands on a higher normalised bar — hence higher
/// sensitivity ⇒ lower floor. Only the 0…1 portion lowers the floor: 0 → −35 dB (only loud audio
/// shows), 0.5 → −55 (≈ the old hardcoded feel), 1 → −75 (quiet audio shows too). Beyond 1 the
/// floor holds at −75 and extra sensitivity is applied as amplitude gain (see `visualizerGain`).
public func visualizerFloorDb(sensitivity: Float) -> Float {
    let s = min(1, max(0, sensitivity))
    return -35 - s * 40
}

/// The amplitude multiplier applied to normalised bars for sensitivity above 1x. At or below 1x
/// the floor mapping alone handles it (gain = 1); above 1x each bar is scaled (and re-clamped to
/// 1) so the spectrum reacts harder — e.g. 5x makes quiet passages swing to full height. There is
/// no hard cap: a 10x value scales 10×.
public func visualizerGain(sensitivity: Float) -> Float {
    return max(1, sensitivity)
}

private func clamp01(_ x: Float) -> Float {
    guard x.isFinite else { return 0 }
    return min(1, max(0, x))
}
