import AppKit
import TinkerCore

/// Window Layout's menu: the "Arrange Window" submenu in the Tinker menu's Windows section, the
/// layouts in groups separated by dividers, each showing the key its shortcut has now. Built when
/// the Tinker menu opens, from static data and the saved bindings. It acts on the window the
/// person had in front before opening the menu: opening a status-item menu does not activate
/// Tinker, so the frontmost app is still theirs, and when it is Tinker (Settings is open) the toy
/// picks the topmost on-screen window of another app.
@MainActor
enum WindowLayoutMenu {
    /// Fills `menu` with one row per layout. A row runs what its shortcut runs (the shortcut's id
    /// is the layout's raw value), and holds the toy weakly: the menu outlives a switched-off toy.
    static func fill(_ menu: NSMenu, context: ToyMenuContext, toy: WindowLayoutToy) {
        var group: WindowLayoutAction.Group?
        for action in WindowLayoutAction.allCases {
            if let group, group != action.group { menu.addItem(.separator()) }
            group = action.group
            let item = context.item(action.menuTitle, shortcut: action.rawValue) { [weak toy] in
                toy?.apply(action, fromMenu: true)
            }
            item.image = NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
    }
}
