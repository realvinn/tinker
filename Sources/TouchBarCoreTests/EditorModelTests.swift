import Foundation
import TouchBarCore

@MainActor
func runEditorModelTests() {
    suite("EditorModel")

    func freshLoader() -> (ConfigLoader, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mytouchbar-editor-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (ConfigLoader(directory: dir), dir)
    }

    func itemsOnDisk(_ loader: ConfigLoader) -> [Item]? {
        (try? Data(contentsOf: loader.fileURL)).flatMap { try? parseConfig($0) }
    }

    // Loads an existing config
    do {
        let (loader, dir) = freshLoader()
        defer { try? FileManager.default.removeItem(at: dir) }
        try? writeConfigAtomically([Item(type: .battery, align: .right), Item(type: .escape)], to: loader.fileURL)

        let model = EditorModel(loader: loader)
        expect(model.rows.count == 2, "loads existing config into rows")
        expect(model.rows.first?.item.type == .battery, "preserves order on load")
        expect(model.selection == model.rows.first?.id, "selects the first row on load")
        expect(model.saveState == .saved, "starts in saved state")
    }

    // A missing/broken config yields an empty, usable editor rather than a crash
    do {
        let (loader, dir) = freshLoader()
        defer { try? FileManager.default.removeItem(at: dir) }
        try? Data("{ not json".utf8).write(to: loader.fileURL)

        let model = EditorModel(loader: loader)
        expect(model.rows.isEmpty, "broken config -> empty row list")
        if case .failed = model.saveState { expect(true, "broken config -> failed save state") }
        else { expect(false, "broken config -> failed save state", "got \(model.saveState)") }
        expect(model.selection == nil, "broken config -> no selection")
    }

    // Loading must not immediately re-save (that would clobber a file we failed to parse)
    do {
        let (loader, dir) = freshLoader()
        defer { try? FileManager.default.removeItem(at: dir) }
        let broken = Data("{ not json".utf8)
        try? broken.write(to: loader.fileURL)

        _ = EditorModel(loader: loader)
        let after = try? Data(contentsOf: loader.fileURL)
        expect(after == broken, "constructing the editor does not overwrite an unparseable config")
    }

    // Append picks sensible default alignments and selects the new row
    do {
        let (loader, dir) = freshLoader()
        defer { try? FileManager.default.removeItem(at: dir) }
        try? writeConfigAtomically([], to: loader.fileURL)
        let model = EditorModel(loader: loader)

        model.append(.button(title: "hi"))
        expect(model.rows.count == 1, "append adds a row")
        expect(model.selection == model.rows.last?.id, "append selects the new row")
        expect(model.rows[0].item.align == .center, "button defaults to center")

        model.append(.battery)
        expect(model.rows[1].item.align == .right, "battery defaults to right")

        model.append(.clock(format: "HH:mm"))
        expect(model.rows[2].item.align == .right, "clock defaults to right")

        model.append(.escape)
        expect(model.rows[3].item.align == .left, "escape defaults to left")

        expect(model.saveState == .unsaved, "append marks unsaved (save is debounced)")
    }

    // saveNow writes a config that parses back identically
    do {
        let (loader, dir) = freshLoader()
        defer { try? FileManager.default.removeItem(at: dir) }
        try? writeConfigAtomically([], to: loader.fileURL)
        let model = EditorModel(loader: loader)

        model.append(.button(title: "☀︎−"))
        model.updateSelected { $0 = $0.with(tap: .hidKey(.brightnessDown)) }
        model.append(.battery)
        model.saveNow()

        expect(model.saveState == .saved, "saveNow -> saved state")
        let onDisk = itemsOnDisk(loader)
        expect(onDisk?.count == 2, "saveNow persists both items")
        expect(onDisk?.first?.type == .button(title: "☀︎−"), "persists the edited title")
        expect(onDisk?.first?.tap == .hidKey(.brightnessDown), "persists the tap action")
        expect(onDisk == model.rows.map(\.item), "on-disk config equals in-memory rows")
    }

    // Reorder is persisted in list order
    do {
        let (loader, dir) = freshLoader()
        defer { try? FileManager.default.removeItem(at: dir) }
        try? writeConfigAtomically(
            [Item(type: .button(title: "a")), Item(type: .button(title: "b"))],
            to: loader.fileURL)
        let model = EditorModel(loader: loader)

        model.move(from: IndexSet(integer: 1), to: 0)
        model.saveNow()
        expect(itemsOnDisk(loader)?.first?.type == .button(title: "b"), "reorder is persisted")
    }

    // `move` is hand-rolled (SwiftUI's version isn't available in Core), so pin its
    // semantics: `destination` is an insertion index into the ORIGINAL array.
    do {
        func model(_ titles: [String]) -> EditorModel {
            let (loader, dir) = freshLoader()
            _ = dir
            try? writeConfigAtomically(titles.map { Item(type: .button(title: $0)) }, to: loader.fileURL)
            return EditorModel(loader: loader)
        }
        func titles(_ m: EditorModel) -> [String] { m.rows.map(\.displayName) }

        let backward = model(["a", "b", "c", "d"])
        backward.move(from: IndexSet(integer: 2), to: 0)      // move "c" to the front
        expect(titles(backward) == ["c", "a", "b", "d"], "move backward", titles(backward).joined(separator: ","))

        let forward = model(["a", "b", "c", "d"])
        forward.move(from: IndexSet(integer: 0), to: 3)       // move "a" before "d"
        expect(titles(forward) == ["b", "c", "a", "d"], "move forward", titles(forward).joined(separator: ","))

        let toEnd = model(["a", "b", "c"])
        toEnd.move(from: IndexSet(integer: 0), to: 3)         // move "a" to the very end
        expect(titles(toEnd) == ["b", "c", "a"], "move to end", titles(toEnd).joined(separator: ","))

        let multi = model(["a", "b", "c", "d"])
        multi.move(from: IndexSet([0, 2]), to: 4)             // move "a" and "c" to the end
        expect(titles(multi) == ["b", "d", "a", "c"], "move multiple", titles(multi).joined(separator: ","))

        let noop = model(["a", "b", "c"])
        noop.move(from: IndexSet(integer: 1), to: 1)          // move "b" onto itself
        expect(titles(noop) == ["a", "b", "c"], "move onto self is a no-op", titles(noop).joined(separator: ","))
    }

    // Remove drops the selected row and reselects sensibly
    do {
        let (loader, dir) = freshLoader()
        defer { try? FileManager.default.removeItem(at: dir) }
        try? writeConfigAtomically(
            [Item(type: .button(title: "a")),
             Item(type: .button(title: "b")),
             Item(type: .button(title: "c"))],
            to: loader.fileURL)
        let model = EditorModel(loader: loader)

        model.selection = model.rows[1].id      // select "b"
        model.removeSelected()
        expect(model.rows.map(\.displayName) == ["a", "c"], "removes the selected row")
        expect(model.selectedRow?.displayName == "c", "reselects the row that slid into place")

        model.selection = model.rows.last?.id   // select last ("c")
        model.removeSelected()
        expect(model.selectedRow?.displayName == "a", "removing the last row selects the new last")

        model.removeSelected()
        expect(model.rows.isEmpty, "can remove down to empty")
        expect(model.selection == nil, "empty list has no selection")

        model.removeSelected()                   // must be a no-op, not a crash
        expect(model.rows.isEmpty, "removeSelected on an empty list is a safe no-op")
    }

    // External edits are flagged, but the editor's own saves are not
    do {
        let (loader, dir) = freshLoader()
        defer { try? FileManager.default.removeItem(at: dir) }
        try? writeConfigAtomically([Item(type: .battery)], to: loader.fileURL)
        let model = EditorModel(loader: loader)

        model.append(.escape)
        model.saveNow()
        model.noteDiskChanged()
        expect(model.diskChangedExternally == false, "the editor's own save is not flagged as external")

        // Someone edits items.json in a text editor.
        try? writeConfigAtomically([Item(type: .clock(format: "HH:mm"))], to: loader.fileURL)
        model.noteDiskChanged()
        expect(model.diskChangedExternally, "an external write is flagged")
        expect(model.rows.count == 2, "an external write does not clobber in-progress edits")

        // Reload adopts the on-disk version and clears the flag.
        model.loadFromDisk()
        expect(model.diskChangedExternally == false, "reload clears the external-change flag")
        expect(model.rows.count == 1, "reload adopts the on-disk config")
        expect(model.rows.first?.item.type == .clock(format: "HH:mm"), "reload loads the right items")
    }

    // Append defaults fill-capable items to fill (ratio weight 1); nowPlaying/visualizer
    // keep nil weight since their type default already fills at 2:1.
    do {
        let (loader, dir) = freshLoader()
        defer { try? FileManager.default.removeItem(at: dir) }
        try? writeConfigAtomically([], to: loader.fileURL)
        let fm = EditorModel(loader: loader)

        fm.append(.button(title: "hi"))
        expect(fm.rows.last?.item.weight == 1, "new text button defaults to fill (weight 1)")
        fm.append(.battery)
        expect(fm.rows.last?.item.weight == nil, "new non-fill-capable item has no weight")
        fm.append(.nowPlaying(maxLength: 30, controls: false))
        expect(fm.rows.last?.item.weight == nil, "nowPlaying keeps nil weight (its default already fills at 2)")
    }

    // An unknown item type survives a load/save cycle rather than being silently dropped
    do {
        let (loader, dir) = freshLoader()
        defer { try? FileManager.default.removeItem(at: dir) }
        try? Data(#"{"items":[{"type":"someFutureWidget","align":"left"}]}"#.utf8).write(to: loader.fileURL)
        let model = EditorModel(loader: loader)

        expect(model.rows.count == 1, "unknown item loads as a row")
        model.saveNow()
        let onDisk = itemsOnDisk(loader)
        expect(onDisk?.first?.type == .unknown("someFutureWidget"),
               "unknown item type is preserved through a save, not dropped")
    }
}
