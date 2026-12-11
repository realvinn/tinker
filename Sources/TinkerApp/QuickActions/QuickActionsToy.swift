import AppKit
import SwiftUI
import TinkerCore

/// Quick Actions toy: eight one-press system switches (three toggles, five one-shot commands),
/// each reachable from the toy's own menu submenu and its own shortcut (declared unbound, so
/// nothing is claimed until the user picks a key). Nothing runs while it's just switched on: every
/// action reads or changes something only when picked, so `activate()`/`deactivate()` do nothing
/// and the toy costs nothing at rest.
///
/// Where it shows:
/// - the Tinker menu's "Quick Actions" submenu in Actions (`QuickActionsMenu`), whose three toggles show
///   a checkmark read fresh (CFPreferences, system appearance) every time it opens;
/// - the GlassHUD, only for a shortcut's surprises: a missing permission, Empty Trash with nothing
///   in it, and Clean Link's result — everything else is its own visible feedback;
/// - Settings, for a short description of each action and the Shortcuts section every declared
///   spec adds.
@MainActor
final class QuickActionsToy: NSObject, @preconcurrency Toy, @preconcurrency ToyMenuProviding,
                             @preconcurrency ToyViewProviding {
    nonisolated static let descriptor = ToyDescriptor(
        metadata: ToyMetadata(id: "quick-actions", name: "Quick Actions", symbol: "bolt.fill",
                              summary: "One-press system switches: appearance, Finder, the clipboard."),
        restCost: .idle,
        permissionRequirements: [.accessibility],
        shortcuts: QuickActionsAction.allCases.map { ToyShortcutSpec(id: $0.rawValue, title: $0.shortcutTitle) })
    var isEnabled = false

    /// Set by the shell; gates Paste as Plain Text and the Lock Screen fallback.
    var permissionGate: PermissionGate?

    private lazy var menu = QuickActionsMenu(toy: self)

    func activate() {}
    func deactivate() {}

    func handleShortcut(id: String) {
        guard let action = QuickActionsAction(rawValue: id) else { return }
        run(action)
    }

    func run(_ action: QuickActionsAction) {
        switch action {
        case .darkMode: QuickActionsDarkMode.toggle()
        case .hideDesktopIcons: QuickActionsFinderPrefs.toggleHideDesktopIcons {}
        case .showHiddenFiles: QuickActionsFinderPrefs.toggleShowHiddenFiles {}
        case .emptyTrash: QuickActionsTrash.run()
        case .lockScreen: QuickActionsLockScreen.run(permissionGate: permissionGate)
        case .sleepDisplays: QuickActionsSleepDisplays.run()
        case .pasteAsPlainText: QuickActionsPasteText.run(permissionGate: permissionGate)
        case .cleanLink: QuickActionsCleanLink.run()
        }
    }

    // MARK: ToyMenuProviding

    var menuGroup: MenuGroup { .actions }

    /// The toy's own name, as a submenu of its eight actions. A fresh menu per opening of the
    /// Tinker menu, filling itself as it opens so the toggles' checkmarks are read then.
    func menuRows(_ context: ToyMenuContext) -> [NSMenuItem] {
        [context.submenu(Self.descriptor.metadata.name, menu: menu.makeMenu(context: context))]
    }

    // MARK: ToyViewProviding

    func makeSettingsView() -> AnyView { AnyView(QuickActionsSettingsView()) }
}

// MARK: ToyStoredSettingsProviding

extension QuickActionsToy: ToyStoredSettingsProviding {
    /// The page lists the actions and reads no live state, so it shows the same while the toy is off.
    static func makeStoredSettingsView() -> AnyView { AnyView(QuickActionsSettingsView()) }
}
