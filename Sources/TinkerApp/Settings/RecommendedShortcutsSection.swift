import SwiftUI
import TinkerCore

/// The "Recommended shortcuts" section of a toy's Settings page: what the preset would set, and
/// the "Use Recommended Shortcuts" button. A new toy declares its shortcuts with no key, so that
/// switching it on claims nothing; for a toy that is useless without keys (Window Layout,
/// Dictation, Clipboard History's picker) this is the one click that makes it usable. One view for
/// every toy, so the button looks and behaves the same on each page (`ShortcutPreset` does the
/// binding and the wording).
///
/// The button is disabled while every shortcut already has its recommended key. That is read from
/// the manager in `body`, and `ToyManager` is `@Observable`, so it follows a key recorded or
/// cleared in the Shortcuts section further down the same page, not only this button.
///
/// The manager is passed in, never kept by a toy: Settings pages are built with and without a
/// live instance (`ToyStoredSettingsProviding`), and a page must not keep a switched-off toy alive.
struct RecommendedShortcutsSection: View {
    let manager: ToyManager
    let preset: ShortcutPreset
    /// What the section says under the button until it has been used.
    let footer: String
    /// What the last click did. Cleared by nothing: the line stays as the record of it.
    @StateBox private var outcome: ShortcutPreset.Outcome?

    /// A preset longer than this lists its keys folded away, or the list would push the rest of
    /// the page off screen (Window Layout sets nineteen).
    private static let foldedAbove = 4

    var body: some View {
        Section {
            if preset.entries.count > Self.foldedAbove {
                DisclosureGroup("What it sets") { rows }
            } else {
                rows
            }
            HStack {
                Spacer()
                Button("Use Recommended Shortcuts") { outcome = preset.apply(to: manager) }
                    .disabled(preset.isApplied(in: manager))
            }
        } header: {
            Text(preset.entries.count == 1 ? "Recommended shortcut" : "Recommended shortcuts")
        } footer: {
            if let outcome {
                let text = preset.report(outcome, in: manager, label: \.label)
                if outcome.hasConflicts { WarningLabel(text) } else { Text(text) }
            } else {
                Text(footer)
            }
        }
    }

    private var rows: some View {
        ForEach(preset.entries, id: \.shortcutId) { entry in
            LabeledContent(title(of: entry)) {
                Text(entry.key.label).foregroundStyle(.secondary)
            }
        }
    }

    private func title(of entry: ShortcutPreset.Entry) -> String {
        manager.shortcutSpec(ShortcutRef(toyId: preset.toyId, shortcutId: entry.shortcutId))?.title ?? entry.shortcutId
    }
}
