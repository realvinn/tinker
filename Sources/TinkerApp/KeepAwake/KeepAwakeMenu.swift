import AppKit
import TinkerCore

/// Keep Awake's menu: the Tinker menu's "Keep Awake" submenu, which the panel's Keep Awake tile
/// pops as well. Each menu refills itself as it opens (`menuNeedsUpdate`), so the time left and
/// the running apps are current without a timer, and the running-apps list (with its icons) is
/// only built when that submenu opens.
///
/// It keeps the engine weakly: the menus it hands out can outlive the toy by a moment (the Tinker
/// menu is rebuilt after a toy switches off), and then they just come up empty.
@MainActor
final class KeepAwakeMenu: NSObject, NSMenuDelegate {
    private weak var engine: KeepAwakeEngine?
    /// The delegate of every "While an App Is Running" submenu.
    private let apps: RunningAppsMenu

    init(engine: KeepAwakeEngine) {
        self.engine = engine
        apps = RunningAppsMenu(engine: engine)
        super.init()
        apps.target = self
    }

    /// An empty menu that fills itself each time it opens.
    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: KeepAwakeToy.descriptor.metadata.name)
        menu.autoenablesItems = false
        menu.delegate = self
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let engine else { return }
        let now = Date()
        let settings = engine.settings.load()
        let policy = engine.policy
        let current = policy.session?.request

        if let session = policy.session {
            let status = NSMenuItem(title: KeepAwakeText.status(session, state: policy.state, now: now,
                                                                calendar: .current, time: KeepAwakeClock.time),
                                    action: nil, keyEquivalent: "")
            status.isEnabled = false
            menu.addItem(status)
            menu.addItem(item("Stop Keeping Awake", #selector(stop(_:))))
            menu.addItem(.separator())
        }

        for choice in KeepAwakeChoice.all {
            // A custom duration equal to a preset would just repeat that row.
            if choice == .custom, settings.customIsPreset { continue }
            let request = settings.request(for: choice)
            let row = item(KeepAwakeText.title(request, now: now, calendar: .current, time: KeepAwakeClock.time),
                           #selector(start(_:)))
            row.representedObject = request
            row.state = request == current ? .on : .off
            menu.addItem(row)
        }

        let appsItem = NSMenuItem(title: "While an App Is Running", action: nil, keyEquivalent: "")
        let appsMenu = NSMenu(title: appsItem.title)
        appsMenu.autoenablesItems = false
        appsMenu.delegate = apps
        appsItem.submenu = appsMenu
        appsItem.state = policy.session?.app != nil ? .on : .off
        menu.addItem(appsItem)

        menu.addItem(.separator())
        let display = item("Keep Display On", #selector(toggleDisplay(_:)))
        display.state = policy.options.scope == .display ? .on : .off
        menu.addItem(display)
        let power = item("Only on Power Adapter", #selector(toggleOnlyOnPower(_:)))
        power.state = policy.options.onlyOnPower ? .on : .off
        menu.addItem(power)
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    // MARK: Actions

    @objc func start(_ sender: NSMenuItem) {
        guard let request = sender.representedObject as? KeepAwakeRequest else { return }
        engine?.start(request, origin: .menu)
    }

    @objc private func stop(_ sender: NSMenuItem) {
        engine?.stop(origin: .menu)
    }

    @objc private func toggleDisplay(_ sender: NSMenuItem) {
        guard let engine else { return }
        engine.setScope(engine.policy.options.scope == .display ? .system : .display)
    }

    @objc private func toggleOnlyOnPower(_ sender: NSMenuItem) {
        guard let engine else { return }
        engine.setOnlyOnPower(!engine.policy.options.onlyOnPower)
    }
}

/// The apps a "while an app is running" session can wait on: those in the Dock right now
/// (regular apps, not Tinker), one per app, named and iconed as the Dock shows them. Read when a
/// menu asks, never kept.
struct KeepAwakeRunningApp {
    let app: KeepAwakeApp
    /// 16 pt, for a menu row.
    let icon: NSImage?

    @MainActor
    static func current() -> [KeepAwakeRunningApp] {
        let own = ProcessInfo.processInfo.processIdentifier
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != own && !$0.isTerminated }
            .sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }
            // One row per app: a second instance ends the session at the same time as the first.
            .filter { app in app.bundleIdentifier.map { seen.insert($0).inserted } ?? true }
            .map { running in
                let name = running.localizedName ?? running.bundleIdentifier ?? "pid \(running.processIdentifier)"
                let icon = running.icon?.copy() as? NSImage
                icon?.size = NSSize(width: 16, height: 16)
                return KeepAwakeRunningApp(
                    app: KeepAwakeApp(name: name, bundleID: running.bundleIdentifier, pid: running.processIdentifier),
                    icon: icon)
            }
    }
}

/// Fills "While an App Is Running" with `KeepAwakeRunningApp.current()`. Picking one starts a
/// session that ends when its last instance quits.
@MainActor
private final class RunningAppsMenu: NSObject, NSMenuDelegate {
    private weak var engine: KeepAwakeEngine?
    /// Owns the rows' action. Set once, right after init.
    weak var target: KeepAwakeMenu?

    init(engine: KeepAwakeEngine) {
        self.engine = engine
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let watched = engine?.policy.session?.app
        let apps = KeepAwakeRunningApp.current()
        for running in apps {
            let app = running.app
            let row = NSMenuItem(title: app.name, action: #selector(KeepAwakeMenu.start(_:)), keyEquivalent: "")
            row.target = target
            row.representedObject = KeepAwakeRequest.whileRunning(app)
            row.state = watched?.matches(bundleID: app.bundleID, pid: app.pid) == true ? .on : .off
            row.image = running.icon
            menu.addItem(row)
        }
        if apps.isEmpty {
            let none = NSMenuItem(title: "No Apps Running", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
    }
}
