import AppKit
import UniformTypeIdentifiers

/// "Add App…" for a Settings list of apps: the standard open panel on /Applications, any number
/// of apps, answered with their bundle identifiers. Per-App Audio's Never Controlled list and
/// Clipboard History's Ignored Apps both keep bundle ids and both add to them this way.
///
/// Reading an app's Info.plist is file IO (an app on a slow or sleeping volume can take a while),
/// so the ids are read off the main thread and delivered back on it.
@MainActor
enum AppChooser {
    /// - Parameters:
    ///   - prompt: the panel's default button, what choosing does to the app ("Ignore").
    ///   - message: an optional line above the file list saying the same in a sentence.
    ///   - completion: the chosen apps' bundle ids, spelled as their bundles spell them, in the
    ///     order picked; apps without one are left out. Not called when the panel is cancelled
    ///     or nothing chosen has an id.
    static func chooseApps(prompt: String, message: String? = nil,
                           completion: @escaping @MainActor ([String]) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = prompt
        if let message { panel.message = message }
        panel.begin { response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task.detached(priority: .userInitiated) {
                let ids = urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
                guard !ids.isEmpty else { return }
                await MainActor.run { completion(ids) }
            }
        }
    }
}
