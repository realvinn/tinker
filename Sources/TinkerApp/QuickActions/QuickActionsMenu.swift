import AppKit
import TinkerCore

/// Quick Actions' menu: the toy's own submenu, opened by its "Quick Actions" row in the
/// Tinker menu. Refills itself every time it opens (`menuNeedsUpdate`), so the three toggles'
/// checkmarks are never stale — each read fresh from CFPreferences and the system appearance
/// (`QuickActionsFinderPrefs.readState()`), no subprocess and nothing kept between opens.
@MainActor
final class QuickActionsMenu: NSObject, NSMenuDelegate {
    private weak var toy: QuickActionsToy?
    /// The Tinker menu's context from the latest build, for the keys bound to each action.
    private var context: ToyMenuContext?

    init(toy: QuickActionsToy) {
        self.toy = toy
    }

    /// An empty menu that fills itself each time it opens, showing each action's bound key (read
    /// through `context`, so a key bound while the Tinker menu is closed shows the next time).
    func makeMenu(context: ToyMenuContext) -> NSMenu {
        self.context = context
        let menu = NSMenu(title: QuickActionsToy.descriptor.metadata.name)
        menu.autoenablesItems = false
        menu.delegate = self
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let state = QuickActionsFinderPrefs.readState()
        for action in QuickActionsAction.allCases {
            let item = NSMenuItem(title: action.menuTitle, action: #selector(run(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action.rawValue
            if action.isToggle { item.state = state.isOn(action) ? .on : .off }
            context?.apply(shortcut: action.rawValue, to: item)
            menu.addItem(item)
        }
    }

    @objc private func run(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let action = QuickActionsAction(rawValue: raw) else { return }
        toy?.run(action)
    }
}
