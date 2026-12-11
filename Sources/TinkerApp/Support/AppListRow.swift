import AppKit
import SwiftUI

/// One app in a Settings list of bundle ids: its icon and name where it is installed, its bundle id
/// otherwise, and a minus button. Clipboard History's Ignored Apps has its own copy of this (left
/// as it was, so that toy's file stays untouched); a list added since uses this one, with
/// `AppChooser` for "Add App…".
///
/// The icon and name come from the file system, so they are looked up off the main thread.
struct AppListRow: View {
    let bundleID: String
    /// What the minus button does, as the tooltip and VoiceOver say it ("Guard again", "Stop ignoring").
    let removeHelp: String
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
                .help(removeHelp)
                .accessibilityLabel("\(removeHelp) \(name ?? bundleID)")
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
