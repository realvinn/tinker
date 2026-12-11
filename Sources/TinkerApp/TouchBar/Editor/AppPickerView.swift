import AppKit
import SwiftUI

/// A searchable list of the Mac's applications: running apps float to the top with a green dot,
/// every installed app below, real Finder icons throughout. Pick one and `onPick` fires with it.
/// Presented from popovers in the app-swap editor and the open/toggle-app action editors.
struct AppPickerView: View {
    @ObservedObject private var catalog = AppCatalog.shared
    @StateBox private var query = ""
    let onPick: (AppInfo) -> Void

    private var filtered: [AppInfo] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return catalog.apps }
        return catalog.apps.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Search apps", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding(8)

            Divider()

            if catalog.loading && catalog.apps.isEmpty {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filtered.isEmpty {
                Text("No apps match “\(query)”")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filtered) { app in
                            AppPickerRow(app: app) { onPick(app) }
                        }
                    }
                }
            }
        }
        .frame(width: 320, height: 380)
        .onAppear { catalog.load() }
    }
}

private struct AppPickerRow: View {
    let app: AppInfo
    let pick: () -> Void
    @StateBox private var hovering = false

    var body: some View {
        Button(action: pick) {
            HStack(spacing: 8) {
                Image(nsImage: AppIconCache.icon(forPath: app.path))
                    .resizable()
                    .frame(width: 20, height: 20)
                Text(app.name).lineLimit(1)
                Spacer()
                if app.isRunning {
                    Circle().fill(.green).frame(width: 7, height: 7)
                    Text("running").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background { HoverHighlight(isOn: hovering) }
        .onHover { hovering = $0 }
    }
}
