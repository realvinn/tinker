import AppKit
import SwiftUI
import TinkerCore

/// Window Layout: one set of rebindable global hotkeys that arrange the focused window: halves
/// that cycle half, third, two-thirds on repeat presses, quarters, thirds, two-thirds, maximise,
/// almost maximise, centre, restore, and a move to the next or previous display that keeps the
/// window's relative frame. Every layout is a `ToyShortcutSpec` with no default key (so a new toy
/// claims nothing by itself; Settings has a "Use Recommended Shortcuts" button), and each is also
/// in the Tinker menu's "Arrange Window" submenu (Windows section, beside its current key) and,
/// through the Tinker-shortcut action, a Touch Bar button.
///
/// Idle at rest: no event tap, no observer, no timer. Deliberately NO drag-to-edge snap zones: the
/// OS already snaps dragged windows, and a mouse event tap running all day would cost at rest what
/// this toy promises not to. A press does its Accessibility work on a private queue
/// (`WindowLayoutEngine`), so a hung app can never stall the main thread.
///
/// Accessibility is asked for the first time a layout is used, never on switching the toy on
/// (`permissionGate`, the same seam Always On Top and Quick Actions use). Feedback is a brief
/// `GlassHUD` naming the layout, a Settings switch; problems are always said.
@MainActor
final class WindowLayoutToy: NSObject, @preconcurrency Toy, @preconcurrency ToyMenuProviding,
                             @preconcurrency ToyViewProviding {
    nonisolated static let descriptor = ToyDescriptor(
        metadata: ToyMetadata(id: "window-layout", name: "Window Layout", symbol: "rectangle.split.2x1",
                              summary: "Halves, thirds, quarters and display moves for the focused window, from the keyboard."),
        restCost: .idle,
        permissionRequirements: [.accessibility],
        shortcuts: WindowLayoutAction.allCases.map { ToyShortcutSpec(id: $0.rawValue, title: $0.shortcutTitle) })
    var isEnabled = false

    /// Set by the shell; asked at the first use of a layout.
    var permissionGate: PermissionGate?

    private let settingsStore = WindowLayoutSettingsStore(store: DefaultsStore())
    private let engine = WindowLayoutEngine()
    /// A press is being applied. Presses meanwhile wait in `pending`, at most `maxPending` of them
    /// (the newest kept), so tapping a half three times to cycle still counts three taps; a press
    /// that fails drops the rest, so a hung app is told about once and never worked through.
    private var isBusy = false
    private var pending: [(action: WindowLayoutAction, fromMenu: Bool)] = []
    private static let maxPending = 3

    func activate() {}

    /// Nothing to stop: no timer, observer or window. A press still on the queue finishes, finds
    /// this instance gone (it is held weakly) and says nothing.
    func deactivate() { pending.removeAll() }

    func handleShortcut(id: String) {
        guard let action = WindowLayoutAction(rawValue: id) else { return }
        apply(action, fromMenu: false)
    }

    func apply(_ action: WindowLayoutAction, fromMenu: Bool) {
        if isBusy {
            pending.append((action, fromMenu))
            if pending.count > Self.maxPending { pending.removeFirst() }
            return
        }
        // Only a press that would touch another app's window is gated, and asked here once.
        if let gate = permissionGate, !gate.ensure(permissionRequirements) {
            pending.removeAll()
            showAccessibilityNeeded()
            return
        }
        isBusy = true
        engine.run(action, fromMenu: fromMenu, front: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                   displays: Self.displays(), settings: settingsStore.load()) { [weak self] report in
            // On main, and `self` is gone if the toy was switched off meanwhile.
            guard let self else { return }
            self.isBusy = false
            self.show(report, action: action)
            if case .failed = report { self.pending.removeAll() }
            if !self.pending.isEmpty {
                let next = self.pending.removeFirst()
                self.apply(next.action, fromMenu: next.fromMenu)
            }
        }
    }

    // MARK: Displays

    /// The displays now, in the Accessibility coordinate space (`WindowCoordinates`). The primary
    /// display is `NSScreen.screens[0]`, whose height is the flip's pivot.
    private static func displays() -> [WindowDisplay] {
        guard let primary = NSScreen.screens.first else { return [] }
        let height = primary.frame.height
        return NSScreen.screens.map {
            WindowDisplay(frame: WindowCoordinates.fromAppKit($0.frame, primaryHeight: height),
                          visible: WindowCoordinates.fromAppKit($0.visibleFrame, primaryHeight: height))
        }
    }

    // MARK: Feedback

    private func show(_ report: WindowLayoutReport, action: WindowLayoutAction) {
        switch report {
        case .moved(let move, _):
            guard settingsStore.load().showsFeedback else { return }
            GlassHUD.shared.show(symbol: move.action.symbol, title: move.title)
        case .nothingToRestore(let pid):
            GlassHUD.shared.show(symbol: "arrow.uturn.backward", title: "Nothing to Restore",
                                 subtitle: "Tinker hasn't moved \(Self.name(of: pid) ?? "this window")")
        case .onlyOneDisplay:
            GlassHUD.shared.show(symbol: "display", title: "Only One Display")
        case .failed(let failure, let pid):
            let app = pid.flatMap(Self.name(of:))
            switch failure {
            case .noWindow:
                GlassHUD.shared.show(symbol: "macwindow", title: "No Window", subtitle: app.map { "\($0) has none to arrange" })
            case .fullScreen:
                GlassHUD.shared.show(symbol: "macwindow", title: "Full Screen Window",
                                     subtitle: "Leave full screen to arrange it")
            case .unresponsive:
                GlassHUD.shared.show(symbol: "exclamationmark.triangle", title: "App Not Responding", subtitle: app)
            case .cannotMove:
                GlassHUD.shared.show(symbol: "exclamationmark.triangle", title: "Can't Move This Window", subtitle: app)
            case .notTrusted:
                showAccessibilityNeeded()
            }
        }
    }

    /// The two lines every toy shows for a missing Accessibility grant (`PermissionNotice`).
    private func showAccessibilityNeeded() {
        let notice = PermissionNotice.accessibilityNeeded(for: "arrange windows")
        GlassHUD.shared.show(symbol: notice.symbol, title: notice.title, subtitle: notice.subtitle)
    }

    private static func name(of pid: pid_t) -> String? {
        NSRunningApplication(processIdentifier: pid)?.localizedName
    }

    // MARK: ToyMenuProviding

    var menuGroup: MenuGroup { .windows }

    /// One submenu, named for what it does: nineteen layouts as direct rows would bury the rest of
    /// the Windows section. Each row shows its shortcut's current key.
    func menuRows(_ context: ToyMenuContext) -> [NSMenuItem] {
        [context.submenu("Arrange Window") { WindowLayoutMenu.fill($0, context: context, toy: self) }]
    }

    // MARK: ToyViewProviding

    func makeSettingsView() -> AnyView { AnyView(WindowLayoutSettingsView(store: settingsStore)) }
}

// MARK: ToyStoredSettingsProviding

extension WindowLayoutToy: ToyStoredSettingsProviding {
    /// The gap, margin and feedback switch live on disk, so the page edits them while the toy is off.
    static func makeStoredSettingsView() -> AnyView {
        AnyView(WindowLayoutSettingsView(store: WindowLayoutSettingsStore(store: DefaultsStore())))
    }
}
