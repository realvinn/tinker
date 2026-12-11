import SwiftUI

/// A warning line in Settings, the Touch Bar editor and the mixer: the orange triangle carries the warning and the text
/// keeps the surrounding label colour. Orange caption text is about 2.3:1 on the light form, too
/// faint for the one line that says what is wrong.
struct WarningLabel: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .vibrancyProof()
                .accessibilityHidden(true)
        }
    }

    /// A longer form for a banner that needs a title, an explanation and a trailing action: the
    /// mixer's "System Audio Recording is off" notice. Same icon, same colour, same first-baseline
    /// layout as the plain label; just more of it.
    struct Detailed: View {
        let title: String
        let detail: String
        let buttonTitle: String
        let action: () -> Void

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .vibrancyProof()
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.callout.weight(.semibold))
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(buttonTitle, action: action)
                        .controlSize(.small)
                }
            }
        }
    }
}

extension View {
    /// Keeps a colour true against a vibrant backdrop — a system glass surface (a popover's own
    /// glass), or an explicit `.glassEffect` (the Tinker panel, `GlassHUD`) — where plain
    /// `Color.orange` shifts to a pale
    /// yellow in dark mode (measured on the boost bar: RGB 255,232,128 there vs RGB 201,99,12 in
    /// light, on the very same fill). The backdrop re-maps colour drawn straight onto it, at the
    /// compositor, not in SwiftUI's own tree: `.compositingGroup()` alone still measured
    /// 255,232,128 (tried first, cheaper, didn't work). `.drawingGroup()` rasterises the coloured
    /// content to its own Metal-backed layer before it ever reaches the backdrop, which does keep
    /// the hue (measured 240,151,72 — a true orange, just the dark scheme's own lighter cast).
    /// Apply right after the colour (`.fill(.orange)`, `.foregroundStyle(.orange)`) for a single
    /// leaf. When a fill sits stacked under another view that is itself vibrant (`Color.primary`
    /// drawn over an orange boost fill, say), rasterizing only the orange one leaves the other
    /// sampling the orange's own rendered pixels as its backdrop instead of the capsule's real
    /// one — wrap the whole group (`ZStack { … }.vibrancyProof()`) so nothing in it is left for
    /// the glass to re-map against anything but the true backdrop.
    func vibrancyProof() -> some View { drawingGroup() }
}
