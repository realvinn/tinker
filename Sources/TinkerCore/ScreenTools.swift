import Foundation

/// Screen Tools' settings: the OCR server "Copy Text from Screen" reads through, whether it keeps
/// its line breaks, whether "Scan QR Code" opens a web address it finds, and what format "Pick
/// Colour" copies in. All three commands are one-shot — there is no running state, only these
/// choices — so they are kept on disk (`ScreenToolsSettingsStore`) and stay editable while the toy
/// is off.
public struct ScreenToolsSettings: Equatable, Sendable {
    public var colourFormat: ScreenToolsColourFormat
    public var keepLineBreaks: Bool
    public var openLinksFromQR: Bool
    /// Where "Copy Text from Screen" sends the selection to be read (`http://host:8000`,
    /// `https://host`). Empty until it is set in Settings: it is the user's own server, and Tinker
    /// ships with none. See `OCRServerAddress`.
    public var ocrServerAddress: String

    public init(colourFormat: ScreenToolsColourFormat = .hex, keepLineBreaks: Bool = true,
                openLinksFromQR: Bool = false, ocrServerAddress: String = "") {
        self.colourFormat = colourFormat
        self.keepLineBreaks = keepLineBreaks
        self.openLinksFromQR = openLinksFromQR
        self.ocrServerAddress = ocrServerAddress
    }
}

/// The format "Pick Colour" copies in, converted to sRGB first.
public enum ScreenToolsColourFormat: String, CaseIterable, Sendable {
    case hex, rgb, hsl, swiftUI

    /// The Settings picker's label for it.
    public var title: String {
        switch self {
        case .hex: return "Hex"
        case .rgb: return "RGB"
        case .hsl: return "HSL"
        case .swiftUI: return "SwiftUI"
        }
    }
}

/// Persists `ScreenToolsSettings` through the `KeyValueStore` seam, under `screen-tools.*`. A
/// missing or unreadable value falls back to its default.
public final class ScreenToolsSettingsStore {
    private let store: KeyValueStore
    public init(store: KeyValueStore) { self.store = store }

    static let colourFormatKey = "screen-tools.colourFormat"
    static let keepLineBreaksKey = "screen-tools.keepLineBreaks"
    static let openLinksFromQRKey = "screen-tools.openLinksFromQR"
    static let ocrServerKey = "screen-tools.ocrServerAddress"

    public func load() -> ScreenToolsSettings {
        let defaults = ScreenToolsSettings()
        return ScreenToolsSettings(
            colourFormat: store.string(forKey: Self.colourFormatKey).flatMap(ScreenToolsColourFormat.init(rawValue:))
                ?? defaults.colourFormat,
            keepLineBreaks: store.bool(forKey: Self.keepLineBreaksKey) ?? defaults.keepLineBreaks,
            openLinksFromQR: store.bool(forKey: Self.openLinksFromQRKey) ?? defaults.openLinksFromQR,
            ocrServerAddress: store.string(forKey: Self.ocrServerKey) ?? defaults.ocrServerAddress)
    }

    public func save(_ settings: ScreenToolsSettings) {
        store.setString(settings.colourFormat.rawValue, forKey: Self.colourFormatKey)
        store.setBool(settings.keepLineBreaks, forKey: Self.keepLineBreaksKey)
        store.setBool(settings.openLinksFromQR, forKey: Self.openLinksFromQRKey)
        let address = settings.ocrServerAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        store.setString(address.isEmpty ? nil : address, forKey: Self.ocrServerKey)
    }
}

// MARK: - Copied text

/// Turns the text the OCR server read into the string to copy. UI-free and pure, so the joining
/// rules are unit-tested without a server or a screenshot.
public enum ScreenToolsText {
    /// The server's reply as it is copied. The server lays its text out itself (one line per line
    /// of a screenshot, blank-line paragraphs from a document model), so a blank line stays a
    /// paragraph break and each paragraph gets `joinedText`'s rules: a word broken across a line
    /// is mended, and `keepLineBreaks` decides between its own lines and one run. With it off the
    /// paragraphs run together too.
    public static func copiedText(from reply: String, keepLineBreaks: Bool) -> String {
        var paragraphs: [[String]] = [[]]
        for line in reply.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if paragraphs[paragraphs.count - 1].isEmpty == false { paragraphs.append([]) }
            } else {
                paragraphs[paragraphs.count - 1].append(line)
            }
        }
        return paragraphs
            .map { joinedText(lines: $0, keepLineBreaks: keepLineBreaks) }
            .filter { !$0.isEmpty }
            .joined(separator: keepLineBreaks ? "\n\n" : " ")
    }

    /// Each line is trimmed of leading/trailing whitespace, and blank lines are dropped. A
    /// line ending in a hyphen right after a letter is treated as a word broken across the line
    /// (`"exam-"` + `"ple"` → `"example"`); every other break becomes a newline (`keepLineBreaks`)
    /// or a space, so the rest reads as one paragraph. A trailing hyphen with nothing left to
    /// join keeps its hyphen: there is nothing to merge it into.
    public static func joinedText(lines: [String], keepLineBreaks: Bool) -> String {
        var merged: [String] = []
        var current: String?
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let joined = (current ?? "") + line
            if hyphenatesNextLine(joined) {
                current = String(joined.dropLast())
            } else {
                merged.append(joined)
                current = nil
            }
        }
        if let current { merged.append(current + "-") }
        return merged.joined(separator: keepLineBreaks ? "\n" : " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True when `line` ends in a hyphen right after a letter: `"exam-"`, not a dash after a
    /// digit, punctuation or space (a real dash, not a word broken by the line wrap).
    private static func hyphenatesNextLine(_ line: String) -> Bool {
        guard line.count > 1, line.hasSuffix("-") else { return false }
        return line[line.index(line.endIndex, offsetBy: -2)].isLetter
    }

    /// A short subtitle for the "Copied Text" HUD: the text's first line, clipped to `maxLength`
    /// characters with an ellipsis if it ran on (or had more lines after it).
    public static func preview(of text: String, maxLength: Int = 60) -> String {
        let firstLine = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map(String.init) ?? text
        let hasMore = firstLine.count > maxLength || firstLine.count < text.count
        guard hasMore else { return firstLine }
        return String(firstLine.prefix(maxLength)) + "…"
    }

    /// Words in `text`, for the "Copied Text" HUD subtitle. A run of non-whitespace counts as one
    /// word, so a hyphen already rejoined by `joinedText` doesn't split it.
    public static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }
}

// MARK: - QR payloads

/// What a scanned QR (or other 2D barcode) payload looks like, so Settings' "Open links from QR
/// codes" and the HUD subtitle can say something more useful than the raw string.
public enum QRPayloadKind: Equatable, Sendable {
    /// An http(s) address.
    case url(URL)
    /// A Wi-Fi network, from a `WIFI:` payload; the network name, when the payload carries one.
    case wifi(ssid: String?)
    case text
}

public enum QRPayloadClassifier {
    /// A Wi-Fi payload starts `WIFI:`, the format most QR generators use for one
    /// (`WIFI:T:WPA;S:name;P:password;;`). An http(s) address is a URL; anything else is plain text.
    public static func classify(_ payload: String) -> QRPayloadKind {
        if payload.hasPrefix("WIFI:") { return .wifi(ssid: wifiSSID(in: payload)) }
        if let url = URL(string: payload), let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https", url.host != nil {
            return .url(url)
        }
        return .text
    }

    /// The `S:` field of a `WIFI:` payload, unescaping the backslash-escaping the format uses for
    /// `\`, `;`, `,` and `:` inside a field's value. A hand-rolled scan rather than splitting on
    /// `;`, which an escaped `\;` inside a password or name would split wrongly.
    private static func wifiSSID(in payload: String) -> String? {
        var fields: [Character: String] = [:]
        var key: Character?
        var value = ""
        var inValue = false
        var escaped = false
        for char in payload.dropFirst("WIFI:".count) {
            if escaped {
                value.append(char)
                escaped = false
            } else if char == "\\" {
                escaped = true
            } else if char == ":", !inValue {
                inValue = true
            } else if char == ";" {
                if let key, inValue { fields[key] = value }
                key = nil; value = ""; inValue = false
            } else if inValue {
                value.append(char)
            } else {
                key = char
            }
        }
        return fields["S"]
    }
}

// MARK: - Picked colour

/// A sampled colour, each component 0...1. Convert to sRGB before making one: every format below
/// assumes it (`ColourFormatter`), matching the format Hex, RGB and CSS colours already use.
public struct RGBColour: Equatable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public init(red: Double, green: Double, blue: Double) {
        self.red = red; self.green = green; self.blue = blue
    }
}

/// Formats a sampled colour the way "Pick Colour" copies it. Pure and tested, so the exact
/// rounding (whole 0…255 components, HSL to the nearest percent and degree, SwiftUI's `Color`
/// literal to 3 decimal places) is pinned without a real sampler.
public enum ColourFormatter {
    public static func string(for colour: RGBColour, format: ScreenToolsColourFormat) -> String {
        switch format {
        case .hex:
            return String(format: "#%02X%02X%02X", component255(colour.red), component255(colour.green),
                          component255(colour.blue))
        case .rgb:
            return "rgb(\(component255(colour.red)), \(component255(colour.green)), \(component255(colour.blue)))"
        case .hsl:
            return hsl(colour)
        case .swiftUI:
            return "Color(red: \(threeDecimals(colour.red)), green: \(threeDecimals(colour.green)), "
                 + "blue: \(threeDecimals(colour.blue)))"
        }
    }

    private static func component255(_ value: Double) -> Int {
        Int((clamp01(value) * 255).rounded())
    }

    /// Rounded to the nearest 0.001 and handed to Swift's own `Double` description, which drops
    /// trailing zeros (`1.0`, not `1.000`) the way a hand-written `Color(...)` literal would.
    private static func threeDecimals(_ value: Double) -> String {
        "\((clamp01(value) * 1000).rounded() / 1000)"
    }

    private static func clamp01(_ value: Double) -> Double { min(max(value, 0), 1) }

    /// The standard RGB→HSL conversion (hue in degrees, saturation and lightness as percentages).
    private static func hsl(_ colour: RGBColour) -> String {
        let r = clamp01(colour.red), g = clamp01(colour.green), b = clamp01(colour.blue)
        let maxV = max(r, g, b), minV = min(r, g, b)
        let lightness = (maxV + minV) / 2
        let delta = maxV - minV
        let saturation = delta == 0 ? 0 : delta / (1 - abs(2 * lightness - 1))
        var hue = 0.0
        if delta != 0 {
            if maxV == r {
                hue = 60 * (((g - b) / delta).truncatingRemainder(dividingBy: 6))
            } else if maxV == g {
                hue = 60 * (((b - r) / delta) + 2)
            } else {
                hue = 60 * (((r - g) / delta) + 4)
            }
        }
        if hue < 0 { hue += 360 }
        return "hsl(\(Int(hue.rounded())), \(Int((saturation * 100).rounded()))%, \(Int((lightness * 100).rounded()))%)"
    }
}
