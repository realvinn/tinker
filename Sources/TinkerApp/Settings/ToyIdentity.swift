import AppKit
import SwiftUI
import TinkerCore

/// A toy's identity tile, System Settings-sidebar style: a small rounded-rect colour fill with a
/// white SF Symbol on it, the filled variant of the toy's own symbol where SF Symbols has one
/// (checked at runtime — `NSImage(systemSymbolName:)` returns nil for a name the catalogue doesn't
/// have, e.g. "cursorarrow.click.fill"). One size in the sidebar (`SettingsRootView`), a larger one
/// in a toy's page header (`ToyPaneHeader`), so both read as the same toy. A plain fill (a subtle
/// vertical gradient is fine) — never glass: the sidebar and this window's toolbar are glass
/// already, and Glass.swift says nothing goes on top of that.
struct ToyIdentityTile: View {
    let id: String
    let symbol: String
    var size: CGFloat = 20

    var body: some View {
        let color = ToyIdentityColor.color(for: id)
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(LinearGradient(colors: [color.opacity(0.85), color], startPoint: .top, endPoint: .bottom))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: Self.preferredSymbol(symbol))
                    .font(.system(size: size * 0.55, weight: .medium))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
    }

    private static func preferredSymbol(_ symbol: String) -> String {
        if symbol.hasSuffix(".fill") { return symbol }
        let filled = symbol + ".fill"
        return NSImage(systemSymbolName: filled, accessibilityDescription: nil) != nil ? filled : symbol
    }
}

/// The tile colour for a toy id (`ToyIdentityPalette`, in TinkerCore, holds the values and the rules).
enum ToyIdentityColor {
    static func color(for id: String) -> Color {
        let rgb = ToyIdentityPalette.rgb(forToyID: id)
        return Color(red: Double(rgb.red) / 255, green: Double(rgb.green) / 255, blue: Double(rgb.blue) / 255)
    }
}
