import Foundation

// Clipboard History's model: what one remembered item is, and the list that holds them (insert,
// de-duplicate, pin, trim, search). Pure value types with no pasteboard, disk or AppKit, so the
// tests drive every rule. Reading the pasteboard, the picker and the files on disk are the app
// layer's (TinkerApp/ClipboardHistory); `ClipboardDiskStore` is the file half, also in TinkerCore.

public enum ClipboardKind: String, Codable, Sendable {
    case text, files, image
}

/// An image item's files and numbers. The files live in the store's blob folder, by name.
public struct ClipboardImage: Codable, Equatable, Sendable {
    /// The picture itself, as it came off the pasteboard (PNG, or TIFF/JPEG when that was all there was).
    public var file: String
    /// A small PNG for the picker's row.
    public var thumbnail: String
    public var width: Int
    public var height: Int
    public var byteCount: Int
    /// SHA-256 of the data, hex. The de-duplication key: two copies of the same picture are one item.
    public var digest: String

    public init(file: String, thumbnail: String, width: Int, height: Int, byteCount: Int, digest: String) {
        self.file = file; self.thumbnail = thumbnail; self.width = width; self.height = height
        self.byteCount = byteCount; self.digest = digest
    }
}

/// One remembered copy. Flat on purpose: a field a later version adds decodes as absent here, and
/// an item the decoder can't read is dropped alone (`ClipboardHistoryCodec`), not the whole file.
public struct ClipboardItem: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var kind: ClipboardKind
    /// The text, for `.text`.
    public var text: String?
    /// The text's rich (RTF) form, a file in the blob folder, when the source offered one small enough.
    public var rtfFile: String?
    /// File paths, for `.files`.
    public var paths: [String]
    public var image: ClipboardImage?
    public var pinned: Bool
    /// When it was last copied (a re-copy moves it).
    public var copiedAt: Date
    /// The app that was in front when the pasteboard changed: a heuristic, not a fact (a background
    /// app can write the pasteboard too). Bundle identifier and display name.
    public var sourceBundleID: String?
    public var sourceName: String?

    public init(id: UUID = UUID(), kind: ClipboardKind, text: String? = nil, rtfFile: String? = nil,
                paths: [String] = [], image: ClipboardImage? = nil, pinned: Bool = false,
                copiedAt: Date, sourceBundleID: String? = nil, sourceName: String? = nil) {
        self.id = id; self.kind = kind; self.text = text; self.rtfFile = rtfFile
        self.paths = paths; self.image = image; self.pinned = pinned; self.copiedAt = copiedAt
        self.sourceBundleID = sourceBundleID; self.sourceName = sourceName
    }

    public static func text(_ text: String, rtfFile: String? = nil, at date: Date,
                            bundleID: String? = nil, app: String? = nil) -> ClipboardItem {
        ClipboardItem(kind: .text, text: text, rtfFile: rtfFile, copiedAt: date,
                      sourceBundleID: bundleID, sourceName: app)
    }

    public static func files(_ paths: [String], at date: Date,
                             bundleID: String? = nil, app: String? = nil) -> ClipboardItem {
        ClipboardItem(kind: .files, paths: paths, copiedAt: date, sourceBundleID: bundleID, sourceName: app)
    }

    public static func image(_ image: ClipboardImage, at date: Date,
                             bundleID: String? = nil, app: String? = nil) -> ClipboardItem {
        ClipboardItem(kind: .image, image: image, copiedAt: date, sourceBundleID: bundleID, sourceName: app)
    }

    /// What makes two copies "the same": exact text, the same files in the same order, the same
    /// picture bytes. The kind prefix keeps a text that happens to equal a path apart from the file.
    public var identity: String {
        switch kind {
        case .text: return "t\u{0}" + (text ?? "")
        case .files: return "f\u{0}" + paths.joined(separator: "\u{0}")
        case .image: return "i\u{0}" + (image?.digest ?? id.uuidString)
        }
    }

    /// What this item holds in memory: its text, or its paths, in UTF-8 bytes (`utf8.count` is a
    /// constant-time read for a native string). A picture's bytes are on disk.
    var memoryBytes: Int {
        (text?.utf8.count ?? 0) + paths.reduce(0) { $0 + $1.utf8.count }
    }

    /// `identity == other.identity` without building the strings: `identity` copies a text whole
    /// (up to a megabyte) and the list compares a new item against every stored one on each copy.
    /// The kind is compared first, so a text equal to a path stays apart from the file.
    func isSameContent(as other: ClipboardItem) -> Bool {
        guard kind == other.kind else { return false }
        switch kind {
        case .text: return (text ?? "") == (other.text ?? "")
        case .files: return paths == other.paths
        case .image: return (image?.digest ?? id.uuidString) == (other.image?.digest ?? other.id.uuidString)
        }
    }

    /// Every file this item keeps in the blob folder.
    public var blobFiles: [String] {
        var files: [String] = []
        if let rtfFile { files.append(rtfFile) }
        if let image { files += [image.file, image.thumbnail] }
        return files
    }
}

// MARK: - Display text

extension ClipboardItem {
    /// One line: whitespace runs (newlines included) become one space, cut to `limit` characters
    /// with an ellipsis. Text reads as itself; a file as its name (a pile as the first name and a
    /// count); an image as its size.
    public func title(limit: Int = 60) -> String {
        switch kind {
        case .text:
            // Only as much of the text as a title can show: a row re-renders on every keystroke in the
            // picker, and a 1 MB copy must not be split into words each time.
            let line = Self.oneLine(text ?? "", upTo: limit + 1)
            return Self.truncated(line.isEmpty ? "Blank text" : line, to: limit)
        case .files:
            return Self.truncated(Self.fileTitle(paths), to: limit)
        case .image:
            guard let image else { return "Image" }
            return "Image \(image.width) × \(image.height)"
        }
    }

    /// `title`, labelled for the menu, where a row has no icon to say what it is: "File: a.pdf",
    /// "3 files: a.pdf and 2 more", "Image 1200 × 800". Text is just its first line.
    public func menuTitle(limit: Int = 48) -> String {
        switch kind {
        case .text, .image: return title(limit: limit)
        case .files:
            let label = paths.count == 1 ? "File: " : "\(paths.count) files: "
            return Self.truncated(label + Self.fileTitle(paths), to: limit)
        }
    }

    /// The second line of a picker row.
    public var detail: String {
        switch kind {
        case .text:
            let text = text ?? ""
            // Counting characters walks the whole string; past a few thousand bytes say the size instead.
            if text.utf8.count > Self.exactCountBytes { return Self.byteString(text.utf8.count) }
            let count = text.count
            return "\(count) character\(count == 1 ? "" : "s")"
        case .files:
            return paths.count == 1 ? "File" : "\(paths.count) files"
        case .image:
            guard let image else { return "Image" }
            return "\(image.width) × \(image.height), " + Self.byteString(image.byteCount)
        }
    }

    /// What "paste as plain text" puts on the pasteboard: the text itself, or the paths of the
    /// files, one per line. A picture has no plain-text form.
    public var plainText: String? {
        switch kind {
        case .text: return text
        case .files: return paths.joined(separator: "\n")
        case .image: return nil
        }
    }

    private static func fileTitle(_ paths: [String]) -> String {
        guard let first = paths.first else { return "No files" }
        let name = (first as NSString).lastPathComponent
        let shown = name.isEmpty ? first : name
        return paths.count == 1 ? shown : "\(shown) and \(paths.count - 1) more"
    }

    /// Text up to this many bytes gets an exact character count in `detail`.
    static let exactCountBytes = 20_000

    /// Whitespace runs (newlines included) become one space, leading and trailing whitespace is
    /// dropped, and reading stops once `maxLength` characters are collected (all of it when nil).
    static func oneLine(_ text: String, upTo maxLength: Int? = nil) -> String {
        var result = ""
        var pendingSpace = false
        var count = 0
        for character in text {
            if character.isWhitespace || character.isNewline {
                pendingSpace = !result.isEmpty
                continue
            }
            if pendingSpace { result.append(" "); count += 1; pendingSpace = false }
            result.append(character)
            count += 1
            if let maxLength, count >= maxLength { break }
        }
        return result
    }

    static func truncated(_ text: String, to limit: Int) -> String {
        guard limit > 1, text.count > limit else { return text }
        return String(text.prefix(limit - 1)) + "…"
    }

    static func byteString(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return "\(bytes / 1024) KB" }
        return String(format: "%.1f MB", Double(bytes) / 1_048_576)
    }
}

// MARK: - The list

/// The remembered items, newest first. `limit` counts unpinned items only: a pinned item is never
/// trimmed, however many there are. A second bound, `byteBudget`, caps the text and paths held in
/// memory: the item count alone allowed 500 copies of a megabyte each. Every mutation that drops items returns the blob files that
/// went with them, for the caller to delete off the main thread.
public struct ClipboardHistory: Equatable, Sendable {
    public static let defaultLimit = 100
    public static let limitRange = 10...500
    /// Text and file paths kept in memory, in UTF-8 bytes. Pictures and rich forms live on disk and
    /// are not counted. Far above anything a normal history holds; it only bites on big pastes.
    public static let defaultByteBudget = 32 * 1024 * 1024

    /// Newest first; pinned items sit among the rest in recency order (`ordered` floats them).
    public private(set) var items: [ClipboardItem]
    public private(set) var limit: Int
    public let byteBudget: Int

    public init(items: [ClipboardItem] = [], limit: Int = ClipboardHistory.defaultLimit,
                byteBudget: Int = ClipboardHistory.defaultByteBudget) {
        self.items = items
        self.limit = Self.clamped(limit)
        self.byteBudget = max(0, byteBudget)
        _ = trim()
    }

    public static func clamped(_ limit: Int) -> Int {
        min(max(limit, limitRange.lowerBound), limitRange.upperBound)
    }

    public var isEmpty: Bool { items.isEmpty }
    public var count: Int { items.count }
    public var pinnedCount: Int { items.filter(\.pinned).count }

    public func item(id: UUID) -> ClipboardItem? { items.first { $0.id == id } }

    /// What an insert did.
    public struct InsertResult: Equatable, Sendable {
        /// The item now at the top: a new one, or the older copy that was moved there.
        public let id: UUID
        /// True when the same content was already there, so nothing new was added.
        public let wasDuplicate: Bool
        /// Blob files nothing refers to any more: the item's own when it was a duplicate, a
        /// replaced rich form, and whatever trimming dropped.
        public let discardedFiles: [String]
    }

    /// Puts `new` at the top. The same content already in the list moves up instead of being added
    /// twice, keeping its id and its pin; the source and date update, and a rich form the new copy
    /// brought replaces the old one.
    @discardableResult
    public mutating func insert(_ new: ClipboardItem) -> InsertResult {
        var discarded: [String] = []
        let id: UUID
        let wasDuplicate: Bool
        if let index = items.firstIndex(where: { $0.isSameContent(as: new) }) {
            var existing = items.remove(at: index)
            existing.copiedAt = new.copiedAt
            existing.sourceBundleID = new.sourceBundleID
            existing.sourceName = new.sourceName
            if existing.kind == .text {
                if existing.rtfFile != new.rtfFile, let old = existing.rtfFile { discarded.append(old) }
                existing.rtfFile = new.rtfFile
            } else {
                // The same picture or files again: the new copy's own blobs are the redundant ones.
                discarded += new.blobFiles
            }
            items.insert(existing, at: 0)
            id = existing.id
            wasDuplicate = true
        } else {
            items.insert(new, at: 0)
            id = new.id
            wasDuplicate = false
        }
        discarded += trim()
        return InsertResult(id: id, wasDuplicate: wasDuplicate, discardedFiles: discarded)
    }

    /// Moves an existing item to the top as if it had just been copied (picking it from the menu
    /// or the picker). False when there is no such item.
    @discardableResult
    public mutating func touch(id: UUID, at date: Date) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
        var item = items.remove(at: index)
        item.copiedAt = date
        items.insert(item, at: 0)
        return true
    }

    /// Flips an item's pin; the new state, or nil for an unknown id. Unpinning can bring the list
    /// over its limit, which trims it: the files that went are in `discardedFiles`.
    @discardableResult
    public mutating func togglePin(id: UUID) -> (pinned: Bool, discardedFiles: [String])? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        items[index].pinned.toggle()
        let pinned = items[index].pinned
        return (pinned, pinned ? [] : trim())
    }

    /// Removes one item; its blob files, or nil for an unknown id.
    @discardableResult
    public mutating func remove(id: UUID) -> [String]? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        return items.remove(at: index).blobFiles
    }

    /// Removes everything, pinned items included.
    @discardableResult
    public mutating func removeAll() -> [String] {
        defer { items = [] }
        return items.flatMap(\.blobFiles)
    }

    /// Removes everything that isn't pinned.
    @discardableResult
    public mutating func removeUnpinned() -> [String] {
        let gone = items.filter { !$0.pinned }
        items.removeAll { !$0.pinned }
        return gone.flatMap(\.blobFiles)
    }

    /// Sets the limit (clamped to `limitRange`), trimming at once.
    @discardableResult
    public mutating func setLimit(_ newLimit: Int) -> [String] {
        limit = Self.clamped(newLimit)
        return trim()
    }

    /// Drops the oldest unpinned items until no more than `limit` unpinned remain and the text held
    /// fits `byteBudget`. The newest item always stays, even alone over the budget (it was just
    /// copied, and `ClipboardCapture` already refuses a single copy over a megabyte); pinned items
    /// are never dropped, whatever they weigh.
    private mutating func trim() -> [String] {
        var discarded: [String] = []
        var unpinned = items.reduce(0) { $0 + ($1.pinned ? 0 : 1) }
        if unpinned > limit {
            var index = items.count - 1
            while unpinned > limit, index >= 0 {
                if !items[index].pinned {
                    discarded += items[index].blobFiles
                    items.remove(at: index)
                    unpinned -= 1
                }
                index -= 1
            }
        }
        var bytes = items.reduce(0) { $0 + $1.memoryBytes }
        var index = items.count - 1
        while bytes > byteBudget, index >= 1 {
            // A picture weighs nothing here, so dropping it would free no memory: skip it.
            if !items[index].pinned, items[index].memoryBytes > 0 {
                bytes -= items[index].memoryBytes
                discarded += items[index].blobFiles
                items.remove(at: index)
            }
            index -= 1
        }
        return discarded
    }

    // MARK: Reading

    /// Pinned items first, then the rest, each group newest first: the picker's order.
    public var ordered: [ClipboardItem] {
        items.filter(\.pinned) + items.filter { !$0.pinned }
    }

    /// The `count` most recent items by copy time, pinned or not: the menu's list.
    public func recent(_ count: Int) -> [ClipboardItem] {
        Array(items.prefix(max(0, count)))
    }

    /// `ordered`, narrowed to the items matching every word of `query` (case and accents ignored).
    /// A blank query matches everything.
    public func search(_ query: String) -> [ClipboardItem] {
        let terms = Self.terms(query)
        guard !terms.isEmpty else { return ordered }
        return ordered.filter { item in
            let haystack = Self.fold(item.searchableText)
            return terms.allSatisfy { haystack.contains($0) }
        }
    }

    static func terms(_ query: String) -> [String] {
        fold(query).split(whereSeparator: { $0.isWhitespace || $0.isNewline }).map(String.init)
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}

extension ClipboardItem {
    /// What a search looks in: the text; a file's name and path; an image's kind and size; and the
    /// app it came from.
    static let searchableTextLimit = 20_000

    var searchableText: String {
        var parts: [String] = []
        switch kind {
        // The first part only: searching 500 items of up to 1 MB each on every keystroke would stall the picker.
        case .text: parts.append(String((text ?? "").prefix(Self.searchableTextLimit)))
        case .files: parts += paths
        case .image:
            parts.append("image")
            if let image { parts.append("\(image.width)x\(image.height)") }
        }
        if let sourceName { parts.append(sourceName) }
        return parts.joined(separator: "\n")
    }
}

// MARK: - Persistence format

/// The history file: versioned JSON. A reader that doesn't know the version, or finds garbage,
/// gets nil (the caller starts empty); one unreadable item among good ones is just dropped.
public enum ClipboardHistoryCodec {
    public static let version = 1

    private struct File: Codable {
        var version: Int
        var items: [Lossy]
    }

    /// Decodes to nil for an item that no longer parses, instead of failing the whole array.
    private struct Lossy: Codable {
        var item: ClipboardItem?
        init(_ item: ClipboardItem) { self.item = item }
        init(from decoder: Decoder) throws { item = try? ClipboardItem(from: decoder) }
        func encode(to encoder: Encoder) throws { try item?.encode(to: encoder) }
    }

    public static func encode(_ items: [ClipboardItem]) -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(File(version: version, items: items.map(Lossy.init)))
    }

    public static func decode(_ data: Data) -> [ClipboardItem]? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let file = try? decoder.decode(File.self, from: data), file.version <= version else { return nil }
        return file.items.compactMap(\.item)
    }
}
