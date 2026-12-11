import AppKit
import SwiftUI
import TinkerCore
import UniformTypeIdentifiers

/// Clipboard History's Settings sections: what macOS lets Tinker read (and what to switch on when
/// it doesn't), the list's size and what it remembers, privacy (disk, quitting, ignored apps) and
/// the recommended shortcut. Sections only; the pane adds the header and the Shortcuts section.
///
/// Every edit is saved at once. `model` is nil while the toy is off: the choices still edit, the
/// live parts (access, counts, Pause, Clear) don't show, and a running toy is told through the
/// manager so this view never holds the toy.
struct ClipboardSettingsView: View {
    let model: ClipboardHistoryModel?
    private let store = ClipboardSettingsStore(store: DefaultsStore())
    @StateBox private var settings: ClipboardSettings
    @Environment(\.appearsActive) private var appearsActive

    init(model: ClipboardHistoryModel?) {
        self.model = model
        _settings = StateBox(initialValue: ClipboardSettingsStore(store: DefaultsStore()).load())
    }

    var body: some View {
        if let model { accessSection(model) }
        historySection
        privacySection
        ignoredSection
        shortcutSection
    }

    // MARK: Access

    @ViewBuilder private func accessSection(_ model: ClipboardHistoryModel) -> some View {
        Section {
            LabeledContent("Reading what you copy", value: model.access.summary)
            if let explanation = model.access.explanation {
                WarningLabel(explanation)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    if model.access == .notAsked {
                        Button("Allow Access") { toy?.requestAccess() }
                    }
                    Button("Open System Settings") { PermissionsManager.openPasteboardSettings() }
                }
            }
        } header: {
            Text("Clipboard access")
        } footer: {
            Text("From macOS 15.4, macOS lets you decide whether an app may read what you copied in another app. Tinker records only while that is set to Allow, and never asks on every copy.")
        }
        // Back from System Settings with a new answer.
        .onChange(of: appearsActive) { _, active in if active { toy?.refreshAccess() } }
    }

    /// Looked up on use: a view holding the toy would keep it alive after it is switched off.
    private var toy: ClipboardHistoryToy? { ActionDispatcher.toyManager?.toy(ClipboardHistoryToy.self) }

    // MARK: History

    private var historySection: some View {
        Section {
            if let model {
                LabeledContent("Remembered", value: remembered(model))
                HStack {
                    Button(model.isPaused ? "Resume Recording" : "Pause Recording") { toy?.togglePaused() }
                    Spacer()
                    Button("Clear History…", role: .destructive) { toy?.confirmClear() }
                        .disabled(model.history.isEmpty)
                }
            }
            Stepper(value: binding(\.historyLimit), in: ClipboardHistory.limitRange, step: 10) {
                Text("Keep the last \(settings.historyLimit) items")
            }
            Toggle("Remember pictures", isOn: binding(\.rememberImages))
            Toggle("Remember files", isOn: binding(\.rememberFiles))
        } header: {
            Text("History")
        } footer: {
            Text("Pinned items don't count towards the limit and are never trimmed. Copying something again moves it to the top instead of adding it twice. Text is kept as plain text, plus its formatting when it is small. Pictures over 12 MB and text over 1 MB are skipped, and past about 32 MB of copied text the oldest unpinned items go first.")
        }
    }

    private func remembered(_ model: ClipboardHistoryModel) -> String {
        let count = model.history.count, pinned = model.history.pinnedCount
        let items = "\(count) item\(count == 1 ? "" : "s")"
        return pinned > 0 ? "\(items), \(pinned) pinned" : items
    }

    // MARK: Privacy

    private var privacySection: some View {
        Section {
            Toggle("Keep history after restart", isOn: binding(\.keepAfterRestart))
            Toggle("Clear history on quit", isOn: binding(\.clearOnQuit))
        } header: {
            Text("Privacy")
        } footer: {
            Text("Off by default: the list lives in memory and is gone when Tinker quits. Pictures are the exception, since they are too big to hold in memory: they are kept in a private folder, and deleted when Clipboard History is switched off or Tinker quits. With Keep history on, the list is saved in Application Support ▸ Tinker ▸ Clipboard (only you can read it). Clear history on quit wipes it at quit anyway, pinned items too, so only a crash leaves it behind. Items an app marks as concealed, transient or auto-generated, as password managers do, are never recorded.")
        }
    }

    // MARK: Ignored apps

    private var ignoredSection: some View {
        Section {
            ForEach(settings.ignoredApps, id: \.self) { id in
                IgnoredAppRow(bundleID: id) { commit { $0.ignoredApps.removeAll { $0 == id } } }
            }
            HStack {
                Button("Add App…") { addApp() }
                Spacer()
                Button("Reset to Defaults") { commit { $0.ignoredApps = ClipboardPrivacy.defaultIgnoredApps } }
                    .disabled(settings.ignoredApps == ClipboardPrivacy.defaultIgnoredApps)
            }
        } header: {
            Text("Ignored apps")
        } footer: {
            Text("Nothing copied while one of these is the app in front is recorded. That is a heuristic: macOS doesn't say which app wrote the clipboard, so a background app is blamed on whichever app is in front a moment later, and a copy made just after switching apps can be mislabelled. The list starts with common password managers.")
        }
    }

    private func addApp() {
        AppChooser.chooseApps(prompt: "Ignore", message: "Clipboard History won't record what you copy in these apps.") { ids in
            commit { settings in
                // The list is kept lower case (`ClipboardSettings`).
                for id in ids.map({ $0.lowercased() }) where !settings.ignoredApps.contains(id) {
                    settings.ignoredApps.append(id)
                }
            }
        }
    }

    // MARK: Shortcut

    @ViewBuilder private var shortcutSection: some View {
        if let manager = ActionDispatcher.toyManager {
            RecommendedShortcutsSection(
                manager: manager,
                preset: ShortcutPreset(toyId: ClipboardHistoryToy.descriptor.id, entries: ClipboardShortcuts.recommended),
                footer: "The picker has no shortcut until you choose one. This sets the one above, if no other Tinker shortcut has it; you can change it below.")
        }
    }

    // MARK: Saving

    private func binding<T>(_ keyPath: WritableKeyPath<ClipboardSettings, T>) -> Binding<T> {
        Binding(get: { settings[keyPath: keyPath] }, set: { value in commit { $0[keyPath: keyPath] = value } })
    }

    /// Applies one edit to the saved settings (read fresh, so a value the running toy saved itself
    /// isn't overwritten by a stale copy here), saves, and tells a running toy.
    private func commit(_ edit: (inout ClipboardSettings) -> Void) {
        var fresh = store.load()
        let kept = fresh.keepAfterRestart
        edit(&fresh)
        store.save(fresh)
        settings = store.load()
        if let toy {
            toy.settingsChanged()
        } else if kept && !fresh.keepAfterRestart {
            // The toy is off, so nothing live will remove what it saved when it was switched off;
            // without this the copied text would stay on disk until the toy is next switched on.
            DispatchQueue.global(qos: .utility).async { ClipboardDiskStore(root: ClipboardDiskStore.standardRoot()).wipe() }
        }
    }
}

/// One ignored app: its name and icon where it is installed, its bundle id otherwise, and a remove button.
private struct IgnoredAppRow: View {
    let bundleID: String
    let remove: () -> Void
    @StateBox private var name: String?
    @StateBox private var icon: NSImage?

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let icon { Image(nsImage: icon).resizable() } else { Image(systemName: "app").resizable().foregroundStyle(.secondary) }
            }
            .aspectRatio(contentMode: .fit)
            .frame(width: 22, height: 22)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(name ?? bundleID)
                if name != nil {
                    Text(bundleID).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button(action: remove) { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .help("Stop ignoring")
                .accessibilityLabel("Stop ignoring \(name ?? bundleID)")
        }
        .accessibilityElement(children: .contain)
        .task(id: bundleID) {
            let id = bundleID
            let found = await Task.detached { () -> (String, NSImage)? in
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
                let display = FileManager.default.displayName(atPath: url.path)
                return ((display as NSString).deletingPathExtension, NSWorkspace.shared.icon(forFile: url.path))
            }.value
            name = found?.0
            icon = found?.1
        }
    }
}
