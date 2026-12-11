import Foundation

/// Clipboard History's files: one folder holding `history.json` and a `blobs` folder of image,
/// thumbnail and rich-text files. The folder is `0700` and every file `0600`: a clipboard holds
/// what you copied, so nobody else on the Mac should read it. Synchronous, so the caller runs it
/// on a background queue; it has no state besides the path.
public struct ClipboardDiskStore: Sendable {
    public let root: URL

    public init(root: URL) { self.root = root }

    /// `~/Library/Application Support/Tinker/Clipboard`.
    public static func standardRoot() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Tinker", isDirectory: true).appendingPathComponent("Clipboard", isDirectory: true)
    }

    public var historyURL: URL { root.appendingPathComponent("history.json") }
    public var blobsURL: URL { root.appendingPathComponent("blobs", isDirectory: true) }

    public func blobURL(_ name: String) -> URL { blobsURL.appendingPathComponent(name) }

    /// Creates the folders (`0700`, and corrected if they already existed with looser rights).
    public func prepare() throws {
        let fm = FileManager.default
        for url in [root, blobsURL] {
            try fm.createDirectory(at: url, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
    }

    // MARK: History

    public func saveHistory(_ items: [ClipboardItem]) throws {
        guard let data = ClipboardHistoryCodec.encode(items) else { throw CocoaError(.coderInvalidValue) }
        try prepare()
        try writeSecurely(data, to: historyURL)
    }

    /// The saved items, minus any whose picture is gone; a missing rich-text file only loses the
    /// formatting. Empty for no file or an unreadable one.
    public func loadHistory() -> [ClipboardItem] {
        guard let data = try? Data(contentsOf: historyURL), let items = ClipboardHistoryCodec.decode(data) else { return [] }
        let fm = FileManager.default
        return items.compactMap { item in
            var item = item
            if let rtf = item.rtfFile, !fm.fileExists(atPath: blobURL(rtf).path) { item.rtfFile = nil }
            if item.kind == .image {
                guard let image = item.image, fm.fileExists(atPath: blobURL(image.file).path) else { return nil }
            }
            return item
        }
    }

    // MARK: Blobs

    public func writeBlob(_ data: Data, name: String) throws {
        try prepare()
        try writeSecurely(data, to: blobURL(Self.safeName(name)))
    }

    public func readBlob(_ name: String) -> Data? {
        try? Data(contentsOf: blobURL(Self.safeName(name)))
    }

    public func deleteBlobs(_ names: [String]) {
        for name in names { try? FileManager.default.removeItem(at: blobURL(Self.safeName(name))) }
    }

    /// Deletes every blob no item refers to: what a crash between writing a picture and saving the
    /// list leaves behind.
    public func pruneOrphans(keeping items: [ClipboardItem]) {
        let keep = Set(items.flatMap(\.blobFiles))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: blobsURL.path)) ?? []
        deleteBlobs(names.filter { !keep.contains($0) })
    }

    /// Removes the history file and every blob.
    public func wipe() {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Writing

    /// A file name is one path component: whatever a damaged history file claims, it can't reach
    /// outside the blob folder.
    static func safeName(_ name: String) -> String {
        let last = (name as NSString).lastPathComponent
        return last.isEmpty || last == "." || last == ".." ? "_" : last
    }

    /// Writes a `0600` temp file next to the target, then renames it over: a reader never sees half
    /// a file, and the data is never on disk with looser rights.
    private func writeSecurely(_ data: Data, to url: URL) throws {
        let fm = FileManager.default
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).tmp")
        try? fm.removeItem(at: temp)
        guard fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        if rename(temp.path, url.path) != 0 {
            try? fm.removeItem(at: temp)
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
