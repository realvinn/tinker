import AppKit
import TouchBarCore
import SwiftUI

/// Owns the editor window and the app's activation policy while it is open.
///
/// The app normally runs as `.accessory` (menu-bar only, no Dock icon). An accessory app
/// cannot properly focus a window or own the main menu, so we switch to `.regular` while
/// the editor is showing and switch back when it closes.
@MainActor
final class EditorWindowController: NSObject, NSWindowDelegate {
    static let shared = EditorWindowController()

    private var window: NSWindow?
    private var model: EditorModel?
    /// True while this controller holds a `.regular` acquisition, so re-showing an open editor
    /// doesn't double-count and closing releases exactly once.
    private var holdsRegular = false

    private override init() { super.init() }

    /// The live model, so the config watcher can flag external changes.
    var currentModel: EditorModel? { model }

    func show() {
        if let window {
            activate(window)
            return
        }

        let model = EditorModel()
        self.model = model

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Touch Bar Editor"
        // SwiftUI's .frame(minWidth:minHeight:) is only a layout hint — AppKit must enforce the
        // floor, or shrinking the window makes the preview's divider hit-areas overlap the tiles.
        window.contentMinSize = NSSize(width: 860, height: 560)
        let hostingView = NSHostingView(rootView: EditorView(model: model))
        // EditorView's `.toolbar` (Add item, New button) and `.navigationTitle` become the
        // window's own unified glass toolbar and title.
        hostingView.sceneBridgingOptions = [.toolbars, .title]
        window.contentView = hostingView
        window.toolbarStyle = .unified
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.center()

        self.window = window
        activate(window)
    }

    private func activate(_ window: NSWindow) {
        if !holdsRegular {
            holdsRegular = true
            ActivationPolicyCoordinator.shared.acquireRegular()
        } else {
            ActivationPolicyCoordinator.shared.activate()
        }
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        // Flush any debounced edit before tearing the model down.
        model?.saveNow()
        window = nil
        model = nil
        if holdsRegular {
            holdsRegular = false
            ActivationPolicyCoordinator.shared.releaseRegular()
        }
    }
}
