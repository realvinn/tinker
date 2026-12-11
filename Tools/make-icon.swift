// Renders Tinker's app icon and writes it as an .icns (`make icon` runs it and writes
// Resources/AppIcon.icns, which is committed so `make app` never needs this tool).
//
//     swiftc -O Tools/make-icon.swift -o .build/icon/make-icon
//     .build/icon/make-icon Resources/AppIcon.icns .build/icon
//
// The mark is a polished chrome combination spanner, open jaw up and to the right and ring end
// down and to the left, lying across a deep blue field: the tool you tinker with. It is drawn as a
// flat, full-bleed, hard-edged square on purpose. macOS 26+ turns a plain .icns like that into a
// Tahoe icon by itself (squircle mask, drop shadow, glass rim) and scales the whole square into
// the squircle body, so the spanner's ends stay well clear of the corners the mask cuts away. The
// layered .icon format would give dark and tinted variants, but it only works compiled by Xcode's
// actool.
//
// The outline is vector (CoreGraphics path booleans); the metal is shaded per pixel, because
// chrome only reads as chrome when each edge shows what its slope reflects: a chamfer is raised
// from each pixel's distance to the edge, and the normal it gives picks a colour from a studio
// environment (a blue-tinted sky with a softbox in it, a hard dark horizon, a ground that
// lightens away from it), plus a specular highlight from a light at the top left. Gradients
// drawn along the outline can't do that: they light the inside edges of the jaw and the bore
// from the wrong side. Each size is rendered from the vectors at a multiple of its pixel size and
// box-filtered down, not scaled down from 1024. The system draws a 16 pt icon only about 11 px
// wide inside its rim, so the 16 and 32 px images get a bolder cut: a shorter, fatter spanner with
// a wider jaw and bore, brighter metal on the darker end of the field, and no bloom or glint.
//
// It packs the .icns itself rather than handing an .iconset to iconutil. macOS 27's icns decoder
// (IconServices, so Finder, the Dock, NSWorkspace, and iconutil reading one back) stops one byte
// short of the end of the run-length-packed 16 and 32 px 1× images and loses the blue of their
// last pixel: iconutil's own output drew a dark olive dot in the bottom-right corner of both. PNG
// is no way out. IconServices draws PNG in those two slots (icp4/icp5, or ic04/ic05) as noise,
// and with the slots left empty it draws the 16 pt icon without its rim, from the full cut. So
// they stay packed ARGB, as iconutil writes them, with one padding byte after the packed planes
// for that short read to fall on. Every other size is PNG. The draft is read back through iconutil
// and checked pixel for pixel against the artwork before it replaces the output, so a decoder that
// changes again fails `make icon` instead of shipping a flawed icon; the read-back .iconset is left
// in the work directory to look at.
//
// CoreGraphics and ImageIO only, no dependencies, like the rest of the build.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255
    let g = CGFloat((hex >> 8) & 0xFF) / 255
    let b = CGFloat(hex & 0xFF) / 255
    return CGColor(colorSpace: srgb, components: [r, g, b, alpha])!
}

func dot<V: SIMD>(_ a: V, _ b: V) -> Float where V.Scalar == Float { (a * b).sum() }
func normalize<V: SIMD>(_ v: V) -> V where V.Scalar == Float { v / dot(v, v).squareRoot() }

/// A colour's sRGB components, 0-1, for the per-pixel shading.
func components(_ hex: UInt32) -> SIMD3<Float> {
    SIMD3(Float((hex >> 16) & 0xFF), Float((hex >> 8) & 0xFF), Float(hex & 0xFF)) / 255
}

enum Palette {
    /// The field: electric blue in the top left, where the light comes from, deepening to indigo
    /// in the bottom right, where the spanner's shadow falls.
    static let backgroundLight: UInt32 = 0x3F6DFF
    static let backgroundDark: UInt32 = 0x1A1570
    /// A soft lift behind the spanner, so the metal stands off the field.
    static let bloom: UInt32 = 0x8FB0FF
    static let shadow: UInt32 = 0x06052E
    /// What the polished steel reflects, by height in the studio: below 0 the ground, 0 the
    /// horizon, above it the sky. The sky is tinted with the field's blue, brightest just above
    /// the horizon, with a white softbox at 0.5 that lays a bright stripe across the jaw; the
    /// horizon is a hard dark line; the ground lightens away from it. The hard transitions, not
    /// the smooth ramps between them, are what read as chrome.
    static let environment: [(height: Float, hex: UInt32)] = [
        (-2.0, 0xC2CAE6), (-1.0, 0x9AA4CC), (-0.35, 0x5C6590), (-0.03, 0x1C2038),
        (0.0, 0x9AA7C8), (0.05, 0xF6F8FF), (0.22, 0xC8D6F3), (0.36, 0xB2C4EC),
        (0.46, 0xF2F6FF), (0.5, 0xFFFFFF), (0.56, 0xC9D7F4), (0.75, 0x91A9DE), (2.0, 0x6F88C8),
    ]
    static let specular: UInt32 = 0xFFFFFF
    /// The field's blue bouncing back onto the edges that face the bottom right.
    static let rim: UInt32 = 0x4F7BFF
    static let rimStrength: Float = 0.45
    static let glint: UInt32 = 0xFFFFFF
}

/// The spanner's proportions in design units, in its own frame: x runs along the handle from the
/// ring end to the jaw, y across it, and the origin lands on the icon's centre.
struct Cut {
    var ringX: CGFloat, ringRadius: CGFloat, boreRadius: CGFloat
    var jawX: CGFloat, jawRadius: CGFloat, jawGap: CGFloat
    /// The handle's half-width where it meets each head and at its slimmest, in the middle.
    var shankRing: CGFloat, shankJaw: CGFloat, shankWaist: CGFloat
    /// The radius of the fillets where the handle flows into the heads.
    var neck: CGFloat
    /// How far in from the edge the 45° chamfer runs; inside it the face is flat.
    var bevel: CGFloat
    /// The radius the jaw's tips are rounded to.
    var tip: CGFloat
    /// How far the studio's height sweeps across the icon (the band across the face), and how
    /// far it is lifted: the small cut keeps its metal near the bright end so it reads at 16 px.
    var sweep: Float, lift: Float

    static let full = Cut(ringX: -315, ringRadius: 132, boreRadius: 70,
                          jawX: 282, jawRadius: 172, jawGap: 140,
                          shankRing: 72, shankJaw: 92, shankWaist: 54, neck: 50,
                          bevel: 14, tip: 12, sweep: 1.3, lift: 0.12)
    static let small = Cut(ringX: -270, ringRadius: 185, boreRadius: 92,
                           jawX: 240, jawRadius: 225, jawGap: 172,
                           shankRing: 108, shankJaw: 122, shankWaist: 92, neck: 50,
                           bevel: 40, tip: 30, sweep: 0.05, lift: 0.1)
}

/// `p` grown by `r` all round: it and the round-capped band of width 2r along its outline.
func dilated(_ p: CGPath, by r: CGFloat) -> CGPath {
    p.union(p.copy(strokingWithWidth: 2 * r, lineCap: .round, lineJoin: .round, miterLimit: 1))
}

/// `p` shrunk by `r` all round.
func eroded(_ p: CGPath, by r: CGFloat) -> CGPath {
    p.subtracting(p.copy(strokingWithWidth: 2 * r, lineCap: .round, lineJoin: .round, miterLimit: 1))
}

/// The spanner's outline in the 1024 × 1024 design space (y up), lying on the rising diagonal.
/// The heads and the waisted handle are unioned and then closed (grown and shrunk by the neck
/// radius), which fillets the inside corners where they meet the way a forging does; then the
/// jaw and the bore are cut, and a light opening rounds the jaw's tips.
func spanner(_ cut: Cut) -> CGPath {
    let shank = CGMutablePath()
    shank.move(to: CGPoint(x: cut.ringX, y: cut.shankRing))
    shank.addQuadCurve(to: CGPoint(x: 0, y: cut.shankWaist),
                       control: CGPoint(x: cut.ringX * 0.45, y: cut.shankWaist))
    shank.addQuadCurve(to: CGPoint(x: cut.jawX, y: cut.shankJaw),
                       control: CGPoint(x: cut.jawX * 0.45, y: cut.shankWaist))
    shank.addLine(to: CGPoint(x: cut.jawX, y: -cut.shankJaw))
    shank.addQuadCurve(to: CGPoint(x: 0, y: -cut.shankWaist),
                       control: CGPoint(x: cut.jawX * 0.45, y: -cut.shankWaist))
    shank.addQuadCurve(to: CGPoint(x: cut.ringX, y: -cut.shankRing),
                       control: CGPoint(x: cut.ringX * 0.45, y: -cut.shankWaist))
    shank.closeSubpath()

    func disc(_ x: CGFloat, _ radius: CGFloat) -> CGPath {
        CGPath(ellipseIn: circle(CGPoint(x: x, y: 0), radius), transform: nil)
    }
    var body: CGPath = shank
    body = body.union(disc(cut.ringX, cut.ringRadius))
    body = body.union(disc(cut.jawX, cut.jawRadius))
    body = eroded(dilated(body, by: cut.neck), by: cut.neck)

    // The jaw opens 15° off the handle's line, as on a real open-end spanner. Its flat bottom
    // sits a little behind the head's centre, with rounded corners.
    let gap = cut.jawGap
    var jaw = CGAffineTransform(translationX: cut.jawX, y: 0).rotated(by: 15 * .pi / 180)
    let slot = CGPath(roundedRect: CGRect(x: -0.32 * gap, y: -gap / 2, width: 2 * cut.jawRadius,
                                          height: gap),
                      cornerWidth: 0.2 * gap, cornerHeight: 0.2 * gap, transform: &jaw)
    body = body.subtracting(slot)
    // The tips are cut square across the jaw, not left as points where the circle meets it.
    let front = CGPath(rect: CGRect(x: 0.86 * cut.jawRadius, y: -2 * cut.jawRadius,
                                    width: 2 * cut.jawRadius, height: 4 * cut.jawRadius),
                       transform: &jaw)
    body = body.subtracting(front)

    // A round bore: a 12-point one glitters like a gear at icon sizes once its facets catch the
    // light one by one.
    body = body.subtracting(disc(cut.ringX, cut.boreRadius))
    body = dilated(eroded(body, by: cut.tip), by: cut.tip)

    var place = CGAffineTransform(translationX: 512, y: 512).rotated(by: .pi / 4)
    return body.copy(using: &place)!
}

func circle(_ center: CGPoint, _ radius: CGFloat) -> CGRect {
    CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)
}

/// The field, its bloom, and the spanner's shadows. `scale` is device pixels per design unit:
/// Core Graphics applies shadow offsets and blurs in device pixels, ignoring the CTM, so they are
/// scaled by hand to look the same at every size.
func drawBackdrop(_ ctx: CGContext, outline: CGPath, small: Bool, scale: CGFloat) {
    let field = CGGradient(colorsSpace: srgb, colors: [color(Palette.backgroundLight),
                                                       color(Palette.backgroundDark)] as CFArray,
                           locations: [0, 1])!
    // The small cut sits on the darker end of the field, without the bloom: at 16 px the metal
    // has only its contrast with the field to read by.
    ctx.drawLinearGradient(field, start: small ? CGPoint(x: -500, y: 1500) : CGPoint(x: 120, y: 980),
                           end: CGPoint(x: 900, y: 40),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    if !small {
        let bloom = CGGradient(colorsSpace: srgb, colors: [color(Palette.bloom, 0.45),
                                                           color(Palette.bloom, 0)] as CFArray,
                               locations: [0, 1])!
        let middle = CGPoint(x: 500, y: 530)
        ctx.drawRadialGradient(bloom, startCenter: middle, startRadius: 0, endCenter: middle,
                               endRadius: 520, options: [])
    }

    // A wide soft shadow and a tight contact one, both down and to the right of the light. The
    // outline is drawn far off the canvas so that only its shadows land on it.
    let away: CGFloat = 4096
    for (offset, blur, alpha) in [(CGSize(width: 26, height: -34), CGFloat(70), CGFloat(0.55)),
                                  (CGSize(width: 7, height: -10), CGFloat(16), CGFloat(0.5))] {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: (offset.width - away) * scale,
                                     height: offset.height * scale),
                      blur: blur * scale, color: color(Palette.shadow, alpha))
        ctx.translateBy(x: away, y: 0)
        ctx.addPath(outline)
        ctx.setFillColor(color(Palette.shadow))
        ctx.fillPath()
        ctx.restoreGState()
    }
}

/// The distance in pixels from every pixel inside the shape to the nearest pixel outside it, exact
/// (Felzenszwalb and Huttenlocher's lower envelope of parabolas, by columns and then by rows).
func distanceInside(_ inside: [Bool], size n: Int) -> [Float] {
    var grid = inside.map { $0 ? 1e12 : 0.0 }
    var f = [Double](repeating: 0, count: n), d = f, z = [Double](repeating: 0, count: n + 1)
    var v = [Int](repeating: 0, count: n)
    func envelope() {
        var k = 0
        v[0] = 0; z[0] = -.infinity; z[1] = .infinity
        for q in 1..<n {
            var s: Double
            while true {
                let p = v[k]
                s = ((f[q] + Double(q * q)) - (f[p] + Double(p * p))) / Double(2 * (q - p))
                if s <= z[k] { k -= 1 } else { break }
            }
            k += 1; v[k] = q; z[k] = s; z[k + 1] = .infinity
        }
        k = 0
        for q in 0..<n {
            while z[k + 1] < Double(q) { k += 1 }
            d[q] = Double((q - v[k]) * (q - v[k])) + f[v[k]]
        }
    }
    for x in 0..<n {
        for y in 0..<n { f[y] = grid[y * n + x] }
        envelope()
        for y in 0..<n { grid[y * n + x] = d[y] }
    }
    for y in 0..<n {
        for x in 0..<n { f[x] = grid[y * n + x] }
        envelope()
        for x in 0..<n { grid[y * n + x] = d[x] }
    }
    return grid.map { Float($0.squareRoot()) }
}

/// Three passes of a running box blur of radius `r` px, close to a Gaussian.
func blur(_ values: inout [Float], size n: Int, radius r: Int) {
    guard r > 0 else { return }
    var line = [Float](repeating: 0, count: n)
    let width = Float(2 * r + 1)
    for _ in 0..<3 {
        for horizontal in [true, false] {
            for a in 0..<n {
                func at(_ b: Int) -> Int { horizontal ? a * n + b : b * n + a }
                var sum: Float = 0
                for b in -r...r { sum += values[at(min(max(b, 0), n - 1))] }
                for b in 0..<n {
                    line[b] = sum / width
                    sum += values[at(min(b + r + 1, n - 1))] - values[at(max(b - r, 0))]
                }
                for b in 0..<n { values[at(b)] = line[b] }
            }
        }
    }
}

/// The environment's colour at height `t`, interpolated between Palette.environment's stops.
func environment(_ t: Float) -> SIMD3<Float> {
    let stops = Palette.environment
    if t <= stops[0].height { return components(stops[0].hex) }
    for (a, b) in zip(stops, stops.dropFirst()) where t <= b.height {
        let f = (t - a.height) / (b.height - a.height)
        return components(a.hex) * (1 - f) + components(b.hex) * f
    }
    return components(stops[stops.count - 1].hex)
}

/// Shades the spanner into `ctx`'s pixels (a `size`-pixel square, `scale` pixels per design
/// unit) over what is already there.
///
/// Height rises from 0 at the edge up a 45° chamfer to the flat face, slightly blurred so the
/// chamfer's creases are rounded rather than stepped; the normal it gives is reflected about a
/// viewer looking straight on. Where the reflection points up into the studio (towards the top
/// left, where the light is) the metal shows sky, where it points down it shows ground, so edges
/// facing the light are bright and edges facing away are dark, inside the jaw and the bore too.
/// The flat face would reflect one colour, so its height in the studio also sweeps with position
/// up the icon: that lays the horizon and the softbox across the metal as bands, as a camera above
/// a polished tool sees them.
func shadeMetal(_ ctx: CGContext, outline: CGPath, cut: Cut, size n: Int, scale: CGFloat) throws {
    guard let mask = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n,
                               space: CGColorSpaceCreateDeviceGray(),
                               bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
        throw failure("no \(n) px mask context")
    }
    mask.scaleBy(x: scale, y: scale)
    mask.addPath(outline)
    mask.setFillColor(CGColor(gray: 1, alpha: 1))
    mask.fillPath()
    let coverage = mask.data!.bindMemory(to: UInt8.self, capacity: n * n)

    // Height in design units, from each pixel's distance in from the edge.
    let px = Float(scale), bevel = Float(cut.bevel)
    let distance = distanceInside((0..<n * n).map { coverage[$0] >= 128 }, size: n)
    var height = distance.map { min($0 / px, bevel) }
    blur(&height, size: n, radius: Int((Float(cut.bevel) * 0.12 * px).rounded()))

    let light = normalize(SIMD3<Float>(-0.55, 0.6, 0.58))
    let halfway = normalize(light + SIMD3(0, 0, 1))
    let up = normalize(SIMD2<Float>(-0.35, 1))
    let across = normalize(SIMD2<Float>(-0.2, 1))
    let rimFacing = normalize(SIMD2<Float>(0.7, -1))
    let specular = components(Palette.specular), rim = components(Palette.rim)

    let row = ctx.bytesPerRow
    let pixels = ctx.data!.bindMemory(to: UInt8.self, capacity: row * n)
    for y in 0..<n {
        for x in 0..<n {
            let i = y * n + x
            let alpha = Float(coverage[i]) / 255
            if alpha == 0 { continue }
            // Rows run down the bitmap; the design space runs up.
            let l = height[y * n + max(x - 1, 0)], r = height[y * n + min(x + 1, n - 1)]
            let a = height[max(y - 1, 0) * n + x], b = height[min(y + 1, n - 1) * n + x]
            let normal = normalize(SIMD3((l - r) * px / 2, (b - a) * px / 2, 1))
            let reflected = 2 * normal.z * SIMD2(normal.x, normal.y)
            let position = SIMD2(Float(x) + 0.5, Float(n - y) - 0.5) / px - 512
            let t = 1.3 * dot(reflected, up) + cut.sweep * dot(position, across) / 512 + cut.lift
            var c = environment(t)
            c += specular * pow(max(dot(normal, halfway), 0), 90) * 1.1
            let facing = max(dot(SIMD2(normal.x, normal.y), rimFacing), 0)
            c += rim * Palette.rimStrength * facing * facing
            let o = y * row + x * 4
            for channel in 0..<3 {
                let value = min(max(c[channel], 0), 1) * 255
                let under = Float(pixels[o + channel])
                pixels[o + channel] = UInt8((value * alpha + under * (1 - alpha)).rounded())
            }
        }
    }
}

/// A four-point glint where the light catches the jaw's lit edge: the spark that says shiny. It
/// sits on the head's rim round towards the handle from the upper tine, where its rays cross open
/// field rather than the metal.
func drawGlint(_ ctx: CGContext, cut: Cut) {
    let angle = CGFloat.pi / 4 + 1.9
    let rim = cut.jawRadius - cut.bevel * 0.5
    let spot = CGPoint(x: 512 + cut.jawX * cos(.pi / 4) + rim * cos(angle),
                       y: 512 + cut.jawX * sin(.pi / 4) + rim * sin(angle))
    let glow = CGGradient(colorsSpace: srgb,
                          colors: [color(Palette.glint, 0.75), color(Palette.glint, 0)] as CFArray,
                          locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: spot, startRadius: 0, endCenter: spot, endRadius: 46,
                           options: [])
    let ray = CGMutablePath()
    for (length, width, turn) in [(CGFloat(110), CGFloat(9), CGFloat(0)), (80, 7, .pi / 2)] {
        for sign in [CGFloat(1), -1] {
            let along = CGPoint(x: cos(turn) * sign, y: sin(turn) * sign)
            let across = CGPoint(x: -along.y, y: along.x)
            ray.move(to: CGPoint(x: spot.x + across.x * width, y: spot.y + across.y * width))
            // Each ray pinches in near the centre and runs out to a fine point.
            let pinch = CGPoint(x: spot.x + along.x * length * 0.12,
                                y: spot.y + along.y * length * 0.12)
            ray.addQuadCurve(to: CGPoint(x: spot.x + along.x * length, y: spot.y + along.y * length),
                             control: pinch)
            ray.addQuadCurve(to: CGPoint(x: spot.x - across.x * width, y: spot.y - across.y * width),
                             control: pinch)
            ray.closeSubpath()
        }
    }
    ctx.addPath(ray)
    ctx.setFillColor(color(Palette.glint))
    ctx.fillPath()
}

/// Renders the icon at `pixels` square: drawn at a multiple of that and box-filtered down, so the
/// shading's fine edges come out smooth.
func render(pixels: Int) throws -> CGImage {
    let small = pixels <= 32
    let cut = small ? Cut.small : Cut.full
    let factor = max(2, 512 / pixels), n = pixels * factor
    guard let ctx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                              space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          let out = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                              bytesPerRow: pixels * 4, space: srgb,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw failure("no \(pixels) px bitmap context")
    }
    let scale = CGFloat(n) / 1024
    let outline = spanner(cut)
    ctx.saveGState()
    ctx.scaleBy(x: scale, y: scale)
    drawBackdrop(ctx, outline: outline, small: small, scale: scale)
    ctx.restoreGState()
    try shadeMetal(ctx, outline: outline, cut: cut, size: n, scale: scale)
    if !small {
        ctx.saveGState()
        ctx.scaleBy(x: scale, y: scale)
        drawGlint(ctx, cut: cut)
        ctx.restoreGState()
    }

    // Average each factor × factor block.
    let big = ctx.data!.bindMemory(to: UInt8.self, capacity: n * n * 4)
    let averaged = out.data!.bindMemory(to: UInt8.self, capacity: pixels * pixels * 4)
    let area = factor * factor
    for y in 0..<pixels {
        for x in 0..<pixels {
            for channel in 0..<4 {
                var sum = 0
                for dy in 0..<factor {
                    let base = ((y * factor + dy) * n + x * factor) * 4 + channel
                    for dx in 0..<factor { sum += Int(big[base + dx * 4]) }
                }
                averaged[(y * pixels + x) * 4 + channel] = UInt8((sum + area / 2) / area)
            }
        }
    }
    guard let image = out.makeImage() else { throw failure("no \(pixels) px image") }
    return image
}

struct Failure: Error, CustomStringConvertible {
    let description: String
}

func failure(_ message: String) -> Failure { Failure(description: message) }

/// `image` as premultiplied sRGB RGBA bytes, row by row from the top.
func rgba(_ image: CGImage) throws -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
        guard let ctx = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                  bitsPerComponent: 8, bytesPerRow: image.width * 4, space: srgb,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return true
    }
    guard drawn else { throw failure("no \(image.width) px bitmap context") }
    return bytes
}

func pngPayload(_ image: CGImage) throws -> Data {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
    else { throw failure("no PNG encoder") }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw failure("PNG encoding failed") }
    return data as Data
}

/// The icns run-length packing: a byte n below 0x80 copies the next n + 1 bytes, and n from 0x80
/// repeats the next byte n - 125 times (3 to 130).
func packBits(_ bytes: [UInt8]) -> [UInt8] {
    var packed: [UInt8] = []
    var literal: [UInt8] = []
    func flushLiteral() {
        var start = 0
        while start < literal.count {
            let count = min(128, literal.count - start)
            packed.append(UInt8(count - 1))
            packed.append(contentsOf: literal[start..<start + count])
            start += count
        }
        literal.removeAll()
    }
    var i = 0
    while i < bytes.count {
        var run = 1
        while i + run < bytes.count, run < 130, bytes[i + run] == bytes[i] { run += 1 }
        if run >= 3 {
            flushLiteral()
            packed.append(UInt8(run + 125))
            packed.append(bytes[i])
            i += run
        } else {
            literal.append(bytes[i])
            i += 1
        }
    }
    flushLiteral()
    return packed
}

/// An ic04/ic05 image: "ARGB", then the alpha, red, green and blue planes (straight alpha), each
/// packed on its own, then the padding byte the header explains.
func argbPayload(_ image: CGImage) throws -> Data {
    let pixels = try rgba(image)
    var planes = [[UInt8]](repeating: [], count: 4)
    for i in stride(from: 0, to: pixels.count, by: 4) {
        let alpha = Int(pixels[i + 3])
        planes[0].append(UInt8(alpha))
        for channel in 0..<3 {
            let value = Int(pixels[i + channel])
            planes[channel + 1].append(alpha == 0 ? 0 : UInt8(min(255, (value * 255 + alpha / 2) / alpha)))
        }
    }
    var payload = Data("ARGB".utf8)
    for plane in planes { payload.append(contentsOf: packBits(plane)) }
    payload.append(0)
    return payload
}

func bigEndian32(_ value: Int) -> Data {
    withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) }
}

/// The ten images of a Mac app icon, 16-512 pt at 1× and 2×, as icns chunk type, pixel size, and
/// the name iconutil gives the image in an .iconset. Only the 16 and 32 px 1× ones are ARGB.
let slots: [(type: String, pixels: Int, name: String, argb: Bool)] = [
    ("ic04", 16, "icon_16x16", true), ("ic11", 32, "icon_16x16@2x", false),
    ("ic05", 32, "icon_32x32", true), ("ic12", 64, "icon_32x32@2x", false),
    ("ic07", 128, "icon_128x128", false), ("ic13", 256, "icon_128x128@2x", false),
    ("ic08", 256, "icon_256x256", false), ("ic14", 512, "icon_256x256@2x", false),
    ("ic09", 512, "icon_512x512", false), ("ic10", 1024, "icon_512x512@2x", false),
]

/// Reads `icns` back through iconutil into `iconset` and checks every image against what was
/// drawn. PNG and straight-alpha ARGB are lossless; the 2-level allowance only covers rounding
/// through premultiplied alpha on partly transparent pixels.
func verify(_ icns: URL, drawn: [CGImage], readingInto iconset: URL) throws {
    try? FileManager.default.removeItem(at: iconset)
    let iconutil = Process()
    iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    iconutil.arguments = ["-c", "iconset", icns.path, "-o", iconset.path]
    try iconutil.run()
    iconutil.waitUntilExit()
    guard iconutil.terminationStatus == 0 else { throw failure("iconutil could not read \(icns.path)") }
    for (slot, image) in zip(slots, drawn) {
        let url = iconset.appendingPathComponent(slot.name + ".png")
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let back = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw failure("iconutil read no \(slot.name) (\(slot.type)) back from \(icns.path)")
        }
        guard back.width == image.width, back.height == image.height else {
            throw failure("\(slot.name) (\(slot.type)) reads back \(back.width) px wide, not \(image.width)")
        }
        let want = try rgba(image), got = try rgba(back)
        for i in 0..<want.count where abs(Int(want[i]) - Int(got[i])) > 2 {
            let pixel = i / 4
            throw failure("\(slot.name) (\(slot.type)) reads back wrong at x \(pixel % image.width), "
                + "y \(pixel / image.width) from the top: channel \(i % 4) is \(got[i]), drawn \(want[i])")
        }
    }
}

let arguments = CommandLine.arguments
guard arguments.count == 3, arguments[1].hasSuffix(".icns") else {
    FileHandle.standardError.write(Data("usage: make-icon <out>.icns <work dir>\n".utf8))
    exit(2)
}
let output = URL(fileURLWithPath: arguments[1])
let work = URL(fileURLWithPath: arguments[2], isDirectory: true)
do {
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    let drawn = try slots.map { try render(pixels: $0.pixels) }
    var body = Data()
    for (slot, image) in zip(slots, drawn) {
        let payload = slot.argb ? try argbPayload(image) : try pngPayload(image)
        body += Data(slot.type.utf8) + bigEndian32(payload.count + 8) + payload
    }
    let icns = Data("icns".utf8) + bigEndian32(body.count + 8) + body
    let draft = work.appendingPathComponent("AppIcon.icns")
    try icns.write(to: draft)
    try verify(draft, drawn: drawn, readingInto: work.appendingPathComponent("AppIcon.iconset"))
    try icns.write(to: output, options: .atomic)
} catch {
    FileHandle.standardError.write(Data("make-icon: \(error)\n".utf8))
    exit(1)
}
