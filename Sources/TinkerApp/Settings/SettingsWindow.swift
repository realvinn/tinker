import AppKit
import ServiceManagement
import SwiftUI
import TinkerCore

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var holdsRegular = false
    private let manager: ToyManager
    private let presence = SettingsPresence()
    /// The content height that fits the eighteen-toy sidebar (see `show`).
    private static let preferredHeight: CGFloat = 864
    init(manager: ToyManager) { self.manager = manager }

    /// Opens Settings on a toy's own page: for a menu row that says something needs fixing
    /// (Clipboard History's "can't read the clipboard"), where the page is the one that says what
    /// to do, and for a toy's own "Settings…" (System Monitor's menu-bar readout). An id no toy
    /// has opens Settings where it was.
    func show(toyID: String) {
        show(manager.descriptor(id: toyID) == nil ? nil : .toy(toyID))
    }

    /// Opens Settings, or brings it forward. `pane` chooses the page; nil leaves the one that was
    /// showing (the first toy's, the first time).
    func show(_ pane: SettingsPane? = nil) {
        // Before the window shows, so it opens on the page rather than turning to it.
        if let pane { presence.selection = pane }
        if window == nil {
            // An NSHostingView as the content view, not an NSHostingController: only the view
            // bridges SwiftUI's toolbar and title into an AppKit window (measured on 27; the
            // controller ignored `sceneBridgingOptions` and kept the static title). Full-size
            // content lets the sidebar run up under the traffic lights, and the empty unified
            // toolbar gives the pane title System Settings' band. SwiftUI adds no items to it:
            // the sidebar toggle is removed below.
            // Opens tall enough that the whole sidebar (General, Permissions and eighteen toys)
            // shows without scrolling, on a screen that has the room. 600 was sized for ten toys;
            // the 33 points for each row since are an estimate from that, not a measurement, and a
            // shorter screen gets what fits (the sidebar scrolls there). A size the user picks is
            // restored instead (autosave below).
            let room = NSScreen.main?.visibleFrame.height ?? Self.preferredHeight
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720,
                                                 height: max(480, min(Self.preferredHeight, room - 40))),
                             styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Tinker Settings"
            w.toolbar = NSToolbar(identifier: "tinker.settings")
            w.toolbarStyle = .unified
            // 720x480, the old fixed size, is the floor: long pages (Sound Devices, Keep
            // Awake, Per-App Audio, Permissions) are only usable taller than that, and the sidebar
            // truncates "Always On Top" narrower than it.
            w.contentMinSize = NSSize(width: 720, height: 480)
            let hostingView = NSHostingView(rootView: SettingsRootView(manager: manager, presence: presence))
            hostingView.sceneBridgingOptions = [.toolbars, .title]
            w.contentView = hostingView
            w.isReleasedWhenClosed = false
            w.delegate = self
            // Restores a size the user already picked (if any is saved for this name) before the
            // window is shown, and saves it back on every move or resize from here on.
            w.setFrameAutosaveName("SettingsWindow")
            window = w
        }
        presence.isOpen = true
        if !holdsRegular {
            holdsRegular = true
            ActivationPolicyCoordinator.shared.acquireRegular()
        } else {
            ActivationPolicyCoordinator.shared.activate()
        }
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        presence.isOpen = false
        // Return to menu-bar-only once settings are dismissed.
        if holdsRegular {
            holdsRegular = false
            ActivationPolicyCoordinator.shared.releaseRegular()
        }
    }
}

/// Whether the Settings window is open. The window and its hosting view are kept for the app's
/// lifetime (the toolbar and title bridging need the view to stay the content view), and SwiftUI
/// keeps a closed, kept window's graph running: a periodic TimelineView went on ticking after
/// `close()` (measured: 13 ticks in 3 s), and a page's `onReceive` subscriptions kept firing. So
/// the selected page is only built while the window is open; closing it tears the page down (its
/// timers, subscriptions and `onAppear` work end) and reopening builds it afresh, on the same
/// page, since the sidebar selection is kept here too.
@MainActor @Observable
final class SettingsPresence {
    var isOpen = false
    /// The sidebar's selection. Here rather than in the root view's own state so that the window
    /// controller can choose the page (`SettingsWindowController.show(toyID:)`).
    var selection: SettingsPane?
}

/// A sidebar row: Tinker's own settings, its permissions, or one toy's pane (by toy id).
enum SettingsPane: Hashable {
    case general
    case permissions
    case toy(String)
}

/// One sidebar row: an identity tile (`ToyIdentityTile`, System Settings style) beside the title.
/// The tile carries no accessibility of its own, so the row reads as just its title.
private struct SidebarRow: View {
    let id: String
    let symbol: String
    let title: String

    var body: some View {
        Label {
            Text(title)
        } icon: {
            ToyIdentityTile(id: id, symbol: symbol, size: 20)
        }
    }
}

/// System Settings-style split view. The sidebar and the unified toolbar are system glass; the
/// panes are grouped Forms on the plain window background, and nothing adds glass of its own.
private struct SettingsRootView: View {
    let manager: ToyManager
    let presence: SettingsPresence
    /// The selection lives in `presence`; these make the body read as it did.
    private var selection: SettingsPane? { presence.selection }
    private var selectionBinding: Binding<SettingsPane?> {
        Binding(get: { presence.selection }, set: { presence.selection = $0 })
    }
    /// Always `.all`. Removing the toggle doesn't stop a divider drag from collapsing the sidebar,
    /// and with no toggle and no View menu nothing could bring it back (the window is reused, so
    /// it stayed gone until relaunch). Any other value is put straight back; see `body`.
    @StateBox private var columns: NavigationSplitViewVisibility = .all

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: selectionBinding) {
                SidebarRow(id: "general", symbol: "gearshape", title: "General").tag(SettingsPane.general)
                // Not hand.raised, System Settings' own: Clean Mode's toy row uses that.
                SidebarRow(id: "permissions", symbol: "lock.shield", title: "Permissions").tag(SettingsPane.permissions)
                Section("Toys") {
                    // Every registered toy, on or off: each page carries the toy's switch. Grouped
                    // as the Tinker menu groups them (`MenuPlacement.listOrder`).
                    ForEach(MenuPlacement.listOrder(manager.descriptors), id: \.id) { descriptor in
                        SidebarRow(id: descriptor.id, symbol: descriptor.metadata.symbol, title: descriptor.metadata.name)
                            .tag(SettingsPane.toy(descriptor.id))
                    }
                }
            }
            .listStyle(.sidebar)
            // The column-width preference alone is ignored in an AppKit-hosted split view (the
            // sidebar stayed 144 pt and truncated "Always On Top"); a minimum frame holds it.
            .navigationSplitViewColumnWidth(min: 190, ideal: 200, max: 260)
            .frame(minWidth: 190)
            // A settings sidebar is always shown, so hiding it is not an option to offer.
            .toolbar(removing: .sidebarToggle)
        } detail: {
            Group {
                if presence.isOpen {
                    detail
                } else {
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .navigationTitle(title)
        }
        // A drag past the sidebar's minimum collapses it (SwiftUI's split item can collapse);
        // re-show it at once so the sidebar can't be lost.
        .onChange(of: columns) { _, visibility in
            if visibility != .all { columns = .all }
        }
        .onAppear {
            // Land on the first toy so the pane never opens to an empty detail area.
            if presence.selection == nil {
                presence.selection = MenuPlacement.listOrder(manager.descriptors).first.map { .toy($0.id) } ?? .general
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .general:
            GeneralSettingsView(manager: manager, onSelectToy: { presence.selection = .toy($0) })
        case .permissions:
            PermissionsPane(manager: manager)
        case .toy(let id):
            if let descriptor = manager.descriptor(id: id) {
                // A grouped Form that insets itself; no padding here.
                ToySettingsPane(manager: manager, descriptor: descriptor)
            }
        case nil:
            ContentUnavailableView(
                "Select a Toy",
                systemImage: "switch.2",
                description: Text("Choose a toy in the sidebar to configure it.")
            )
        }
    }

    private var title: String {
        switch selection {
        case .general: return "General"
        case .permissions: return "Permissions"
        case .toy(let id): return manager.descriptor(id: id)?.metadata.name ?? "Tinker Settings"
        case nil: return "Tinker Settings"
        }
    }
}

/// Tinker's own settings, moved out of the sidebar into a pane of their own: Startup, every
/// registered toy at a glance, and About — the three sections a System Settings General pane has.
///
/// The launch-at-login switch shows what macOS says, read back after every change and whenever the
/// window becomes key again (the way back from System Settings), not what was last clicked: a
/// registration that failed, or one waiting for approval in Login Items, used to leave it on while
/// Tinker wouldn't start at login. Waiting for approval counts as on (unregistering then would undo
/// the registration the approval is for), with a line and a button to Login Items. The switch's
/// setter is the only place that registers or unregisters, so a read-back never feeds back.
private struct GeneralSettingsView: View {
    let manager: ToyManager
    /// Jumps the sidebar to a toy's own page, so a row here is a shortcut to it, not a second place
    /// its settings live.
    let onSelectToy: (String) -> Void
    @StateBox private var status = LaunchAtLoginService.status
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        Form {
            Section {
                Toggle("Launch Tinker at login", isOn: Binding(
                    get: { status == .enabled || status == .requiresApproval },
                    set: { on in
                        LaunchAtLoginService.set(on)
                        status = LaunchAtLoginService.status
                    }))
            } header: {
                Text("Startup")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if status == .requiresApproval {
                        WarningLabel("Tinker is off under Login Items in System Settings, so it won't start at login until you allow it there.")
                        Button("Open Login Items…") { LaunchAtLoginService.openLoginItems() }
                    }
                    Text("Tinker lives in the menu bar. Switch toys on or off below, or in the Tinker menu under Toys.")
                }
            }
            Section("Toys") {
                // Every registered toy, on or off, the same switch its own page carries; the row
                // itself opens that page, so this list is a shortcut to it, never a second control.
                // In the sidebar's order.
                ForEach(MenuPlacement.listOrder(manager.descriptors), id: \.id) { descriptor in
                    ToyOverviewRow(manager: manager, descriptor: descriptor,
                                  onSelect: { onSelectToy(descriptor.id) })
                }
            }
            Section("About") {
                LabeledContent("Version", value: "\(AppBuildInfo.version) (\(AppBuildInfo.build))")
            }
        }
        .formStyle(.grouped)
        .onChange(of: appearsActive) { _, active in
            if active { status = LaunchAtLoginService.status }
        }
    }
}

/// One "Toys" row: tile, name, one-line summary, and a trailing switch on the same enable path as
/// `ToyPaneHeader`'s. Only the leading area (tile, name, summary) opens the toy's page — the switch
/// keeps its own tap target, so flipping it never also navigates away from General.
private struct ToyOverviewRow: View {
    let manager: ToyManager
    let descriptor: ToyDescriptor
    let onSelect: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onSelect) {
                HStack(spacing: 12) {
                    ToyIdentityTile(id: descriptor.id, symbol: descriptor.metadata.symbol, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(descriptor.metadata.name)
                        Text(descriptor.metadata.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens \(descriptor.metadata.name)'s settings.")
            Toggle(descriptor.metadata.name, isOn: Binding(
                get: { manager.isEnabled(id: descriptor.id) },
                set: { manager.setEnabled($0, id: descriptor.id) }))
                .toggleStyle(.switch)
                .labelsHidden()
        }
    }
}

/// Tinker's own version and build, straight from the running bundle's Info.plist (`make app` stamps
/// both in `Resources/Info.plist`). The dash is what a bare `swift build` binary shows — it has no
/// bundle, so no Info.plist to read.
private enum AppBuildInfo {
    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    }
    static var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
    }
}
