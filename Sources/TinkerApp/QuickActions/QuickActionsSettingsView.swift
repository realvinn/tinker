import SwiftUI
import TinkerCore

/// Quick Actions' Settings section: what each action does, in the same order as its menu.
/// `ToySettingsPane` adds the header (name, cost, permissions) above this and the Shortcuts
/// section (one row per declared `ToyShortcutSpec`) below it.
struct QuickActionsSettingsView: View {
    var body: some View {
        Section {
            ForEach(QuickActionsAction.allCases, id: \.self) { action in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: action.symbol)
                        .font(.system(size: 16))
                        .foregroundStyle(.tint)
                        .frame(width: 20)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(action.menuTitle)
                        Text(action.settingsDescription)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
                .padding(.vertical, 2)
            }
        } header: {
            Text("Actions")
        } footer: {
            Text("Also in the Tinker menu, under Actions.")
        }
    }
}
