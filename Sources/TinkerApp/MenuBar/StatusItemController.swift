import AppKit
import os
import TinkerCore

/// Owns the menu-bar item. A click opens the Tinker panel (`TinkerPanelController`): Control
/// Center's layout, with graphs. A right-click, or a click with ⌥ or ⌃ held, opens the full menu
/// described below, which the panel's "All Controls" button also opens; every toy row is there.
/// `defaults write dev.tinker.app statusItem.classicMenu -bool YES` makes a plain click open the
/// menu again, as before the panel.
///
/// The menu is built from scratch each time it opens.
///
/// Top to bottom: the status area (only while a toy reports something active, each row one click
/// from stopping it, or from the page that fixes it), then a section per `MenuGroup` that has rows (Sound, Screen, Windows, Text,
/// Power, System, Actions), then the standing footer: a "Toys" submenu with every toy's on/off
/// switch, Tinker's own tools (the Touch Bar editor), Settings and Quit.
///
/// Nothing here is kept up to date: a toy is asked for its rows when the menu opens, so the menu
/// is current by construction and no toy has a "rebuild the menu" callback. Only the icon is
/// kept current, because it is visible while the menu is closed.
final class StatusItemController: NSObject, NSMenuDelegate {
    private static let log = Logger(subsystem: "dev.tinker.app", category: "menu")
    static let classicMenuKey = "statusItem.classicMenu"
    private let item: NSStatusItem
    private let manager: ToyManager
    private let menu = NSMenu(title: "Tinker")
    private let panel: TinkerPanelController
    /// macOS 27: the status item's expanded-interface session opens and closes the panel, and the
    /// system tracks it like a menu (keyboard navigation of the menu bar included).
    private var usesSession = false
    var onOpenDashboard: (() -> Void)? {
        didSet {
            let open = onOpenDashboard
            MainActor.assumeIsolated { panel.openDashboard = open }
        }
    }
    var onOpenSettings: (() -> Void)? {
        didSet {
            let open = onOpenSettings
            MainActor.assumeIsolated { panel.openSettings = open }
        }
    }

    private var showsActive = false
    private var stateObserver: NSObjectProtocol?

    init(manager: ToyManager) {
        self.manager = manager
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        panel = MainActor.assumeIsolated { TinkerPanelController(manager: manager) }
        super.init()
        menu.delegate = self
        if UserDefaults.standard.bool(forKey: Self.classicMenuKey) {
            item.menu = menu
        } else if #available(macOS 27, *) {
            // The header's contract: no target/action and no menu; open on didBegin, close on
            // didEnd, and cancel the session when the panel closes some other way.
            item.expandedInterfaceDelegate = self
            usesSession = true
        } else {
            item.button?.target = self
            item.button?.action = #selector(buttonClicked)
            item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        MainActor.assumeIsolated {
            panel.onClose = { [weak self] in
                if #available(macOS 27, *) { self?.item.expandedInterfaceSession?.cancel() }
                self?.item.button?.highlight(false)
            }
            panel.showAllControls = { [weak self] in self?.showMenu() }
        }
        item.button?.image = Self.icon(active: false)
        stateObserver = NotificationCenter.default.addObserver(
            forName: ToyMenuState.didChange, object: nil, queue: .main) { [weak self] _ in
                self?.refreshIcon()
            }
        refreshIcon()
    }

    deinit {
        if let stateObserver { NotificationCenter.default.removeObserver(stateObserver) }
    }

    // MARK: Icon

    /// Call after a toy is switched on or off: the toy that was reporting something active may
    /// be gone. (A toy's own state changes arrive as `ToyMenuState.didChange`.)
    func refreshIcon() {
        let active = !statusRows().isEmpty
        guard active != showsActive || item.button?.image == nil else { return }
        showsActive = active
        item.button?.image = Self.icon(active: active)
        // A status row is not always something running: Clipboard History's says it is paused, or
        // that macOS won't let it read the clipboard. The tooltip has to be true for those too.
        item.button?.toolTip = active ? "Tinker: something is running, paused or blocked. The top of the menu says what." : nil
    }

    /// The wrench and screwdriver; while a toy has a status row (something running, paused or
    /// blocked), with a dot at the top right. Still a
    /// template image (the system tints it for light, dark and a busy wallpaper), so the dot is
    /// shape alone: a ring cut out of the glyph around it keeps both legible at menu-bar size.
    private static func icon(active: Bool) -> NSImage? {
        guard let base = NSImage(systemSymbolName: "wrench.and.screwdriver",
                                 accessibilityDescription: "Tinker") else { return nil }
        guard active else { return base }
        let dot: CGFloat = 5.5, ring: CGFloat = 1.5
        let image = NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            let centre = NSPoint(x: rect.maxX - dot / 2, y: rect.maxY - dot / 2)
            func circle(_ radius: CGFloat) -> NSBezierPath {
                NSBezierPath(ovalIn: NSRect(x: centre.x - radius, y: centre.y - radius,
                                            width: radius * 2, height: radius * 2))
            }
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            NSColor.black.setFill()
            circle(dot / 2 + ring).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            circle(dot / 2).fill()
            return true
        }
        image.alignmentRect = base.alignmentRect   // a symbol sits on the menu bar's baseline; keep that
        image.isTemplate = true
        image.accessibilityDescription = "Tinker, with a status at the top of its menu"
        return image
    }

    // MARK: Building

    private func context(forToyID id: String) -> ToyMenuContext {
        ToyMenuContext(binding: { [weak manager] shortcutID in
            manager?.binding(for: ShortcutRef(toyId: id, shortcutId: shortcutID))
        })
    }

    /// Every active status row, in order, as the toy's id and the row.
    private func statusRows() -> [(toyID: String, status: ToyMenuStatus)] {
        let contributions = manager.liveToys.flatMap { toy -> [MenuStatusContribution<(String, ToyMenuStatus)>] in
            guard let provider = toy as? ToyMenuProviding else { return [] }
            let id = toy.metadata.id
            return provider.menuStatuses(context(forToyID: id))
                .map { MenuStatusContribution(toyID: id, rank: $0.rank, status: (id, $0)) }
        }
        return MenuPlan.statusOrder(contributions).map { (toyID: $0.0, status: $0.1) }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        // Rows and statuses from every live toy, in registration order. Only switched-on toys have
        // an instance, so a switched-off toy contributes nothing.
        var contributions: [MenuContribution<NSMenuItem>] = []
        for toy in manager.liveToys {
            let id = toy.metadata.id
            let context = context(forToyID: id)
            if let provider = toy as? ToyMenuProviding {
                if provider.menuGroup != MenuPlacement.group(forToyID: id) {
                    // Settings and the Toys switches order toys by the table; the menu would
                    // then show this one in different company.
                    Self.log.error("\(id, privacy: .public) is in the menu's \(provider.menuGroup.rawValue, privacy: .public) group but MenuPlacement lists it under \(MenuPlacement.group(forToyID: id).rawValue, privacy: .public)")
                }
                contributions.append(MenuContribution(toyID: id, group: provider.menuGroup,
                                                      rank: provider.menuRank, rows: provider.menuRows(context)))
            } else if let command = toy as? ToyMenuCommand {
                contributions.append(MenuContribution(toyID: id, group: MenuPlacement.group(forToyID: id),
                                                      rows: [bridgeRow(command, toyID: id)]))
            }
        }

        // Status area.
        let statuses = statusRows()
        for (id, status) in statuses {
            let row = MenuAction.item(title: status.title, handler: status.stop)
            context(forToyID: id).apply(shortcut: status.shortcutID, to: row)
            menu.addItem(row)
        }
        if !statuses.isEmpty { menu.addItem(.separator()) }

        // Sections.
        let sections = MenuPlan.sections(contributions)
        for section in sections where section.group.title != nil {
            menu.addItem(.sectionHeader(title: section.group.title ?? ""))
            section.rows.forEach(menu.addItem)
            menu.addItem(.separator())
        }

        // Footer.
        let toys = NSMenuItem(title: "Toys", action: nil, keyEquivalent: "")
        toys.submenu = makeToysMenu()
        menu.addItem(toys)
        sections.first { $0.group == .tinker }?.rows.forEach(menu.addItem)

        menu.addItem(.separator())
        if onOpenDashboard != nil {
            let dashboard = NSMenuItem(title: "Dashboard…", action: #selector(openDashboard), keyEquivalent: "")
            dashboard.target = self
            dashboard.image = Self.symbol("chart.xyaxis.line")
            menu.addItem(dashboard)
        }
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        settings.image = Self.symbol("gearshape")
        menu.addItem(settings)
        // While Quit Guard holds ⌘Q it is taken system-wide before a menu sees it: with the key
        // drawn here, ⌘Q with this menu open would hold-to-quit the app behind it instead of
        // quitting Tinker. Asked of the claim itself, not of the toy being on: while Quit Guard has
        // let the key go (an app on its never-guard list, or Tinker's own Settings, is in front)
        // ⌘Q does reach this menu, and the row says so as it does without the toy.
        let qClaimed = manager.isClaimed(QuitGuardKey.combo)
        let quit = NSMenuItem(title: "Quit Tinker",
                              action: #selector(NSApplication.terminate(_:)), keyEquivalent: qClaimed ? "" : "q")
        quit.image = Self.symbol("power")
        menu.addItem(quit)
    }

    /// Toys with live rows start feeding them now, and stop when the menu closes
    /// (`ToyMenuProviding.menuWillOpen`).
    func menuWillOpen(_ menu: NSMenu) {
        for toy in manager.liveToys { (toy as? ToyMenuProviding)?.menuWillOpen() }
    }

    func menuDidClose(_ menu: NSMenu) {
        for toy in manager.liveToys { (toy as? ToyMenuProviding)?.menuDidClose() }
    }

    /// Every toy's switch, checked while on, in the sidebar's order (by group, as the sections
    /// above). One click switches it, so it lives a level down: switching Per-App Audio off by a
    /// stray click at the top of the menu tore down audio taps mid-song.
    private func makeToysMenu() -> NSMenu {
        let menu = NSMenu(title: "Toys")
        for descriptor in MenuPlacement.listOrder(manager.descriptors) {
            let id = descriptor.id
            let row = MenuAction.item(title: descriptor.metadata.name) { [weak self] in
                guard let manager = self?.manager else { return }
                manager.setEnabled(!manager.isEnabled(id: id), id: id)
            }
            row.state = manager.isEnabled(id: id) ? .on : .off
            row.image = Self.symbol(descriptor.metadata.symbol)
            menu.addItem(row)
        }
        return menu
    }

    /// A `ToyMenuCommand` as one row. The row looks its toy up when clicked: a menu holding the
    /// instance would keep it alive after the toy is switched off.
    private func bridgeRow(_ command: ToyMenuCommand, toyID id: String) -> NSMenuItem {
        MenuAction.item(title: command.menuCommandTitle) { [weak manager] in
            (manager?.toy(id: id) as? ToyMenuCommand)?.runMenuCommand()
        }
    }

    /// A Tahoe-style menu icon. The title already names the item, so VoiceOver gets no second
    /// description. Whether icons show stays with the system: 26 draws them, while 27's automatic
    /// `preferredImageVisibility` normally hides them (measured), so it is deliberately not forced
    /// to `.visible`. Toy command rows stay icon-less; only the Toys switches, Settings and Quit
    /// carry one, so no symbol appears twice.
    private static func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }

    @objc private func openSettings() { onOpenSettings?() }
    @objc private func openDashboard() { onOpenDashboard?() }

    // MARK: Panel or menu

    /// Whether the click that is opening the item asks for the full menu: a right-click, or a
    /// click with ⌥ or ⌃ held (⌃-click is a right-click on a one-button mouse).
    private static func wantsMenu(_ event: NSEvent?) -> Bool {
        guard let event else { return false }
        if event.type == .rightMouseDown || event.type == .rightMouseUp { return true }
        return !event.modifierFlags.intersection([.option, .control]).isEmpty
    }

    /// The full menu, under the item, as a plain click used to open it.
    @MainActor
    func showMenu() {
        guard let button = item.button else { return }
        if panel.isShown { panel.close() }
        button.highlight(true)
        let y = button.isFlipped ? button.bounds.maxY + 5 : button.bounds.minY - 5
        menu.popUp(positioning: nil, at: NSPoint(x: button.bounds.minX, y: y), in: button)
        button.highlight(false)
    }

    @MainActor
    private func showPanel() {
        guard let button = item.button else { return }
        button.highlight(true)
        guard panel.show(under: button) else {
            // Nothing to show: don't leave the item highlighted with its session open.
            if panel.isShown { return }
            button.highlight(false)
            if #available(macOS 27, *) { item.expandedInterfaceSession?.cancel() }
            return
        }
    }

    /// macOS 26: the button's action toggles the panel by hand.
    @objc private func buttonClicked() {
        MainActor.assumeIsolated {
            if panel.isShown {
                panel.close()
            } else if Self.wantsMenu(NSApp.currentEvent) {
                showMenu()
            } else {
                showPanel()
            }
        }
    }
}

// MARK: - macOS 27 status-item session

@available(macOS 27, *)
extension StatusItemController: NSStatusItemExpandedInterfaceDelegate {
    func statusItem(_ statusItem: NSStatusItem, didBegin session: NSStatusItemExpandedInterfaceSession) {
        MainActor.assumeIsolated {
            if Self.wantsMenu(NSApp.currentEvent) {
                session.cancel()
                DispatchQueue.main.async { [weak self] in self?.showMenu() }
                return
            }
            showPanel()
        }
    }

    func statusItemDidEndExpandedInterfaceSession(_ statusItem: NSStatusItem, animated: Bool) {
        MainActor.assumeIsolated {
            if panel.isShown { panel.close() }
        }
    }
}
