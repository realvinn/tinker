import Foundation

/// A toy's recommended keys: what its Settings page's "Use Recommended Shortcuts" button binds.
/// A new toy declares its shortcuts with no default key, so switching it on claims nothing; this
/// is the one click that makes a toy which is useless without keys (Window Layout, Dictation,
/// Clipboard History's picker) usable. One implementation for every toy, so the button behaves
/// the same on each page: it binds what it can through `ToyManager.setBinding` (the same checks
/// the Shortcuts section makes), leaves alone a key another Tinker shortcut has, and says which.
public struct ShortcutPreset: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public let shortcutId: String
        public let key: KeyCombo
        public init(shortcutId: String, key: KeyCombo) {
            self.shortcutId = shortcutId; self.key = key
        }
    }

    public let toyId: String
    public let entries: [Entry]

    public init(toyId: String, entries: [Entry]) {
        self.toyId = toyId; self.entries = entries
    }

    private func ref(_ entry: Entry) -> ShortcutRef { ShortcutRef(toyId: toyId, shortcutId: entry.shortcutId) }

    /// True when every entry already has its recommended key: the button has nothing to do. Reads
    /// the manager's bindings, which are observable, so a SwiftUI view that calls this in its body
    /// redraws when any shortcut is rebound, here or in the Shortcuts section below it.
    public func isApplied(in manager: ToyManager) -> Bool {
        entries.allSatisfy { manager.binding(for: ref($0)) == $0.key }
    }

    /// One entry the manager refused, and why.
    public struct Refused: Equatable, Sendable {
        public let entry: Entry
        public let refusal: ShortcutRefusal
    }

    public struct Outcome: Equatable, Sendable {
        /// How many entries have their recommended key now, those that already had it included.
        public let bound: Int
        public let refused: [Refused]
        public var hasConflicts: Bool { !refused.isEmpty }
    }

    /// Binds every entry it can and reports the rest. A key one of this toy's own shortcuts holds
    /// that the preset wants for another of them is freed first, or the two would refuse each
    /// other (a half someone bound to the preset's key for a third). A key another toy's shortcut
    /// has is never taken from it.
    @discardableResult
    public func apply(to manager: ToyManager) -> Outcome {
        let wanted = Set(entries.map(\.key))
        for entry in entries {
            if let current = manager.binding(for: ref(entry)), current != entry.key, wanted.contains(current) {
                manager.setBinding(nil, for: ref(entry))
            }
        }
        var bound = 0
        var refused: [Refused] = []
        for entry in entries {
            if let refusal = manager.setBinding(entry.key, for: ref(entry)) {
                refused.append(Refused(entry: entry, refusal: refusal))
            } else {
                bound += 1
            }
        }
        return Outcome(bound: bound, refused: refused)
    }

    /// The line Settings shows after the button was used: how many were set, then each shortcut
    /// that was left alone and whose key it is ("Right half (⌃⌥→ is the shortcut for Always On
    /// Top › Pin front window)"). `label` prints a key; the app passes the keyboard layout's own
    /// labels.
    public func report(_ outcome: Outcome, in manager: ToyManager,
                       label: (KeyCombo) -> String = { $0.displayString }) -> String {
        var text: String
        switch outcome.bound {
        case 0: text = "Set no shortcuts."
        case 1: text = "Set 1 shortcut."
        default: text = "Set \(outcome.bound) shortcuts."
        }
        guard outcome.hasConflicts else { return text }
        let items = outcome.refused.map { refused -> String in
            let title = manager.shortcutSpec(ref(refused.entry))?.title ?? refused.entry.shortcutId
            switch refused.refusal {
            case .taken(let key, by: let owner):
                let spec = manager.shortcutSpec(owner)?.title ?? owner.shortcutId
                let toy = owner.toyId == toyId ? nil : (manager.descriptor(id: owner.toyId)?.metadata.name ?? owner.toyId)
                return "\(title) (\(label(key)) is the shortcut for \(toy.map { "\($0) › \(spec)" } ?? spec))"
            case .needsModifier(let key):
                return "\(title) (\(label(key)) needs ⌘, ⌥ or ⌃)"
            case .unknownShortcut:
                return "\(title) (not a shortcut of this toy)"
            case .fixed:
                return "\(title) (its key is fixed)"
            }
        }
        text += " Left alone: " + items.joined(separator: "; ") + ". Clear the key there, or record your own below."
        return text
    }
}
