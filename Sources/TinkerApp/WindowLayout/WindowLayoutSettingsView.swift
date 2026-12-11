import SwiftUI
import TinkerCore

/// Window Layout's Settings sections: what it does and how it differs from macOS's own tiling,
/// the spacing and feedback choices, and the recommended shortcuts
/// (`RecommendedShortcutsSection`). The page's own Shortcuts section (one recorder per layout, all
/// unbound until picked) comes from `ToySettingsPane` below it. The choices live on disk and
/// every edit is saved at once, so this is the same view whether the toy is on or off.
struct WindowLayoutSettingsView: View {
    let store: WindowLayoutSettingsStore
    @StateBox private var settings: WindowLayoutSettings

    init(store: WindowLayoutSettingsStore) {
        self.store = store
        _settings = StateBox(initialValue: store.load())
    }

    /// The groups, in menu order, as Quick Actions lists its own actions.
    private static let groups: [(symbol: String, group: WindowLayoutAction.Group, detail: String)] = [
        ("rectangle.lefthalf.inset.filled", .halves,
         "Left, right, top and bottom. Press the same one again to cycle half, third, two-thirds on that side."),
        ("rectangle.inset.topleft.filled", .quarters, "The four corners."),
        ("rectangle.split.3x1", .thirds, "Left, centre and right thirds, and the left or right two-thirds."),
        ("arrow.up.left.and.arrow.down.right", .size,
         "Maximise, almost maximise with a margin, centre at its size, and restore the size and place it had before Tinker first moved it."),
        ("display.2", .displays,
         "Move to the next or previous display, keeping the window's relative size and place."),
    ]

    var body: some View {
        Section {
            Text("Arranges the focused window from the keyboard: a few more layouts than macOS's own tiling (thirds, two-thirds, almost maximise, centre, restore), repeat-press cycling, and a move to the next display that keeps the window's proportions. Each layout has its own shortcut below, and they are in the Tinker menu under Arrange Window.")
                .foregroundStyle(.secondary)
        } header: {
            Text("Arranging windows")
        }

        Section {
            ForEach(Self.groups, id: \.group) { entry in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: entry.symbol)
                        .font(.system(size: 16))
                        .foregroundStyle(.tint)
                        .frame(width: 20)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.group.title)
                        Text(entry.detail)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
                .padding(.vertical, 2)
            }
        } header: {
            Text("Layouts")
        }

        Section {
            LabeledContent("Gap") {
                HStack {
                    Slider(value: Binding(get: { Double(settings.gap) },
                                          set: { settings.gap = Int($0.rounded()); save() }),
                           in: 0...Double(WindowGeometry.maxGap), step: 1)
                        .frame(width: 160)
                        .accessibilityLabel("Gap between windows and screen edges")
                        .accessibilityValue("\(settings.gap) points")
                    Text("\(settings.gap) pt")
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
            }
            LabeledContent("Almost maximise margin") {
                HStack {
                    Slider(value: Binding(get: { Double(settings.almostMaximiseInset) },
                                          set: { settings.almostMaximiseInset = Int($0.rounded()); save() }),
                           in: 0...48, step: 2)
                        .frame(width: 160)
                        .accessibilityLabel("Margin left by almost maximise")
                        .accessibilityValue("\(settings.almostMaximiseInset) points")
                    Text("\(settings.almostMaximiseInset) pt")
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
            }
            Toggle("Name the layout on screen", isOn: $settings.showsFeedback)
                .onChange(of: settings.showsFeedback) { save() }
        } header: {
            Text("Spacing and feedback")
        } footer: {
            Text("The gap is left between a window and the screen's edges, and between two windows tiled side by side. A problem, such as a full-screen window, is always shown, whatever the last switch says.")
        }

        if let manager = ActionDispatcher.toyManager {
            RecommendedShortcutsSection(
                manager: manager,
                preset: ShortcutPreset(toyId: WindowLayoutToy.descriptor.id, entries: WindowLayoutPreset.recommended),
                footer: "Binds every layout at once, replacing the keys chosen for them below. A key another Tinker shortcut already has is left alone and listed. None of these use ⌘, so macOS's own fn-⌃ tiling keys and your apps' menu shortcuts are untouched.")
        }

        Section {
            Text("Windows in macOS's native full screen are left alone, since the system owns their frame; Tinker says so. A window that will not shrink as far as a layout asks, a minimum size or a fixed one, is kept on screen next to the edge it was tiled to.")
                .foregroundStyle(.secondary)
            Text("There are no drag-to-edge snap zones, deliberately. macOS already snaps windows you drag, and watching the mouse for it would cost this toy something while you are doing nothing, which it promises not to.")
                .foregroundStyle(.secondary)
        } header: {
            Text("Good to know")
        }
    }

    private func save() { store.save(settings) }
}
