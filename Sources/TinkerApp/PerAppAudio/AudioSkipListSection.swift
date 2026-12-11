import AppKit
import SwiftUI
import TinkerCore
import UniformTypeIdentifiers

/// Settings' "Never Controlled" section: the skip list (`AudioBypassList`), editable whether or not
/// the toy is on. Each change is saved at once; `onChange` gets the keys whose standing moved, so
/// a running engine can re-read them (a newly skipped app loses its tap then and there).
///
/// Installed apps and the user's own additions get a row each; the built-in entries for apps that
/// aren't installed are named in one line under them, so a machine without Pro Tools or Webex
/// isn't shown a dozen rows of them.
///
/// The mixer's Never Control edits the same saved list; it posts `mixerChanged` so a page open
/// meanwhile shows the change.
struct AudioSkipListSection: View {
    /// The mixer put an app on the skip list or took it off (posted on main).
    static let mixerChanged = Notification.Name("dev.tinker.audio.skipListChangedInMixer")

    let model: AudioMixerModel
    let onChange: ([String]) -> Void

    @StateBox private var list: AudioBypassList

    init(model: AudioMixerModel, onChange: @escaping ([String]) -> Void) {
        self.model = model
        self.onChange = onChange
        _list = StateBox(initialValue: model.bypassList)
    }

    var body: some View {
        let directory = AppDirectory.shared
        let rows = list.keys.filter { key in directory.isInstalled(key: key) || list.added.contains(key) }
        let others = list.keys.filter { !rows.contains($0) }
        Section {
            ForEach(rows, id: \.self) { key in
                HStack(spacing: 8) {
                    SkipListIcon(key: key)
                    Text(AppDirectory.shared.name(key: key)).lineLimit(1)
                    Spacer()
                    Button {
                        set(false, key)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Let Tinker control it")
                    .accessibilityLabel("Let Tinker control \(AppDirectory.shared.name(key: key))")
                }
            }
            if !others.isEmpty {
                Text("Also on the list: " + others.map { directory.name(key: $0) }.joined(separator: ", ") + ".")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Add App…", action: addApp)
                Spacer()
                if !list.isDefault {
                    Button("Restore Defaults", action: restoreDefaults)
                }
            }
        } header: {
            Text("Never controlled")
        } footer: {
            Text("Tinker leaves these apps' audio alone entirely — no volume, mute or routing — since calls "
                 + "need to cancel echo and music apps need low latency. Choose Never Control on any app "
                 + "in the mixer to add it here.")
        }
        .onReceive(NotificationCenter.default.publisher(for: Self.mixerChanged)) { _ in
            list = model.bypassList
        }
    }

    private func set(_ on: Bool, _ key: String) {
        model.setBypassed(on, for: key)
        list = model.bypassList
        onChange([key])
    }

    private func restoreDefaults() {
        let changed = model.resetBypassList()
        list = model.bypassList
        onChange(changed)
    }

    /// Pick an app bundle; its bundle ID is the key the mixer uses for it.
    private func addApp() {
        AppChooser.chooseApps(prompt: "Never Control",
                              message: "Tinker won't change these apps' volume, mute or output.") { keys in
            for key in keys where !model.bypassList.contains(key) {
                set(true, key)
            }
        }
    }
}

private struct SkipListIcon: View {
    let key: String

    var body: some View {
        Group {
            if let icon = AppDirectory.shared.icon(key: key, pid: nil) {
                Image(nsImage: icon).resizable()
            } else {
                Image(systemName: "app.dashed").resizable().scaledToFit().foregroundStyle(.secondary)
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}
