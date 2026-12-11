import AppKit

/// Tinker's main menu, for while it is a regular app: a Settings, Touch Bar editor, Eject Helper or
/// Clean Mode window is open (`ActivationPolicyCoordinator`). Without one the menu bar was empty
/// then: ⌘W, ⌘Q and ⌘, did nothing, and no text field took ⌘C, ⌘V, ⌘X, ⌘A or ⌘Z, because
/// AppKit's field editor gets those from the Edit menu's items (the Port Manager's search, Keep
/// Awake's minutes, Auto Clicker's interval, every field of the Touch Bar editor).
///
/// Installed only while Tinker is regular, never as an accessory app: then there is no menu bar to
/// show it in, and a ⌘Q typed at one of its floating panels must not quit Tinker.
@MainActor
enum MainMenu {
    /// Kept for the menu's lifetime: a menu item holds its target weakly.
    private static var actions: Actions?

    static func make(openSettings: @escaping () -> Void) -> NSMenu {
        let actions = Actions(openSettings: openSettings)
        Self.actions = actions
        let main = NSMenu()

        let app = submenu(of: main, title: "Tinker")
        app.addItem(withTitle: "About Tinker", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        let settings = app.addItem(withTitle: "Settings…", action: #selector(Actions.openSettings(_:)), keyEquivalent: ",")
        settings.target = actions
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Tinker", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Tinker", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = submenu(of: main, title: "File")
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        // Sent to the first responder (no target): the focused field or text view acts.
        let edit = submenu(of: main, title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let window = submenu(of: main, title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        window.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        return main
    }

    /// The Window menu, for `NSApp.windowsMenu` (AppKit lists the open windows in it).
    static func windowsMenu(of main: NSMenu) -> NSMenu? { main.items.last?.submenu }

    private static func submenu(of main: NSMenu, title: String) -> NSMenu {
        let menu = NSMenu(title: title)
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        main.addItem(item)
        return menu
    }

    private final class Actions: NSObject {
        let settings: () -> Void
        init(openSettings: @escaping () -> Void) { settings = openSettings }
        @objc func openSettings(_ sender: Any?) { settings() }
    }
}
