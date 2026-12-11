import Foundation

/// The picker's search, kept fast across keystrokes. `ClipboardHistory.search` folds every item's
/// text (case and accents) and scans it with `String.contains` on every call, and the picker calls
/// it two or three times per key (the list, the selection fix-up, the key handler): measured here
/// at about 35 ms of scanning for 500 items of 2 KB, a second or so at the 20 000-character cap.
/// This index folds each item once, keeps the result as UTF-8 bytes, and scans those with `memmem`.
///
/// Same answers as `ClipboardHistory.search` (every word must match, case and accents ignored,
/// pinned first); that stays the reference and the tests compare the two. Both sides are put in
/// canonical composed form, since a byte search does not see that "é" can be written two ways.
///
/// An item's searchable text can change only through its source app (a re-copy updates it), so an
/// entry is keyed by id and source name, and each call keeps entries for the items now in the list
/// only. Main thread, one index per picker; `reset` when the picker opens.
public final class ClipboardSearchIndex {
    private struct Entry {
        var sourceName: String?
        var haystack: [UInt8]
    }

    private var entries: [UUID: Entry] = [:]

    public init() {}

    /// Forgets every folded text, for when the picker is shown again.
    public func reset() { entries.removeAll() }

    /// `history.search(query)`, from the cached folds.
    public func search(_ query: String, in history: ClipboardHistory) -> [ClipboardItem] {
        let terms = ClipboardHistory.terms(query).map { Array(Self.canonical($0).utf8) }
        let ordered = history.ordered
        guard !terms.isEmpty else { return ordered }

        var current: [UUID: Entry] = [:]
        current.reserveCapacity(ordered.count)
        var matches: [ClipboardItem] = []
        for item in ordered {
            let entry: Entry
            if let known = entries[item.id], known.sourceName == item.sourceName {
                entry = known
            } else {
                let folded = Self.canonical(ClipboardHistory.fold(item.searchableText))
                entry = Entry(sourceName: item.sourceName, haystack: Array(folded.utf8))
            }
            current[item.id] = entry
            if Self.contains(entry.haystack, everyTerm: terms) { matches.append(item) }
        }
        entries = current
        return matches
    }

    private static func canonical(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping
    }

    private static func contains(_ haystack: [UInt8], everyTerm terms: [[UInt8]]) -> Bool {
        haystack.withUnsafeBufferPointer { h in
            terms.allSatisfy { term in
                guard term.count <= h.count, let base = h.baseAddress else { return false }
                return term.withUnsafeBufferPointer { t in
                    memmem(base, h.count, t.baseAddress!, t.count) != nil
                }
            }
        }
    }
}
