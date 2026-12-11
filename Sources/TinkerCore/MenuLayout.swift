import Foundation

/// The sections of the status-bar menu, in the order they appear: what a day of use reaches for
/// first at the top, standing chores at the bottom. A group with nothing to show has no section.
/// UI-free: the app layer turns a section into a header and its rows.
public enum MenuGroup: String, CaseIterable, Sendable {
    case sound, screen, windows, text, power, system, actions
    /// Tinker's own tools (the Touch Bar editor). Drawn without a header, after the "Toys"
    /// submenu and before Settings, never among the toy sections.
    case tinker

    /// The section header; nil for `.tinker`, which has none.
    public var title: String? {
        switch self {
        case .sound: return "Sound"
        case .screen: return "Screen"
        case .windows: return "Windows"
        case .text: return "Text"
        case .power: return "Power"
        case .system: return "System"
        case .actions: return "Actions"
        case .tinker: return nil
        }
    }

    /// Position in the menu; lower is higher up.
    public var order: Int { Self.allCases.firstIndex(of: self) ?? Self.allCases.count }
}

/// Every toy id's home: the one list of which group a toy belongs to. A toy that only adopts
/// `ToyMenuCommand` (Clean Mode, Eject Helper, the Touch Bar editor) is placed in the menu by it;
/// a toy on `ToyMenuProviding` names its own group and must name the one listed here, because
/// Settings' sidebar and the menu's "Toys" switches are ordered by this table (`listOrder`), so
/// a toy sits in the same company everywhere. An id nobody listed lands in Actions, the group for
/// one-off commands.
public enum MenuPlacement {
    public static let fallback: MenuGroup = .actions

    private static let table: [String: MenuGroup] = [
        "sound-devices": .sound, "per-app-audio": .sound,
        "screen-tools": .screen,
        "always-on-top": .windows, "window-layout": .windows,
        "clipboard-history": .text, "dictation": .text,
        "keep-awake": .power, "clean-mode": .power,
        "quick-actions": .actions, "eject-helper": .actions, "auto-clicker": .actions,
        "touch-bar": .tinker,
        "quit-guard": .windows,
        "system-monitor": .system, "agent-usage": .system,
        "bluetooth-sleep": .power,
        "displays": .screen,
    ]

    /// The group for a toy id.
    public static func group(forToyID id: String) -> MenuGroup { table[id] ?? fallback }

    /// Toys in the order every list of them shows (Settings' sidebar, General's toy list, the
    /// menu's "Toys" switches): by group, in the menu's own group order, and within a group in the
    /// order given, which is registration order. With eighteen toys, a list in the order the toys
    /// happened to be written was a jumble; this keeps Window Layout next to Always On Top and the
    /// two sound toys together, as the menu does.
    public static func listOrder(_ descriptors: [ToyDescriptor]) -> [ToyDescriptor] {
        descriptors.enumerated()
            .sorted { (group(forToyID: $0.element.id).order, $0.offset) < (group(forToyID: $1.element.id).order, $1.offset) }
            .map(\.element)
    }
}

/// What one live toy puts in the menu. `Row` is whatever the app layer builds (NSMenuItems),
/// so the planning below stays testable without AppKit.
public struct MenuContribution<Row> {
    public let toyID: String
    public let group: MenuGroup
    /// Within a group, lower first; ties keep registration order. A toy that wants its rows ahead
    /// of the others' in a group ranks them lower: Displays' sliders lead Screen Tools' commands
    /// this way.
    public let rank: Int
    public let rows: [Row]
    public init(toyID: String, group: MenuGroup, rank: Int = 0, rows: [Row]) {
        self.toyID = toyID; self.group = group; self.rank = rank; self.rows = rows
    }
}

public struct MenuSection<Row> {
    public let group: MenuGroup
    public let rows: [Row]
}

/// One "active now" row: something a toy is doing that the user can stop with one click.
public struct MenuStatusContribution<Status> {
    public let toyID: String
    /// Lower first; ties keep registration order.
    public let rank: Int
    public let status: Status
    public init(toyID: String, rank: Int = 0, status: Status) {
        self.toyID = toyID; self.rank = rank; self.status = status
    }
}

public enum MenuPlan {
    /// Sections in menu order. `contributions` come in registration order (the manager's live
    /// toys), which breaks ties inside a group. A contribution with no rows adds nothing, and a
    /// group left with no rows has no section.
    public static func sections<Row>(_ contributions: [MenuContribution<Row>]) -> [MenuSection<Row>] {
        MenuGroup.allCases.compactMap { group in
            let rows = contributions.enumerated()
                .filter { $0.element.group == group && !$0.element.rows.isEmpty }
                .sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }
                .flatMap { $0.element.rows }
            return rows.isEmpty ? nil : MenuSection(group: group, rows: rows)
        }
    }

    /// The status area, top to bottom. Empty (so no area) when nothing is active.
    public static func statusOrder<Status>(_ contributions: [MenuStatusContribution<Status>]) -> [Status] {
        contributions.enumerated()
            .sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }
            .map { $0.element.status }
    }

    /// A title cut to `limit` characters with a middle ellipsis, so a long window title cannot
    /// make the menu as wide as the screen.
    public static func truncated(_ text: String, limit: Int = 48) -> String {
        guard limit > 1, text.count > limit else { return text }
        let front = limit / 2
        let back = limit - 1 - front
        return String(text.prefix(front)) + "…" + String(text.suffix(back))
    }

    /// "Safari — Inbox", or whichever half exists.
    public static func windowTitle(appName: String, title: String) -> String {
        let text = appName.isEmpty ? title : title.isEmpty ? appName : "\(appName) — \(title)"
        return truncated(text)
    }
}

/// A toy shortcut as a native menu item shows it: AppKit draws `NSMenuItem.keyEquivalent` plus
/// `keyEquivalentModifierMask` right-aligned in the system's own style, which `NSMenuItemBadge`
/// (a count of updates or alerts in a pill) cannot do. A key equivalent is a character, not a
/// key position, so the layout's character comes from the app layer.
public struct MenuKeyEquivalent: Equatable, Sendable {
    /// What goes in `keyEquivalent`: a lowercase character, or the private-use scalar AppKit
    /// reserves for an arrow or function key. Shift is never in it (an uppercase letter would
    /// imply ⇧): it is in `modifiers`.
    public let key: String
    public let modifiers: KeyCombo.Modifiers

    /// nil for a key a menu cannot show (media and keypad keys).
    /// - Parameter layoutCharacter: what the user's layout types on this key, when known.
    public static func make(for combo: KeyCombo, layoutCharacter: String?) -> MenuKeyEquivalent? {
        guard let key = key(forKeyCode: combo.keyCode, layoutCharacter: layoutCharacter) else { return nil }
        return MenuKeyEquivalent(key: key, modifiers: combo.modifiers)
    }

    private static func key(forKeyCode code: UInt16, layoutCharacter: String?) -> String? {
        if let special = special[code] { return special }
        let probe = KeyCombo(keyCode: code, modifiers: [])
        if probe.isFunctionKey, let name = KeyCombo.layoutIndependentName(forKeyCode: code),
           let number = Int(name.dropFirst()), (1...20).contains(number) {
            return scalar(UInt32(0xF704 + number - 1))   // NSF1FunctionKey ... NSF20FunctionKey
        }
        let character = layoutCharacter.flatMap { $0.count == 1 ? $0 : nil }
            ?? KeyCombo.ansiCharacter(forKeyCode: code).flatMap { $0.count == 1 ? $0 : nil }
        return character?.lowercased()
    }

    private static func scalar(_ value: UInt32) -> String {
        String(Character(Unicode.Scalar(value)!))
    }

    /// Keys whose key equivalent is not a printable character.
    private static let special: [UInt16: String] = [
        0x24: "\r", 0x30: "\t", 0x31: " ", 0x33: "\u{8}", 0x35: "\u{1B}", 0x4C: "\u{3}",
        0x7E: scalar(0xF700), 0x7D: scalar(0xF701), 0x7B: scalar(0xF702), 0x7C: scalar(0xF703),   // arrows
        0x75: scalar(0xF728),   // forward delete
        0x73: scalar(0xF729),   // home
        0x77: scalar(0xF72B),   // end
        0x74: scalar(0xF72C),   // page up
        0x79: scalar(0xF72D),   // page down
        0x72: scalar(0xF746),   // help
    ]
}
