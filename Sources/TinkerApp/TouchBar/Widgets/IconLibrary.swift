import AppKit
import CoreImage

/// Resolves icon names to images, cached by name. Two kinds of name:
///  • a lucide name (`"sun"`) → the bundled SVG, rendered as a tintable template image
///    (AppKit renders SVG natively on macOS 13+ via `_NSSVGImageRep`, no conversion).
///
/// The bundled set is deliberately NOT all one family. Everything generic (volume, battery,
/// clock, terminal, media transport, …) is lucide; the handful of brand marks — discord, claude,
/// openai, youtube, netflix, googlechrome — come from other sets because **lucide ships no brand
/// logos at all**, by design. Substituting generic lucide glyphs for them was considered and
/// rejected: Discord, Claude and ChatGPT are all chat/AI apps, so the honest lucide options
/// (message-circle, bot, sparkles) are three near-identical shapes that are hard to tell apart at
/// 24pt on a strip you only glance at. Brand recognition wins there. Don't "unify" these away.
///  • `"app:<bundleId or path>"` → the application's own icon, **desaturated to greyscale**, so a
///    shortcut button shows the real Discord/Claude/… silhouette (instantly recognisable) while the
///    bar keeps one monochrome visual language instead of a row of clashing brand colours.
enum IconLibrary {
    private static var cache: [String: NSImage] = [:]
    private static let lock = NSLock()

    static func image(named name: String) -> NSImage? {
        lock.lock()
        defer { lock.unlock() }

        if let cached = cache[name] { return cached }

        let image: NSImage?
        if name.hasPrefix("app:") {
            image = appIcon(String(name.dropFirst(4)))
        } else {
            image = lucide(name)
        }
        if let image { cache[name] = image }
        return image
    }

    private static func lucide(_ name: String) -> NSImage? {
        // Resources are copied into Contents/Resources/icons in the .app; when running the
        // bare binary (no bundle) there is nothing to load and callers fall back to text.
        guard
            let url = Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "icons")
                ?? Bundle.main.url(forResource: name, withExtension: "svg"),
            let image = NSImage(contentsOf: url)
        else { return nil }
        image.isTemplate = true               // tint to light/dark like a system symbol
        // Size to the same slot the image views are constrained to. This used to be a hard 18,
        // which silently shrank every glyph: the views are `ChipStyle.iconSize` (24) with
        // `.scaleProportionallyDown`, and that mode never scales UP — so an 18pt image just drew
        // at 18pt inside a 24pt box, measured on-device at 12–16.5pt of visible ink. Matching the
        // constant lets each glyph use its whole slot (and scales the stroke with it).
        // `fit` keeps the aspect ratio for any future non-square art; the bundled SVGs are 24×24.
        image.size = fit(image.size, height: ChipStyle.iconSize)
        return image
    }

    /// A human-readable label for an icon *name* (never for where it's stored) — shown in the
    /// Inspector's, the wizard's and the app-swap editor's icon menus, and wherever a preview tile
    /// captions its icon. An `"app:<bundleId or path>"` name becomes the app's own display name
    /// when it resolves on this Mac, else the raw id/path; a bundled template name has its
    /// hyphens turned into spaces and each word capitalised ("volume-2" → "Volume 2").
    static func displayName(for name: String) -> String {
        guard name.hasPrefix("app:") else {
            return name.split(separator: "-").map { $0.capitalized }.joined(separator: " ")
        }
        let idOrPath = String(name.dropFirst(4))
        let path = idOrPath.hasPrefix("/") ? idOrPath
                                            : NSWorkspace.shared.urlForApplication(withBundleIdentifier: idOrPath)?.path
        guard let path, FileManager.default.fileExists(atPath: path) else { return idOrPath }
        return FileManager.default.displayName(atPath: path)
    }

    /// Scale `size` to `height`, keeping its aspect ratio. Falls back to square if the image
    /// has no intrinsic size.
    private static func fit(_ size: NSSize, height: CGFloat) -> NSSize {
        guard size.width > 0, size.height > 0 else { return NSSize(width: height, height: height) }
        return NSSize(width: height * (size.width / size.height), height: height)
    }

    /// The app's real icon. `idOrPath` is a bundle id (`com.hnc.Discord`) or an app path.
    private static func appIcon(_ idOrPath: String) -> NSImage? {
        let path: String?
        if idOrPath.hasPrefix("/") {
            path = idOrPath
        } else {
            path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: idOrPath)?.path
        }
        guard let path, FileManager.default.fileExists(atPath: path) else { return nil }
        // `desaturated` draws into its own bitmap, so the workspace's shared cached icon is never
        // mutated here (no need to copy it first).
        let icon = NSWorkspace.shared.icon(forFile: path)
        // Same slot as the bundled glyphs (was a lone 22), so a real app icon and a lucide glyph
        // sitting next to each other on the bar are the same size.
        return desaturated(icon, side: ChipStyle.iconSize)
    }

    /// Draws `image` at Touch-Bar scale and strips its colour, keeping luminance detail.
    ///
    /// Deliberately NOT `isTemplate = true`: template rendering paints the alpha channel a single
    /// colour, and an app icon is a mostly-opaque square — it would come out as a featureless blob.
    /// Desaturating instead keeps the artwork's internal shading, so Discord still reads as Discord.
    /// A little brightness/contrast lift stops dark icons (Terminal's near-black square) from
    /// sinking into the bar. Callers cache the result, so the CoreImage pass runs once per icon.
    private static func desaturated(_ image: NSImage, side: CGFloat) -> NSImage? {
        let scale = 2                                   // the Touch Bar panel is 2x
        let pixels = Int(side) * scale
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        rep.size = NSSize(width: side, height: side)

        let full = NSRect(x: 0, y: 0, width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: full)
        // macOS app icons ship with a transparent margin baked into the artwork (~10% a side), so
        // drawing the whole canvas wastes a chunk of the button on empty space — measured, a 28pt
        // slot rendered only ~21pt of actual icon. Re-draw cropped to the opaque artwork so the
        // glyph fills its slot. The crop is squared off around its own centre first, so nothing is
        // stretched, and it is skipped entirely when the icon already fills its canvas.
        if let crop = opaqueSourceRect(of: rep, imageSize: image.size) {
            NSColor.clear.setFill()
            full.fill(using: .copy)
            image.draw(in: full, from: crop, operation: .sourceOver, fraction: 1)
        }
        NSGraphicsContext.restoreGraphicsState()

        guard
            let source = rep.cgImage,
            let filter = CIFilter(name: "CIColorControls")
        else { return nil }
        // How much to lift depends on the icon. Terminal's is a near-black square: desaturated and
        // left alone it vanished into the bar (measured: 3.5x4pt of visible ink, just the white
        // prompt). Discord's is mid-bright and needs almost nothing. So lift each icon by how far
        // its own mean luminance falls short of a target that reads clearly on the dark strip.
        let lift = max(0, min(0.45, targetLuminance - meanLuminance(of: rep)))
        filter.setValue(CIImage(cgImage: source), forKey: kCIInputImageKey)
        filter.setValue(0.0, forKey: kCIInputSaturationKey)   // full greyscale
        filter.setValue(lift, forKey: kCIInputBrightnessKey)
        filter.setValue(1.05, forKey: kCIInputContrastKey)
        guard
            let output = filter.outputImage,
            let result = ciContext.createCGImage(output, from: output.extent)
        else { return nil }
        return NSImage(cgImage: result, size: NSSize(width: side, height: side))
    }

    /// The rectangle of `image` (in its own coordinate space) holding the actual artwork, found by
    /// scanning `rep` — which already has the icon drawn across its full extent — for the bounding
    /// box of non-transparent pixels. Returns nil when the artwork already reaches the edges (so
    /// there is nothing to gain) or when the icon is empty.
    ///
    /// The box is squared around its centre before being returned, so re-drawing it into a square
    /// slot cannot stretch the artwork. `rep`'s rows run top-down while `NSImage` coordinates run
    /// bottom-up, hence the flip on the way out.
    private static func opaqueSourceRect(of rep: NSBitmapImageRep, imageSize: NSSize) -> NSRect? {
        guard let data = rep.bitmapData, rep.samplesPerPixel == 4 else { return nil }
        let spp = rep.samplesPerPixel
        let w = rep.pixelsWide, h = rep.pixelsHigh
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            let row = y * rep.bytesPerRow
            for x in 0..<w where data[row + x * spp + 3] > 12 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        // Already edge-to-edge (within a pixel) — cropping would achieve nothing.
        let margin = min(minX, minY, w - 1 - maxX, h - 1 - maxY)
        guard margin > 1 else { return nil }

        // Square the box around its centre, clamped to the canvas.
        let boxW = maxX - minX + 1, boxH = maxY - minY + 1
        let sideP = min(max(boxW, boxH), min(w, h))
        let cx = CGFloat(minX + maxX + 1) / 2, cy = CGFloat(minY + maxY + 1) / 2
        var x0 = cx - CGFloat(sideP) / 2, yTop = cy - CGFloat(sideP) / 2
        x0 = min(max(0, x0), CGFloat(w - sideP))
        yTop = min(max(0, yTop), CGFloat(h - sideP))

        // Pixels -> the image's own coordinate space, flipping y (bitmap top-down -> image bottom-up).
        let sx = imageSize.width / CGFloat(w), sy = imageSize.height / CGFloat(h)
        return NSRect(
            x: x0 * sx,
            y: (CGFloat(h) - yTop - CGFloat(sideP)) * sy,
            width: CGFloat(sideP) * sx,
            height: CGFloat(sideP) * sy
        )
    }

    /// Mean luminance an app icon is lifted toward, so every one reads clearly against the bar's
    /// black without washing out the brighter ones.
    private static let targetLuminance: CGFloat = 0.55

    /// Mean luminance (0…1) of the rep's reasonably-opaque pixels. Transparent margins are skipped
    /// so a small logo on a clear background isn't dragged toward black by its own padding.
    private static func meanLuminance(of rep: NSBitmapImageRep) -> CGFloat {
        guard let data = rep.bitmapData, rep.samplesPerPixel >= 3 else { return targetLuminance }
        let spp = rep.samplesPerPixel
        var total: CGFloat = 0
        var counted: CGFloat = 0
        for y in 0..<rep.pixelsHigh {
            let row = y * rep.bytesPerRow
            for x in 0..<rep.pixelsWide {
                let p = row + x * spp
                if spp > 3, data[p + 3] < 90 { continue }   // effectively transparent
                let r = CGFloat(data[p]) / 255
                let g = CGFloat(data[p + 1]) / 255
                let b = CGFloat(data[p + 2]) / 255
                total += 0.299 * r + 0.587 * g + 0.114 * b
                counted += 1
            }
        }
        return counted > 0 ? total / counted : targetLuminance
    }

    /// One shared context — building a `CIContext` per icon is expensive.
    private static let ciContext = CIContext(options: nil)
}
