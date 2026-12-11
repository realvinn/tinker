import Foundation

/// Converts an OKLCH color (perceptually uniform lightness/chroma/hue) to sRGB. `l` is
/// lightness (0 = black, 1 = white), `c` is chroma (0 = grey; roughly 0...0.4 stays in sRGB
/// gamut depending on hue/lightness), `h` is hue in degrees (wraps every 360).
///
/// Implements Björn Ottosson's OKLab conversion
/// (https://bottosson.github.io/posts/oklab/): OKLCH -> OKLab (polar -> Cartesian) -> LMS cube
/// roots -> linear sRGB -> gamma-encoded sRGB. Out-of-gamut results (common at high chroma) are
/// clipped to 0...1 before gamma encoding rather than producing negative or NaN output.
public func oklchToRGB(l: Double, c: Double, h: Double) -> (r: Double, g: Double, b: Double) {
    let hRadians = h * .pi / 180
    let a = c * cos(hRadians)
    let b = c * sin(hRadians)

    let l_ = l + 0.3963377774 * a + 0.2158037573 * b
    let m_ = l - 0.1055613458 * a - 0.0638541728 * b
    let s_ = l - 0.0894841775 * a - 1.2914855480 * b

    let lCubed = l_ * l_ * l_
    let mCubed = m_ * m_ * m_
    let sCubed = s_ * s_ * s_

    let rLinear =  4.0767416621 * lCubed - 3.3077115913 * mCubed + 0.2309699292 * sCubed
    let gLinear = -1.2684380046 * lCubed + 2.6097574011 * mCubed - 0.3413193965 * sCubed
    let bLinear = -0.0041960863 * lCubed - 0.7034186147 * mCubed + 1.7076147010 * sCubed

    return (gammaEncode(rLinear), gammaEncode(gLinear), gammaEncode(bLinear))
}

/// sRGB gamma encoding (IEC 61966-2-1). `linear` is clamped to `0...1` first so the fractional
/// power below is always well-defined.
private func gammaEncode(_ linear: Double) -> Double {
    let clamped = max(0, min(1, linear))
    if clamped <= 0.0031308 {
        return 12.92 * clamped
    }
    return 1.055 * pow(clamped, 1 / 2.4) - 0.055
}

/// `count` colors evenly spaced around the hue wheel at a fixed lightness/chroma — e.g. a row
/// of Touch Bar color swatches that all read as the same visual "weight" despite different
/// hues.
public func oklchSwatches(count: Int, lightness: Double, chroma: Double) -> [(r: Double, g: Double, b: Double)] {
    guard count > 0 else { return [] }
    return (0..<count).map { i in
        oklchToRGB(l: lightness, c: chroma, h: 360.0 * Double(i) / Double(count))
    }
}

/// A WCAG contrast bar for picking readable text: `.aa` (4.5:1, normal text), `.aaa` (7.0:1,
/// enhanced) or `.max` (the highest contrast we can reach). `ratio` is the minimum contrast the
/// target demands, or `nil` for `.max` (no fixed floor — just maximise).
public enum ContrastTarget {
    case aa, aaa, max
    public var ratio: Double? {
        switch self { case .aa: return 4.5; case .aaa: return 7.0; case .max: return nil }
    }
}

/// WCAG relative luminance (0 = black, 1 = white) of GAMMA-ENCODED sRGB components in `0...1`.
/// Each channel is linearised per IEC 61966-2-1, then weighted by the Rec. 709 coefficients.
public func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
    func linearise(_ c: Double) -> Double {
        c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linearise(r) + 0.7152 * linearise(g) + 0.0722 * linearise(b)
}

/// WCAG contrast ratio (`1...21`) between two gamma-encoded sRGB colours: `(Lmax + 0.05) /
/// (Lmin + 0.05)` where `L` is each colour's relative luminance.
public func contrastRatio(_ a: (r: Double, g: Double, b: Double),
                          _ b: (r: Double, g: Double, b: Double)) -> Double {
    let ya = relativeLuminance(r: a.r, g: a.g, b: a.b)
    let yb = relativeLuminance(r: b.r, g: b.g, b: b.b)
    return (max(ya, yb) + 0.05) / (min(ya, yb) + 0.05)
}

/// The lightness increment `contrastSweep` walks, exposed so a caller that needs a rung's
/// lightness can derive it from the rung's index instead of re-deriving the ladder.
let contrastSweepStep = 0.02

/// Sweeps lightness `0...1` in `contrastSweepStep` steps at a fixed hue/chroma, pairing each
/// resulting sRGB colour with its contrast against `background`. The shared building block for
/// `contrastAwareTextRGB`.
func contrastSweep(hue: Double, chroma: Double,
                   background: (r: Double, g: Double, b: Double))
    -> [(rgb: (r: Double, g: Double, b: Double), contrast: Double)] {
    (0...50).map { step in
        let rgb = oklchToRGB(l: Double(step) * contrastSweepStep, c: chroma, h: hue)
        return (rgb, contrastRatio(rgb, background))
    }
}

/// Picks a text colour that keeps `hue` (and, where it can, `chroma`) yet meets `target`'s
/// contrast against `background`. `.max` returns the highest-contrast lightness on the hue/chroma
/// line. `.aa`/`.aaa` return the *softest* (lowest-contrast) lightness that still clears the
/// target's ratio; if none clears it, chroma is stepped down (×0.6 repeatedly, ending at 0) and
/// the softest passing colour at the first workable chroma is used. If even greyscale can't reach
/// the target, it falls back to the `.max` result so text is never unreadable. Deterministic.
public func contrastAwareTextRGB(hue: Double, chroma: Double, target: ContrastTarget,
                                 background: (r: Double, g: Double, b: Double))
    -> (r: Double, g: Double, b: Double) {
    func maxContrastRGB() -> (r: Double, g: Double, b: Double) {
        contrastSweep(hue: hue, chroma: chroma, background: background)
            .max { $0.contrast < $1.contrast }!.rgb
    }

    guard let t = target.ratio else { return maxContrastRGB() }

    var c = chroma
    while true {
        let passing = contrastSweep(hue: hue, chroma: c, background: background)
            .filter { $0.contrast >= t }
        if let softest = passing.min(by: { $0.contrast < $1.contrast }) {
            return softest.rgb
        }
        if c <= 0 { break }
        c *= 0.6
        if c < 1e-6 { c = 0 }
    }

    return maxContrastRGB()
}

/// Maps a slider position `fraction` (0…1) to a colour that runs pure **black → a hue sweep at
/// `lightness`/`chroma` → pure white**, with a neutral ramp of width `edge` at each end. So
/// `fraction == 0` is black and `fraction == 1` is white (the achromatic extremes a fixed-chroma
/// hue sweep can never reach), while the middle sweeps the whole hue wheel. Continuous across the
/// zone boundaries (the ramps meet the sweep at hue 0 / 360, both red). `edge` is clamped to
/// `0...0.49` so the two ramps never overlap.
public func hueTrackRGB(fraction: Double, lightness: Double, chroma: Double, edge: Double = 0.12)
    -> (r: Double, g: Double, b: Double) {
    let f = min(1, max(0, fraction))
    let e = min(0.49, max(0, edge))

    if f <= e {                                   // black → (lightness, chroma, hue 0)
        let t = e > 0 ? f / e : 1
        return oklchToRGB(l: t * lightness, c: t * chroma, h: 0)
    }
    if f >= 1 - e {                               // (lightness, chroma, hue 360) → white
        let t = e > 0 ? (f - (1 - e)) / e : 1
        return oklchToRGB(l: lightness + t * (1 - lightness), c: chroma * (1 - t), h: 360)
    }
    let hue = 360 * (f - e) / (1 - 2 * e)         // hue sweep across the middle
    return oklchToRGB(l: lightness, c: chroma, h: hue)
}
