import AppKit
import TinkerCore

/// Clipboard History's submenu in the Tinker menu's Text section: the ten latest items (a click
/// copies one), then Pause and Clear. "Show Clipboard History" is its own row above the submenu
/// (`ClipboardHistoryToy.menuRows`), where it can show its key. The submenu refills itself each
/// time it opens (`menuNeedsUpdate`), so the items are never stale and nothing is rebuilt as
/// copies arrive. Items target this object, which the toy holds (menu targets are weak) and which
/// holds the toy weakly.
@MainActor
final class ClipboardMenu: NSObject, NSMenuDelegate {
    private weak var toy: ClipboardHistoryToy?
    /// How many recent items the menu lists.
    static let recentCount = 10

    init(toy: ClipboardHistoryToy) { self.toy = toy }

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: ClipboardHistoryToy.descriptor.metadata.name)
        menu.autoenablesItems = false
        menu.delegate = self
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let toy, let model = toy.model else { return }
        toy.refreshAccess()

        let recent = model.history.recent(Self.recentCount)
        if recent.isEmpty {
            let empty = add(menu, ClipboardText.emptyMenu(access: model.access, paused: model.isPaused), nil)
            empty.isEnabled = false
        } else {
            for item in recent {
                let row = add(menu, item.menuTitle(limit: 48), #selector(copyItem(_:)))
                row.representedObject = item.id.uuidString
                row.toolTip = item.title(limit: 400)
                if item.pinned { row.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pinned") }
            }
        }

        menu.addItem(.separator())
        add(menu, model.isPaused ? "Resume Recording" : "Pause Recording", #selector(togglePause))
        let clear = add(menu, "Clear History…", #selector(clearHistory))
        clear.isEnabled = !model.history.isEmpty
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func togglePause() { toy?.togglePaused() }
    @objc private func clearHistory() { toy?.confirmClear() }

    @objc private func copyItem(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let id = UUID(uuidString: raw) else { return }
        toy?.copy(id: id)
    }
}
