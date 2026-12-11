import AppKit
import TouchBarCore

/// One application the picker can offer.
struct AppInfo: Identifiable, Hashable {
    let name: String
    let bundleId: String?
    let path: String
    let isRunning: Bool

    var id: String { path }

    /// Prefer the stable bundle id; fall back to the path for id-less apps.
    var target: OpenAppTarget {
        if let bundleId, !bundleId.isEmpty { return .bundleId(bundleId) }
        return .path(path)
    }
}

/// Enumerates the Mac's applications for the app picker: everything running right now (regular
/// activation policy — the apps a user thinks of as "open") plus everything installed in the
/// Applications folders, deduped by path, running-first. Icons are resolved by the picker rows
/// at render time via NSWorkspace (AppKit caches them), so this only carries names/paths.
@MainActor
final class AppCatalog: ObservableObject {
    /// One shared catalog: the picker is presented from popovers that SwiftUI rebuilds on every
    /// open, so per-view catalogs would re-scan the Applications folders each time.
    static let shared = AppCatalog()

    @Published private(set) var apps: [AppInfo] = []
    @Published private(set) var loading = false

    /// The last disk scan, reused across picker openings. Running-state is cheap and refreshed
    /// on every `load()`; the installed list only changes when apps are (un)installed, and a
    /// relaunch of the editor is an acceptable refresh for that.
    private var installedCache: [AppInfo]?

    /// Kicks off (or refreshes) the scan. Running apps are read synchronously here on the main
    /// actor (NSWorkspace state); the disk scan of the Applications folders runs detached once
    /// and is cached after that.
    func load() {
        guard !loading else { return }
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> AppInfo? in
                guard let url = app.bundleURL else { return nil }
                return AppInfo(name: app.localizedName ?? url.deletingPathExtension().lastPathComponent,
                               bundleId: app.bundleIdentifier,
                               path: url.standardizedFileURL.path,
                               isRunning: true)
            }
        if let installed = installedCache {
            apps = Self.merge(running: running, installed: installed)
            return
        }
        loading = true
        Task.detached(priority: .userInitiated) {
            let installed = Self.scanInstalledApps()
            await MainActor.run {
                self.installedCache = installed
                self.apps = Self.merge(running: running, installed: installed)
                self.loading = false
            }
        }
    }

    /// Scans the standard Applications folders (plus one level of subfolders, e.g. Utilities)
    /// for .app bundles. Purely FileManager + Bundle — safe off the main actor.
    nonisolated private static func scanInstalledApps() -> [AppInfo] {
        let fm = FileManager.default
        let roots = [
            "/Applications",
            "/System/Applications",
            (NSHomeDirectory() as NSString).appendingPathComponent("Applications"),
        ]
        var found: [AppInfo] = []
        for root in roots {
            guard let entries = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for entry in entries {
                let full = (root as NSString).appendingPathComponent(entry)
                if entry.hasSuffix(".app") {
                    found.append(appInfo(atPath: full))
                } else if !entry.hasPrefix("."),
                          let sub = try? fm.contentsOfDirectory(atPath: full) {
                    // One level of subfolders (e.g. /System/Applications/Utilities).
                    for subEntry in sub where subEntry.hasSuffix(".app") {
                        found.append(appInfo(atPath: (full as NSString).appendingPathComponent(subEntry)))
                    }
                }
            }
        }
        return found
    }

    nonisolated private static func appInfo(atPath path: String) -> AppInfo {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        // displayName strips ".app" and honours Finder's localized names.
        let name = FileManager.default.displayName(atPath: url.path)
        return AppInfo(name: name,
                       bundleId: Bundle(url: url)?.bundleIdentifier,
                       path: url.path,
                       isRunning: false)
    }

    /// Dedupes by path (a running app is also installed — keep the running row) and sorts
    /// running-first, then alphabetically.
    nonisolated private static func merge(running: [AppInfo], installed: [AppInfo]) -> [AppInfo] {
        var byPath: [String: AppInfo] = [:]
        for app in installed { byPath[app.path] = app }
        for app in running { byPath[app.path] = app }   // running wins the dedup
        return byPath.values.sorted {
            if $0.isRunning != $1.isRunning { return $0.isRunning }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
}

/// A small cache in front of `NSWorkspace.icon(forFile:)` — SwiftUI re-evaluates row bodies on
/// every hover, and an uncached workspace lookup per re-render is wasteful with 100+ app rows.
enum AppIconCache {
    private static let cache = NSCache<NSString, NSImage>()

    static func icon(forPath path: String) -> NSImage {
        if let hit = cache.object(forKey: path as NSString) { return hit }
        let icon = NSWorkspace.shared.icon(forFile: path)
        cache.setObject(icon, forKey: path as NSString)
        return icon
    }
}

/// Editor-side helpers for showing an existing OpenAppTarget as a human app (name + icon),
/// shared by the app-swap editor and the action editors.
enum AppTargetDisplay {
    /// Resolved absolute path for the target, if the app exists on this Mac.
    static func resolvePath(_ target: OpenAppTarget) -> String? {
        switch target {
        case .bundleId(let id):
            guard !id.isEmpty else { return nil }
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.path
        case .path(let path):
            guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return nil }
            return path
        }
    }

    /// A friendly display name: the app's Finder name when resolvable, else the raw id/path,
    /// else a placeholder for an empty target.
    static func name(_ target: OpenAppTarget) -> String {
        if let path = resolvePath(target) { return FileManager.default.displayName(atPath: path) }
        switch target {
        case .bundleId(let id): return id.isEmpty ? "No app chosen" : id
        case .path(let path): return path.isEmpty ? "No app chosen" : (path as NSString).lastPathComponent
        }
    }

    /// The app's real (colour) icon, when the app exists.
    static func icon(_ target: OpenAppTarget) -> NSImage? {
        guard let path = resolvePath(target) else { return nil }
        return AppIconCache.icon(forPath: path)
    }
}
