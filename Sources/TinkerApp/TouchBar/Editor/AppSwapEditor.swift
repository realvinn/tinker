import AppKit
import TouchBarCore
import SwiftUI

/// The app-launcher's app list, editable at last (this used to say "edit the config JSON").
/// Each row shows the app's real icon and name, with: Change… (app picker), an icon-override
/// menu (the app's own icon, or one of the bundled template icons), reorder arrows, and remove.
/// "+ Add app" appends via the same picker.
struct AppSwapEditor: View {
    let apps: [AppSwapEntry]
    let onChange: ([AppSwapEntry]) -> Void

    @StateBox private var pickerFor: Int?      // row index being changed via the app picker
    @StateBox private var addingApp = false

    var body: some View {
        if apps.isEmpty {
            Text("No apps yet — add the apps this button should launch.")
                .font(.caption).foregroundStyle(.secondary)
        }
        ForEach(apps.indices, id: \.self) { index in
            row(index)
        }
        Button {
            addingApp = true
        } label: {
            Label("Add app", systemImage: "plus")
        }
        .popover(isPresented: $addingApp) {
            AppPickerView { app in
                onChange(apps + [AppSwapEntry(target: app.target)])
                addingApp = false
            }
        }
        if apps.count > 1 {
            Text("Tap the button opens the current app · hold swaps to the next one in this list.")
                .font(.caption).foregroundStyle(.secondary)
        } else if apps.count == 1 {
            Text("Tap the button opens the app · add more apps to swap between them with a hold.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func row(_ index: Int) -> some View {
        let entry = apps[index]
        HStack(spacing: 8) {
            if let icon = AppTargetDisplay.icon(entry.target) {
                Image(nsImage: icon).resizable().frame(width: 20, height: 20)
            } else {
                Image(systemName: "questionmark.app").frame(width: 20, height: 20)
                    .foregroundStyle(.secondary)
            }
            Text(AppTargetDisplay.name(entry.target)).lineLimit(1)

            Spacer()

            Button("Change…") { pickerFor = index }
                .popover(isPresented: Binding(
                    get: { pickerFor == index },
                    set: { if !$0 { pickerFor = nil } }
                )) {
                    AppPickerView { app in
                        update(index) { $0 = AppSwapEntry(target: app.target, icon: $0.icon) }
                        pickerFor = nil
                    }
                }

            iconMenu(index, entry: entry)

            Button {
                guard index > 0 else { return }
                var next = apps; next.swapAt(index, index - 1); onChange(next)
            } label: { Image(systemName: "chevron.up") }
                .disabled(index == 0)
                .help("Move up")

            Button {
                guard index < apps.count - 1 else { return }
                var next = apps; next.swapAt(index, index + 1); onChange(next)
            } label: { Image(systemName: "chevron.down") }
                .disabled(index == apps.count - 1)
                .help("Move down")

            Button {
                var next = apps; next.remove(at: index); onChange(next)
            } label: { Image(systemName: "trash") }
                .help("Remove this app")
        }
        .buttonStyle(.borderless)
    }

    /// Bar-icon override: the app's own (colour) icon by default, or one of the bundled white
    /// template icons so the button matches the rest of the bar.
    private func iconMenu(_ index: Int, entry: AppSwapEntry) -> some View {
        Menu {
            Button("App icon (automatic)") {
                update(index) { $0 = AppSwapEntry(target: $0.target, icon: nil) }
            }
            Divider()
            ForEach(TemplateIcons.names, id: \.self) { name in
                Button {
                    update(index) { $0 = AppSwapEntry(target: $0.target, icon: name) }
                } label: {
                    if let image = IconLibrary.image(named: name) {
                        Label { Text(IconLibrary.displayName(for: name)) } icon: { Image(nsImage: image) }
                    } else {
                        Text(IconLibrary.displayName(for: name))
                    }
                }
            }
        } label: {
            Text(entry.icon.map(IconLibrary.displayName(for:)) ?? "App icon")
                .font(.caption)
        }
        .menuStyle(.borderlessButton)
        .frame(width: 96)
        .help("Which icon the bar shows for this app")
    }

    private func update(_ index: Int, _ transform: (inout AppSwapEntry) -> Void) {
        guard apps.indices.contains(index) else { return }
        var next = apps
        transform(&next[index])
        onChange(next)
    }
}
