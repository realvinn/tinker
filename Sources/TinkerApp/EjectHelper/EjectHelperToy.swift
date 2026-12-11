import AppKit
import SwiftUI
import TinkerCore

/// Eject Helper toy: a menu-command-only utility (no background activity while
/// enabled) that opens a window showing ejectable volumes and, when an eject
/// fails, which processes are blocking it so they can be killed. The same window's
/// Port Manager lists which processes listen on which ports; it scans only while shown.
@MainActor
final class EjectHelperToy: NSObject, @preconcurrency Toy, @preconcurrency ToyMenuCommand, NSWindowDelegate {
    nonisolated static let descriptor = ToyDescriptor(
        metadata: ToyMetadata(id: "eject-helper", name: "Eject Helper", symbol: "eject",
                              summary: "See what's blocking a USB eject, or holding a port, and stop it."),
        restCost: .idle)
    var isEnabled = false

    private let model = EjectHelperModel()
    private let ports = PortManagerModel()
    private var window: NSWindow?
    private var holdsRegular = false

    func activate() {}

    func deactivate() {
        window?.close()
    }

    func handleShortcut(id: String) {}

    var menuCommandTitle: String { "Eject Helper…" }

    func runMenuCommand() {
        if window == nil {
            let hosting = NSHostingController(rootView: EjectHelperView(model: model, ports: ports))
            // The SwiftUI toolbar (Refresh, Eject, the port filter) and title drive the window's.
            hosting.sceneBridgingOptions = [.toolbars, .title]
            let w = NSWindow(contentViewController: hosting)
            w.title = "Eject Helper"
            // Full-size content lets the NavigationSplitView sidebar run under the titlebar.
            w.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
            w.toolbarStyle = .unified
            w.setContentSize(NSSize(width: 920, height: 500))
            w.isReleasedWhenClosed = false
            w.delegate = self
            window = w
        }
        if !holdsRegular {
            holdsRegular = true
            ActivationPolicyCoordinator.shared.acquireRegular()
        } else {
            ActivationPolicyCoordinator.shared.activate()
        }
        model.refreshVolumes()
        // Reopened on the Ports pane: rescan, since onAppear isn't guaranteed to fire again for a
        // window that was only ordered out (a duplicate refresh just queues one more 5 ms scan).
        if model.selection == .ports { ports.userRefresh() }
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        // Return to menu-bar-only once the window is dismissed.
        if holdsRegular {
            holdsRegular = false
            ActivationPolicyCoordinator.shared.releaseRegular()
        }
    }
}
