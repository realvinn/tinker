import Combine
import Foundation

/// One row in the editor list. `Item` is a value type with no identity, so the editor
/// wraps it to keep selection stable across reorders and edits.
public struct EditorRow: Identifiable, Equatable {
    public let id: UUID
    public var item: Item

    public init(id: UUID = UUID(), item: Item) {
        self.id = id
        self.item = item
    }

    /// What the list shows: the widget's own label where it has one, else its type.
    ///
    /// Delegates to `WidgetRegistry`, the single source of truth for this label (its closure
    /// reproduces every payload-dependent case here exactly — see `WidgetRegistryTests`). An
    /// unrecognised type (no descriptor) falls back to echoing the wire type name, the same
    /// shape `unknown` uses today.
    public var displayName: String {
        guard let descriptor = WidgetRegistry.descriptor(for: item.type) else {
            return "⚠️ unknown: \(item.type.identifierSuffix)"
        }
        return descriptor.displayName(item)
    }
}

public enum SaveState: Equatable {
    case saved
    case unsaved
    case failed(String)
}

/// All of the editor's state and persistence, with no AppKit/SwiftUI dependency —
/// so it can be unit-tested headlessly.
@MainActor
public final class EditorModel: ObservableObject {
    @Published public var rows: [EditorRow] = []
    @Published public var selection: EditorRow.ID?
    @Published public private(set) var saveState: SaveState = .saved
    /// Set when items.json changed underneath us — we never clobber silently.
    @Published public private(set) var diskChangedExternally = false
    /// Set when the last load could not parse the config. While it is set, saving is refused:
    /// a failed load leaves `rows` empty, so an autosave would replace a bar the user spent
    /// real time on with whatever they happened to click next. `ConfigWriter` already protects
    /// the write path from a swallowed encode error; this is the same guarantee on the read
    /// side. Cleared only by `discardUnreadableConfig()` — an explicit, deliberate act.
    @Published public private(set) var loadFailed = false

    private let loader: ConfigLoader
    private var saveTask: Task<Void, Never>?
    private var lastWrittenData: Data?
    private var suppressSave = true
    /// The editor only edits items; the gesture block is carried through unchanged so a
    /// save never wipes the user's gesture bindings.
    private var gestures: GestureConfig = .default

    public var configPath: String { loader.fileURL.path }

    public init(loader: ConfigLoader = ConfigLoader()) {
        self.loader = loader
        loadFromDisk()
    }

    public var selectedRow: EditorRow? {
        guard let selection else { return nil }
        return rows.first { $0.id == selection }
    }

    /// Mutate the selected item in place. The binding-heavy inspector funnels through here.
    public func updateSelected(_ transform: (inout Item) -> Void) {
        guard let selection, let index = rows.firstIndex(where: { $0.id == selection }) else { return }
        transform(&rows[index].item)
        scheduleSave()
    }

    /// Mutate a specific row by id. Used by the preview's drag-to-resize, which adjusts two
    /// neighbouring items at once (not necessarily the selected one).
    public func updateItem(id: EditorRow.ID, _ transform: (inout Item) -> Void) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        transform(&rows[index].item)
        scheduleSave()
    }

    // MARK: - Palette

    /// Appends an item, choosing a sensible default alignment for its type.
    public func append(_ type: ItemType) {
        // Delegates to WidgetRegistry; an unrecognised type falls back to .center.
        let align = WidgetRegistry.descriptor(for: type)?.defaultAlign ?? .center
        // Fill-capable items default to filling (ratio weight 1); nowPlaying/visualizer keep
        // nil (their type default already fills at 2:1), and fixed widgets stay natural.
        let weight: Double? = (type.isFillCapable && type.defaultWeight == nil) ? 1 : nil
        let row = EditorRow(item: Item(type: type, align: align, weight: weight))
        rows.append(row)
        selection = row.id
        scheduleSave()
    }

    public func removeSelected() {
        guard let selection, let index = rows.firstIndex(where: { $0.id == selection }) else { return }
        rows.remove(at: index)
        // Select whatever slid into the removed slot, else the new last row.
        self.selection = rows.indices.contains(index) ? rows[index].id : rows.last?.id
        scheduleSave()
    }

    /// Same semantics as SwiftUI's `move(fromOffsets:toOffset:)`, reimplemented because
    /// that lives in SwiftUI and this type must stay AppKit/SwiftUI-free to remain testable.
    /// `destination` is an insertion index in the *original* array.
    public func move(from source: IndexSet, to destination: Int) {
        let moving = source.sorted().map { rows[$0] }
        // How many of the moved rows sit before the insertion point? Removing them
        // shifts the destination left by that many.
        let shift = source.filter { $0 < destination }.count
        var remaining = rows
        for index in source.sorted(by: >) { remaining.remove(at: index) }
        remaining.insert(contentsOf: moving, at: destination - shift)
        rows = remaining
        scheduleSave()
    }

    // MARK: - Disk

    public func loadFromDisk() {
        suppressSave = true
        defer { suppressSave = false }

        switch loader.loadBarConfig() {
        case .success(let config):
            rows = config.items.map { EditorRow(item: $0) }
            gestures = config.gestures
            loadFailed = false
            saveState = .saved
        case .failure:
            // A broken or missing config must not block the editor: start from empty and
            // say so, rather than silently presenting a bar the user never wrote. Saving stays
            // locked until the user explicitly discards the unreadable file, so editing here
            // cannot overwrite a bar we simply failed to parse.
            rows = []
            gestures = .default
            loadFailed = true
            saveState = .failed("could not read config — editing is disabled so it isn't overwritten")
        }
        lastWrittenData = try? Data(contentsOf: loader.fileURL)
        diskChangedExternally = false
        selection = rows.first?.id
    }

    /// Called by the file watcher. Only flags; never overwrites in-progress edits.
    /// Our own saves compare equal to `lastWrittenData`, so they don't raise the flag.
    public func noteDiskChanged() {
        guard let current = try? Data(contentsOf: loader.fileURL) else { return }
        if current != lastWrittenData {
            diskChangedExternally = true
        }
    }

    /// Abandons an unreadable config and starts from an empty bar. This is the only way out of
    /// `loadFailed`, and it is destructive on the next save — so it must come from an explicit
    /// user action, never from loading or editing.
    public func discardUnreadableConfig() {
        guard loadFailed else { return }
        loadFailed = false
        rows = []
        gestures = .default
        saveState = .unsaved
    }

    private func scheduleSave() {
        guard !suppressSave, !loadFailed else { return }
        saveState = .unsaved
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            // Debounce: coalesce keystrokes into one atomic write.
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    public func saveNow() {
        // Public, so it can be reached from a save button or a window close — the read-side
        // guard has to live here too, not only in scheduleSave().
        guard !loadFailed else { return }
        let config = BarConfig(items: rows.map(\.item), gestures: gestures)
        do {
            try writeBarConfigAtomically(config, to: loader.fileURL)
            // Re-encode to record exactly what landed on disk, so the watcher's callback
            // recognises this write as our own rather than an external edit.
            lastWrittenData = try encodeBarConfig(config)
            diskChangedExternally = false
            saveState = .saved
        } catch {
            // The config on disk is untouched: writeConfigAtomically encodes before it
            // writes anything.
            saveState = .failed(error.localizedDescription)
        }
    }
}
