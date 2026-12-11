import Foundation

/// A curated terminal colour scheme: a background/text pair as gamma-encoded sRGB components
/// (0…1). Kept AppKit-free (tuples, not NSColor) so it lives in TouchBarCore and is unit-tested
/// against `contrastRatio`; the app layer converts to NSColor for rendering + AppleScript apply.
public struct TerminalTheme: Equatable {
    public let name: String
    public let background: (r: Double, g: Double, b: Double)
    public let text: (r: Double, g: Double, b: Double)

    public init(name: String,
                background: (r: Double, g: Double, b: Double),
                text: (r: Double, g: Double, b: Double)) {
        self.name = name
        self.background = background
        self.text = text
    }

    public static func == (lhs: TerminalTheme, rhs: TerminalTheme) -> Bool {
        lhs.name == rhs.name && lhs.background == rhs.background && lhs.text == rhs.text
    }
}

public enum TerminalThemes {
    /// One row of well-known schemes, in display order. Each is a hardcoded sRGB pair at full
    /// vibrancy, matching the real Terminal themes rather than being constrained by a picker UI.
    /// Verified bg/text contrast ≥ 3:1 by TerminalThemesTests.
    public static let all: [TerminalTheme] = [
        TerminalTheme(name: "Classic",   background: (0.000, 0.000, 0.000), text: (0.200, 1.000, 0.000)),
        TerminalTheme(name: "Sol Dark",  background: (0.000, 0.169, 0.212), text: (0.514, 0.580, 0.588)),
        TerminalTheme(name: "Sol Light", background: (0.992, 0.965, 0.890), text: (0.396, 0.482, 0.514)),
        TerminalTheme(name: "Dracula",   background: (0.157, 0.165, 0.212), text: (0.973, 0.973, 0.949)),
        TerminalTheme(name: "Nord",      background: (0.180, 0.204, 0.251), text: (0.847, 0.871, 0.914)),
        TerminalTheme(name: "Gruvbox",   background: (0.157, 0.157, 0.157), text: (0.922, 0.859, 0.698)),
        TerminalTheme(name: "Monokai",   background: (0.153, 0.157, 0.133), text: (0.973, 0.973, 0.949)),
        TerminalTheme(name: "Tokyo",     background: (0.102, 0.106, 0.149), text: (0.663, 0.694, 0.839)),
        TerminalTheme(name: "One Dark",  background: (0.157, 0.173, 0.204), text: (0.671, 0.698, 0.749)),
        TerminalTheme(name: "Cobalt2",   background: (0.098, 0.208, 0.286), text: (1.000, 1.000, 1.000)),
        TerminalTheme(name: "Catppuccin", background: (0.118, 0.118, 0.180), text: (0.804, 0.839, 0.957)),
        TerminalTheme(name: "Rosé Pine", background: (0.098, 0.090, 0.141), text: (0.878, 0.871, 0.957)),
        TerminalTheme(name: "Kanagawa",  background: (0.122, 0.122, 0.157), text: (0.863, 0.843, 0.729)),
        TerminalTheme(name: "Night Owl", background: (0.004, 0.086, 0.153), text: (0.839, 0.871, 0.922)),
        // The set was nine-tenths dark; these two are the light end, so a bright room has something
        // to pick that isn't Sol Light.
        TerminalTheme(name: "Gruvbox Lt", background: (0.984, 0.945, 0.780), text: (0.235, 0.220, 0.212)),
        TerminalTheme(name: "Paper",     background: (0.933, 0.933, 0.933), text: (0.267, 0.267, 0.267)),
    ]
}
