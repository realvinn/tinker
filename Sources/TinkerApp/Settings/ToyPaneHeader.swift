import SwiftUI
import TinkerCore

/// The first section of a toy's settings `Form`, the way a System Settings pane opens: its
/// symbol, name and one-line summary beside the toy's switch, then what it costs at rest (the
/// explanation only: the cost's own label, "idle" or "periodic", is for logs and tests) and which
/// permissions it needs. Everything comes from the descriptor, so the card is the same whether or
/// not the toy exists. It is the only place a toy's permissions are listed: a toy's own sections
/// don't repeat them. `ToySettingsPane` builds the pane as `Form { ToyPaneHeader(…); sections }`
/// with `.formStyle(.grouped)`: the grouped form insets itself, so the Settings window adds no
/// padding. The identity tile (`ToyIdentityTile`) is the same one the sidebar shows for this toy,
/// just larger, in place of the old bare, tinted glyph.
struct ToyPaneHeader: View {
    let descriptor: ToyDescriptor
    @Binding var isOn: Bool

    var body: some View {
        let metadata = descriptor.metadata
        Section {
            HStack(spacing: 12) {
                HStack(spacing: 12) {
                    ToyIdentityTile(id: descriptor.id, symbol: metadata.symbol, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(metadata.name).font(.headline)
                        Text(metadata.summary)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                // Name and summary read as one element; the switch stays its own control.
                .accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                Toggle(metadata.name, isOn: $isOn)
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            .padding(.vertical, 2)
        } footer: {
            VStack(alignment: .leading, spacing: 2) {
                Text(descriptor.restCost.explanation)
                if let note = descriptor.optInNote { Text(note) }
                if !descriptor.permissionRequirements.isEmpty {
                    Text("Needs \(descriptor.permissionRequirements.map(\.title).formatted(.list(type: .and))).")
                }
            }
        }
    }
}
