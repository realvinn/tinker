import AppKit
import SwiftUI
import TinkerCore

/// The window behind the Tinker panel: a borderless, non-activating panel under the menu-bar
/// item, like Control Center's. It can become key (so Esc closes it) without bringing Tinker
/// forward, so the app you were in stays the front app and the toys that act on its window
/// (Window Layout, Always On Top) still act on it.
///
/// Built per opening and freed on close, SwiftUI view and all: a closed panel has no view graph to
/// keep ticking (a kept hosting view's timelines and subscriptions go on running; see
/// `SettingsPresence`), and the model's subscriptions end in `close()`.
@MainActor
final class TinkerPanelController: NSObject {
    let model: TinkerPanelModel
    /// Called once the panel has closed, however it closed: the status item ends its session.
    var onClose: (() -> Void)?
    var showAllControls: (() -> Void)?
    var openSettings: (() -> Void)?
    var openDashboard: (() -> Void)?

    private var panel: TinkerPanelWindow?
    private var host: NSHostingView<TinkerPanelView>?
    private weak var anchor: NSStatusBarButton?
    private var monitors: [Any] = []
    /// A menu popped from the panel is tracking: clicks in it are not "outside".
    private var menuOpen = false

    var isShown: Bool { panel?.isVisible == true }

    init(manager: ToyManager) {
        model = TinkerPanelModel(manager: manager)
        super.init()
        model.closePanel = { [weak self] in self?.close() }
        model.openDashboard = { [weak self] in
            self?.close()
            self?.openDashboard?()
        }
    }

    // MARK: Showing

    /// False when it couldn't show (already shown, or no screen): the caller ends what it began.
    @discardableResult
    func show(under button: NSStatusBarButton) -> Bool {
        guard !isShown, let screen = button.window?.screen ?? NSScreen.main else { return false }
        anchor = button
        model.open()

        let maxHeight = max(320, screen.visibleFrame.height - 16)
        let actions = TinkerPanelActions(
            popMenu: { [weak self] items, closes in self?.popMenu(items, closesPanel: closes) },
            showAllControls: { [weak self] in
                self?.close()
                DispatchQueue.main.async { self?.showAllControls?() }
            },
            openSettings: { [weak self] in self?.model.openSettings { self?.openSettings?() } },
            openDashboard: { [weak self] in self?.model.openDashboard() },
            quit: { NSApp.terminate(nil) },
            sizeChanged: { [weak self] size in self?.resize(to: size) },
            maxHeight: maxHeight)

        let panel = TinkerPanelWindow()
        // Esc steps back from the Mixer page to the tiles first; on the tiles it closes the panel.
        panel.onCancel = { [weak self] in
            guard let self else { return }
            if self.model.page == .mixer { self.model.closeMixer() } else { self.close() }
        }
        let host = NSHostingView(rootView: TinkerPanelView(model: model, actions: actions))
        host.sizingOptions = []
        // The window's own shape, which its shadow and edge follow, is the glass's: round and
        // clipped. Without this a key window gets a square-cornered edge around the rounded glass.
        host.wantsLayer = true
        host.layer?.cornerRadius = TinkerPanelView.cornerRadius
        host.layer?.cornerCurve = .continuous
        host.layer?.masksToBounds = true
        panel.contentView = host
        self.panel = panel
        self.host = host

        self.maxHeight = maxHeight
        // A first guess from the hosting view; the content's own report (`resize`) corrects it
        // within a frame, and the panel fades in only after that, so the first frame isn't wrong.
        let guess = min(max(host.fittingSize.height, 200), maxHeight)
        panel.setFrame(frame(for: CGSize(width: TinkerPanelView.width, height: guess), under: button), display: false)
        panel.alphaValue = 0
        sized = false
        panel.makeKeyAndOrderFront(nil)
        watchForOutsideClicks()
        // In case no size report arrives (content of exactly the guessed height): show anyway.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in self?.fadeIn() }
        return true
    }

    private var maxHeight: CGFloat = 600
    private var sized = false

    private func fadeIn() {
        guard let panel, !sized else { return }
        sized = true
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.alphaValue = 1
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                panel.animator().alphaValue = 1
            }
        }
    }

    func close() {
        guard let panel else { return }
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        model.close()
        self.panel = nil
        host = nil
        panel.orderOut(nil)
        panel.contentView = nil
        onClose?()
    }

    // MARK: Layout

    /// Under the button, left edges lined up as a menu's are, kept inside the screen's visible area.
    private func frame(for size: CGSize, under button: NSStatusBarButton) -> CGRect {
        guard let window = button.window else { return CGRect(origin: .zero, size: size) }
        let buttonFrame = window.convertToScreen(button.convert(button.bounds, to: nil))
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        var x = buttonFrame.minX - 8
        x = min(x, visible.maxX - size.width - 8)
        x = max(x, visible.minX + 8)
        let top = min(buttonFrame.minY - 6, visible.maxY - 4)
        return CGRect(x: x, y: top - size.height, width: size.width, height: size.height)
    }

    /// The content's natural height changed (first layout, a section appeared, a status came and
    /// went): the window takes it, up to the screen's height, keeping its top edge.
    private func resize(to size: CGSize) {
        guard let panel, size.height > 0 else { return }
        let height = min(ceil(size.height), maxHeight)
        let old = panel.frame
        let next = CGRect(x: old.minX, y: old.maxY - height, width: old.width, height: height)
        if abs(next.height - old.height) > 0.5 {
            panel.setFrame(next, display: true)
            panel.invalidateShadow()
        }
        fadeIn()
    }

    // MARK: Dismissal

    /// A click anywhere else closes it, as a menu would: in another app (global monitor), or in
    /// another of Tinker's windows (local). The menu-bar item itself is left to the status item,
    /// whose session ends the panel on that click.
    private func watchForOutsideClicks() {
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.menuOpen else { return }
                self.close()
            }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            let number = event.windowNumber
            MainActor.assumeIsolated {
                guard let self, !self.menuOpen, let panel = self.panel else { return }
                if number == panel.windowNumber || number == self.anchor?.window?.windowNumber { return }
                self.close()
            }
            return event
        }) {
            monitors.append(local)
        }
    }

    // MARK: Menus from the panel

    /// Pops `items` as a menu at the pointer: a tile's own rows, with their shortcuts. Closes the
    /// panel after a choice when the action works on what is behind it.
    private func popMenu(_ items: [NSMenuItem], closesPanel: Bool) {
        guard !items.isEmpty else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        items.forEach(menu.addItem)
        menuOpen = true
        let picked = menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        menuOpen = false
        if picked && closesPanel {
            close()
        } else {
            model.scheduleRebuild()
        }
    }
}

/// Borderless and non-activating, but able to take the keyboard for Esc. Floats above full-screen
/// apps and joins every Space, as a menu-bar dropdown does.
private final class TinkerPanelWindow: NSPanel {
    var onCancel: (() -> Void)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: TinkerPanelView.width, height: 400),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        becomesKeyOnlyIfNeeded = false
        title = "Tinker"
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { onCancel?() }
}
