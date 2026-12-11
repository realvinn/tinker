import AppKit
import SwiftUI
import TinkerCore

/// The Dashboard window: System Monitor and Agent Usage in full, opened from the Tinker panel's
/// glance (or its chart button) and from the full menu. An ordinary window, so it can sit beside
/// what you are doing; Tinker shows in the Dock while it is open, as it does for Settings.
///
/// As with Settings, the window is kept but its content is built only while it is open, and the
/// model's subscriptions (every reading at 1 s, Agent Usage's refresh) run only then.
@MainActor
final class DashboardWindowController: NSObject, NSWindowDelegate {
    private let model: DashboardModel
    private let presence = DashboardPresence()
    private var window: NSWindow?
    private var holdsRegular = false
    private var toggleObserver: NSObjectProtocol?

    init(manager: ToyManager) {
        model = DashboardModel(manager: manager)
        super.init()
    }

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 760),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Tinker Dashboard"
            w.toolbar = NSToolbar(identifier: "tinker.dashboard")
            w.toolbarStyle = .unified
            w.contentMinSize = NSSize(width: 640, height: 480)
            let host = NSHostingView(rootView: DashboardRoot(model: model, presence: presence))
            host.sceneBridgingOptions = [.toolbars, .title]
            w.contentView = host
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.setFrameAutosaveName("DashboardWindow")
            if !w.setFrameUsingName("DashboardWindow") { w.center() }
            window = w
        }
        if !presence.isOpen {
            presence.isOpen = true
            model.open()
            // A toy switched on or off from the menu or Settings while this is open.
            toggleObserver = NotificationCenter.default.addObserver(
                forName: ToyMenuState.didChange, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.model.refresh() }
                }
        }
        if !holdsRegular {
            holdsRegular = true
            ActivationPolicyCoordinator.shared.acquireRegular()
        } else {
            ActivationPolicyCoordinator.shared.activate()
        }
        window?.makeKeyAndOrderFront(nil)
    }

    /// Minimised, on another Space or fully covered: nothing to draw, so nothing is sampled. The
    /// model drops its subscriptions and takes them again when the window shows.
    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard presence.isOpen, let window else { return }
        model.setVisible(window.occlusionState.contains(.visible))
    }

    func windowWillClose(_ notification: Notification) {
        presence.isOpen = false
        model.close()
        if let toggleObserver { NotificationCenter.default.removeObserver(toggleObserver) }
        toggleObserver = nil
        if holdsRegular {
            holdsRegular = false
            ActivationPolicyCoordinator.shared.releaseRegular()
        }
    }
}

@MainActor @Observable
final class DashboardPresence {
    var isOpen = false
}

/// Builds the page only while the window is open (see `SettingsPresence` for why a kept window's
/// graph must not stay alive), and follows toys being switched while it is.
private struct DashboardRoot: View {
    let model: DashboardModel
    let presence: DashboardPresence

    var body: some View {
        Group {
            if presence.isOpen {
                DashboardView(model: model)
                    .onChange(of: model.systemOn) { _, _ in model.refresh() }
                    .onChange(of: model.agentsOn) { _, _ in model.refresh() }
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Dashboard")
    }
}
