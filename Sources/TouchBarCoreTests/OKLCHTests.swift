import Foundation
import TouchBarCore

func runOKLCHTests() {
    suite("oklchToRGB")

    func closeEnough(_ a: Double, _ b: Double, _ tolerance: Double = 0.001) -> Bool {
        abs(a - b) < tolerance
    }

    let black = oklchToRGB(l: 0, c: 0, h: 0)
    expect(closeEnough(black.r, 0) && closeEnough(black.g, 0) && closeEnough(black.b, 0),
           "l=0,c=0 is black", "\(black)")

    let white = oklchToRGB(l: 1, c: 0, h: 0)
    expect(closeEnough(white.r, 1) && closeEnough(white.g, 1) && closeEnough(white.b, 1),
           "l=1,c=0 is white regardless of hue", "\(white)")

    // Hand-computed reference point (Björn Ottosson's OKLab formula, verified with a standalone
    // Python implementation).
    let reference = oklchToRGB(l: 0.35, c: 0.10, h: 0)
    expect(closeEnough(reference.r, 0.3825) && closeEnough(reference.g, 0.1205) && closeEnough(reference.b, 0.2209),
           "l=0.35,c=0.10,h=0 matches hand-computed reference", "\(reference)")

    let allInRange = [black, white, reference].allSatisfy { color in
        let finiteCheck = color.r.isFinite && color.g.isFinite && color.b.isFinite
        let rangeCheck = color.r >= 0 && color.r <= 1 && color.g >= 0 && color.g <= 1 && color.b >= 0 && color.b <= 1
        return finiteCheck && rangeCheck
    }
    expect(allInRange, "all channels stay within 0...1")

    // High chroma at extreme lightness is out of sRGB gamut — must clip, not crash or NaN.
    let outOfGamut = oklchToRGB(l: 0.95, c: 0.5, h: 200)
    expect(outOfGamut.r.isFinite && outOfGamut.g.isFinite && outOfGamut.b.isFinite,
           "extreme chroma clips instead of producing NaN", "\(outOfGamut)")

    suite("oklchSwatches")

    let swatches = oklchSwatches(count: 6, lightness: 0.35, chroma: 0.10)
    expect(swatches.count == 6, "returns the requested count", "\(swatches.count)")

    var uniqueCount = 0
    for i in 0..<swatches.count {
        var isDuplicate = false
        for j in 0..<i where closeEnough(swatches[i].r, swatches[j].r)
            && closeEnough(swatches[i].g, swatches[j].g) && closeEnough(swatches[i].b, swatches[j].b) {
            isDuplicate = true
        }
        if !isDuplicate { uniqueCount += 1 }
    }
    expect(uniqueCount == 6, "all 6 hues produce visually distinct colors", "\(swatches)")

    expect(oklchSwatches(count: 0, lightness: 0.5, chroma: 0.1).isEmpty, "count 0 returns no swatches")

    suite("relativeLuminance")

    let lumBlack = relativeLuminance(r: 0, g: 0, b: 0)
    expect(closeEnough(lumBlack, 0), "black has zero luminance", "\(lumBlack)")

    let lumWhite = relativeLuminance(r: 1, g: 1, b: 1)
    expect(closeEnough(lumWhite, 1), "white has unit luminance", "\(lumWhite)")

    suite("contrastRatio")

    let blackVsWhite = contrastRatio((r: 0, g: 0, b: 0), (r: 1, g: 1, b: 1))
    expect(closeEnough(blackVsWhite, 21, 0.1), "black vs white is ~21:1", "\(blackVsWhite)")

    let grey = (r: 0.4, g: 0.4, b: 0.4)
    expect(closeEnough(contrastRatio(grey, grey), 1), "identical colours are exactly 1:1",
           "\(contrastRatio(grey, grey))")

    suite("contrastAwareTextRGB")

    for H in [0.0, 90.0, 180.0, 270.0] {
        let bg = oklchToRGB(l: 0.35, c: 0.10, h: H)
        let aa = contrastAwareTextRGB(hue: H, chroma: 0.13, target: .aa, background: bg)
        let aaa = contrastAwareTextRGB(hue: H, chroma: 0.13, target: .aaa, background: bg)
        let mx = contrastAwareTextRGB(hue: H, chroma: 0.13, target: .max, background: bg)
        let caa = contrastRatio(aa, bg)
        let caaa = contrastRatio(aaa, bg)
        let cmx = contrastRatio(mx, bg)

        expect(caa >= 4.5, "hue \(Int(H)): .aa text meets 4.5:1", "\(caa)")
        // .aaa meets 7.0 where the gamut allows; if it had to fall back it returns the
        // max-achievable colour, which must still be readable (>= 4.5).
        let aaaReadable = caaa >= 7.0 || (closeEnough(caaa, cmx, 1e-6) && caaa >= 4.5)
        expect(aaaReadable, "hue \(Int(H)): .aaa text meets 7.0:1 (or falls back to readable max)",
               "\(caaa)")
        expect(cmx >= caaa - 1e-9 && caaa >= caa - 1e-9,
               "hue \(Int(H)): .max >= .aaa >= .aa contrast",
               "max=\(cmx) aaa=\(caaa) aa=\(caa)")
    }

    // Gamut-fallback sanity: against a mid-grey background even pure black/white can't reach 7:1,
    // so .aaa must fall back to the .max result rather than crash or return something unreadable.
    let greyBG = (r: 0.5, g: 0.5, b: 0.5)
    let fbAAA = contrastAwareTextRGB(hue: 40, chroma: 0.20, target: .aaa, background: greyBG)
    let fbMAX = contrastAwareTextRGB(hue: 40, chroma: 0.20, target: .max, background: greyBG)
    let fbFinite = fbAAA.r.isFinite && fbAAA.g.isFinite && fbAAA.b.isFinite
        && fbAAA.r >= 0 && fbAAA.r <= 1 && fbAAA.g >= 0 && fbAAA.g <= 1 && fbAAA.b >= 0 && fbAAA.b <= 1
    expect(fbFinite, "unreachable .aaa target stays finite and in range", "\(fbAAA)")
    expect(closeEnough(fbAAA.r, fbMAX.r) && closeEnough(fbAAA.g, fbMAX.g) && closeEnough(fbAAA.b, fbMAX.b),
           "unreachable .aaa target falls back to the max-achievable colour", "\(fbAAA) vs \(fbMAX)")

    suite("hueTrackRGB")

    let trackBlack = hueTrackRGB(fraction: 0, lightness: 0.35, chroma: 0.10)
    expect(closeEnough(trackBlack.r, 0) && closeEnough(trackBlack.g, 0) && closeEnough(trackBlack.b, 0),
           "fraction 0 is pure black", "\(trackBlack)")

    let trackWhite = hueTrackRGB(fraction: 1, lightness: 0.35, chroma: 0.10)
    expect(closeEnough(trackWhite.r, 1) && closeEnough(trackWhite.g, 1) && closeEnough(trackWhite.b, 1),
           "fraction 1 is pure white", "\(trackWhite)")

    // Middle of the track is a real (chromatic) colour, not grey — the channels differ.
    let trackMid = hueTrackRGB(fraction: 0.5, lightness: 0.35, chroma: 0.10)
    let isGrey = closeEnough(trackMid.r, trackMid.g) && closeEnough(trackMid.g, trackMid.b)
    expect(!isGrey, "the middle of the track is chromatic, not grey", "\(trackMid)")

    // Continuous at the ramp/sweep seam: the black ramp's end meets the sweep's start (hue 0).
    let seamRamp = hueTrackRGB(fraction: 0.12, lightness: 0.35, chroma: 0.10, edge: 0.12)
    let seamSweep = hueTrackRGB(fraction: 0.1200001, lightness: 0.35, chroma: 0.10, edge: 0.12)
    expect(closeEnough(seamRamp.r, seamSweep.r, 0.01) && closeEnough(seamRamp.g, seamSweep.g, 0.01)
        && closeEnough(seamRamp.b, seamSweep.b, 0.01),
           "black ramp meets the hue sweep continuously", "\(seamRamp) vs \(seamSweep)")

    // Every sampled position stays finite and in gamut.
    let trackInRange = stride(from: 0.0, through: 1.0, by: 0.05).allSatisfy { f in
        let c = hueTrackRGB(fraction: f, lightness: 0.80, chroma: 0.13)
        return c.r.isFinite && c.g.isFinite && c.b.isFinite
            && c.r >= 0 && c.r <= 1 && c.g >= 0 && c.g <= 1 && c.b >= 0 && c.b <= 1
    }
    expect(trackInRange, "all track positions stay finite and in 0...1")
}
