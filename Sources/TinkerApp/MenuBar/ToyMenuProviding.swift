import AppKit
import TinkerCore

/// How a live toy shows up in the status-bar menu. The menu is built from scratch every time it
/// opens (`StatusItemController.menuNeedsUpdate`), so a toy answers from the state it already has:
/// no timers, no rebuild callbacks, nothing kept between opens.
///
/// A toy supplies
/// - `menuGroup`: the section it sits in (Sound, Screen, Windows, Text, Power, System, Actions);
/// - `menuRows(_:)`: its rows, fresh `NSMenuItem`s each call;
/// - `menuStatuses(_:)`: zero or more "active now" rows for the area at the very top of the menu,
///   each with a one-click stop or undo ("Awake until 15:40 — click to stop"). Present only while
///   the thing is happening. While any toy has one, the wrench in the menu bar gets a dot. A row
///   for something the toy cannot do until the user changes a setting ("… — click to fix") opens
///   Settings on the toy's own page (`SettingsWindowController.show(toyID:)`, handed to the toy by
///   the shell as a closure), never the Settings window wherever it happened to be.
///
/// Rules for rows:
/// - Name a row for what it does ("Pin Front Window") or after the toy ("Keep Awake ▸" for a
///   submenu). Never "Settings"-style dodge names, and never put a key in a title: pass the
///   shortcut's id to `ToyMenuContext` and the menu draws the user's current key right-aligned,
///   as a native menu does.
/// - A row's action must be the same code path as the shortcut it advertises, because the key can
///   also be pressed while the menu is open.
/// - Targets are weak and closures live as long as the menu does, so capture the toy weakly:
///   a switched-off toy must be freed (`ToyManager.onLeak` reports one that is not). Rows go
///   stale after a toy is switched off until the menu next opens; a weak closure then does nothing.
/// - A row must not call into HAL, Accessibility of another app, or do file IO: it is built on the
///   main thread while the menu opens. Read what the toy already published.
/// - Tell the menu that a status row appeared or went away with `ToyMenuState.changed()`.
/// - A toy whose rows show live numbers (System Monitor) may take `menuWillOpen()` / `menuDidClose()`
///   to start and stop whatever feeds them: the first when the Tinker menu opens, the second when it
///   closes, so the work runs only while the menu is on screen. Both default to nothing.
///
/// ## Migrating from `ToyMenuCommand`
/// A toy that adopts only `ToyMenuCommand` gets one plain row, in the group the id-to-group table
/// in `MenuPlacement` (TinkerCore/MenuLayout.swift) names for its toy id. To move to this
/// protocol:
/// 1. Replace `ToyMenuCommand` in the class declaration with `ToyMenuProviding` and delete
///    `menuCommandTitle` and `runMenuCommand()`.
///    (If both are adopted this protocol wins and the command is not shown twice.)
/// 2. Add `var menuGroup: MenuGroup { .text }` (the group the table had for it, or a better one).
/// 3. Return the row from `menuRows(_:)`:
///    `[context.item("Show Clipboard History", shortcut: "show") { [weak self] in self?.showPicker() }]`
///    where `"show"` is the id of the `ToyShortcutSpec` that does the same thing (nil for none),
///    and a submenu row is `context.submenu("Arrange Window") { menu in ... }`.
/// 4. If something is running that the user can stop, also return it from `menuStatuses(_:)`:
///    `[context.status("Dictating — click to finish", shortcut: "toggle") { [weak self] in self?.finish() }]`,
///    and call `ToyMenuState.changed()` whenever that state starts or stops.
/// 5. If the toy has no Settings page of its own, the pane's fallback button used `runMenuCommand`.
///    Keep `ToyMenuCommand` for such a toy, or give it a `ToyStoredSettingsProviding` page.
/// 6. Drop any `onStateChanged`-style callback whose only job was to make the shell rebuild the menu.
///
/// Toys with a single always-the-same command (Clean Mode, Eject Helper, the Touch Bar editor)
/// are fine on `ToyMenuCommand` for good: the bridge exists for them.
protocol ToyMenuProviding: AnyObject {
    var menuGroup: MenuGroup { get }
    /// Within the group: lower first, ties in registration order. Default 0.
    var menuRank: Int { get }
    func menuRows(_ context: ToyMenuContext) -> [NSMenuItem]
    func menuStatuses(_ context: ToyMenuContext) -> [ToyMenuStatus]
    /// The Tinker menu is about to show (after `menuRows`). Default: nothing.
    func menuWillOpen()
    /// The Tinker menu closed. Default: nothing.
    func menuDidClose()
}

extension ToyMenuProviding {
    var menuRank: Int { 0 }
    func menuStatuses(_ context: ToyMenuContext) -> [ToyMenuStatus] { [] }
    func menuWillOpen() {}
    func menuDidClose() {}
}

/// An "active now" row with its one-click stop (or, for a blocked toy, its one-click way to the
/// page that fixes it).
struct ToyMenuStatus {
    let title: String
    /// The shortcut that does the same as `stop`, drawn as its key. Nil for none.
    var shortcutID: String?
    /// Among status rows: lower first, ties in registration order.
    var rank = 0
    /// What a click does: stop, undo, resume, or open the page that fixes it. Capture the toy weakly.
    let stop: () -> Void
}

/// Posted (on the main thread) when a toy's status rows may have changed, so the menu-bar icon
/// can show or drop its active dot. The menu itself needs no such call: it reads state on open.
enum ToyMenuState {
    static let didChange = Notification.Name("dev.tinker.menu.stateChanged")
    @MainActor
    static func changed() { NotificationCenter.default.post(name: didChange, object: nil) }
}

/// What a toy's menu code needs from the shell: a way to build rows that show the user's
/// current key for a shortcut.
struct ToyMenuContext {
    /// The toy's current key for one of its shortcut ids, nil when unbound.
    let binding: (String) -> KeyCombo?

    /// A row that runs `action`. `shortcut` is the id of the toy shortcut that does the same.
    func item(_ title: String, shortcut: String? = nil, checked: Bool = false,
              action: @escaping () -> Void) -> NSMenuItem {
        let item = MenuAction.item(title: title, handler: action)
        if checked { item.state = .on }
        apply(shortcut: shortcut, to: item)
        return item
    }

    /// A row that opens a submenu `fill` populates now (it is built when the menu opens, from
    /// state the toy already has). A submenu parent cannot show a key, so it takes no shortcut.
    func submenu(_ title: String, fill: (NSMenu) -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        fill(menu)
        item.submenu = menu
        return item
    }

    /// A row that opens a submenu the toy's own delegate fills as it opens (for state that is only
    /// current then, like the time left or the running apps).
    func submenu(_ title: String, menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    /// A status row.
    func status(_ title: String, shortcut: String? = nil, rank: Int = 0,
                stop: @escaping () -> Void) -> ToyMenuStatus {
        ToyMenuStatus(title: title, shortcutID: shortcut, rank: rank, stop: stop)
    }

    /// A greyed explanatory row ("No microphones").
    func placeholder(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    /// Draws the shortcut's current key as the item's key equivalent, right-aligned like a native
    /// menu's. `NSMenuItemBadge` is for counts of updates or alerts, not keys. It is display plus a
    /// harmless fallback: Tinker's global hotkey is registered with the system, which takes the
    /// key press before the menu sees it, and both would run the same command anyway.
    func apply(shortcut id: String?, to item: NSMenuItem) {
        guard let id, let combo = binding(id) else { return }
        MenuKeyHint.apply(combo, to: item)
    }
}

enum MenuKeyHint {
    static func apply(_ combo: KeyCombo, to item: NSMenuItem) {
        guard let equivalent = MenuKeyEquivalent.make(
            for: combo, layoutCharacter: KeyCombo.layoutCharacter(forKeyCode: combo.keyCode))
        else { return }
        item.keyEquivalent = equivalent.key
        var flags: NSEvent.ModifierFlags = []
        if equivalent.modifiers.contains(.command) { flags.insert(.command) }
        if equivalent.modifiers.contains(.option) { flags.insert(.option) }
        if equivalent.modifiers.contains(.control) { flags.insert(.control) }
        if equivalent.modifiers.contains(.shift) { flags.insert(.shift) }
        item.keyEquivalentModifierMask = flags
    }
}

/// Runs a closure for a menu item. A menu item's target is weak, so the item keeps its own
/// action object alive through `representedObject`.
final class MenuAction: NSObject {
    private let handler: () -> Void
    private init(_ handler: @escaping () -> Void) { self.handler = handler }

    @objc private func run(_ sender: Any?) { handler() }

    static func item(title: String, handler: @escaping () -> Void) -> NSMenuItem {
        let action = MenuAction(handler)
        let item = NSMenuItem(title: title, action: #selector(run(_:)), keyEquivalent: "")
        item.target = action
        item.representedObject = action
        return item
    }
}
