import CryptoKit
import Foundation
import ImageIO
import os
import TinkerCore
import UniformTypeIdentifiers

private let log = Logger(subsystem: "dev.tinker.app", category: "clipboard")

/// Everything Clipboard History does on disk, on one utility-QoS serial queue so the main thread
/// never waits on a file: saving the list (debounced), picture and rich-text blobs, loading at
/// start, and wiping. `ClipboardDiskStore` (TinkerCore, tested) does the file work; this adds the
/// queue, the debounce and the memory-only mode.
///
/// Memory-only mode (Keep history after restart is off): text and its formatting stay in memory,
/// so a copied password-ish string never touches the disk. A picture is too big for that (a
/// hundred of them would be gigabytes), so pictures always go to the private folder, and the whole
/// folder is wiped when the toy stops and again at the next start (a crash leaves files behind).
final class ClipboardStorage: @unchecked Sendable {
    private let disk: ClipboardDiskStore
    private let queue = DispatchQueue(label: "dev.tinker.clipboard-io", qos: .utility)

    // Everything below is confined to `queue`.
    private var persist: Bool
    private var memoryBlobs: [String: Data] = [:]
    private var latest: [ClipboardItem] = []
    private var pendingSave: DispatchWorkItem?

    /// How long a change waits for the next one before it is written: a burst of copies is one write.
    private static let saveDelay: TimeInterval = 1.5

    init(root: URL = ClipboardDiskStore.standardRoot(), persist: Bool) {
        disk = ClipboardDiskStore(root: root)
        self.persist = persist
    }

    // MARK: Start

    /// Loads the saved list (or, in memory-only mode, clears whatever an earlier run left) and
    /// calls `completion` on the main queue.
    func load(completion: @escaping @MainActor ([ClipboardItem]) -> Void) {
        queue.async { [self] in
            var items: [ClipboardItem] = []
            if persist {
                items = disk.loadHistory()
                disk.pruneOrphans(keeping: items)
            } else {
                disk.wipe()
            }
            latest = items
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(items) } }
        }
    }

    // MARK: Blobs

    /// A rich-text blob: memory-only unless history is kept.
    func writeRich(_ data: Data, name: String) {
        queue.async { [self] in
            if persist {
                do { try disk.writeBlob(data, name: name) } catch { log.error("rich text write failed: \(error.localizedDescription, privacy: .public)") }
            } else {
                memoryBlobs[name] = data
            }
        }
    }

    func readBlob(_ name: String) async -> Data? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                continuation.resume(returning: memoryBlobs[name] ?? disk.readBlob(name))
            }
        }
    }

    func deleteBlobs(_ names: [String]) {
        guard !names.isEmpty else { return }
        queue.async { [self] in
            for name in names { memoryBlobs[name] = nil }
            disk.deleteBlobs(names)
        }
    }

    /// Reads the picture off the main thread (hash, size, thumbnail), writes both files, and returns
    /// what the item needs, or nil when the data isn't an image macOS can decode.
    func storeImage(_ data: Data, type: String) async -> ClipboardImage? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { [disk] in
                continuation.resume(returning: ClipboardImageEncoder.encode(data, type: type, into: disk))
            }
        }
    }

    // MARK: Saving

    /// Saves `items` soon (debounced). Nothing in memory-only mode.
    func scheduleSave(_ items: [ClipboardItem]) {
        queue.async { [self] in
            latest = items
            guard persist else { return }
            pendingSave?.cancel()
            let work = DispatchWorkItem { [self] in writeNow() }
            pendingSave = work
            queue.asyncAfter(deadline: .now() + Self.saveDelay, execute: work)
        }
    }

    /// Switches mode while the toy is on. Turning it on writes the formatted text still in memory
    /// and the list; turning it off removes the saved list at once (pictures stay for this run).
    func setPersist(_ on: Bool, items: [ClipboardItem]) {
        queue.async { [self] in
            guard on != persist else { return }
            persist = on
            latest = items
            if on {
                for (name, data) in memoryBlobs { try? disk.writeBlob(data, name: name) }
                memoryBlobs = [:]
                writeNow()
            } else {
                pendingSave?.cancel()
                try? FileManager.default.removeItem(at: disk.historyURL)
                // The rich-text files that were saved belong to a history that is no longer kept.
                disk.deleteBlobs(items.compactMap(\.rtfFile))
            }
        }
    }

    private func writeNow() {
        pendingSave = nil
        do {
            try disk.saveHistory(latest)
        } catch {
            log.error("history save failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Stop

    /// The toy is going away (switched off, or Tinker quitting): save the final list, or wipe the
    /// lot. Synchronous on purpose: at quit an async write would be lost, and a "clear on quit"
    /// wipe that didn't run would break its promise. It is one small JSON file or one folder removal.
    func finish(items: [ClipboardItem], keep: Bool) {
        queue.sync {
            pendingSave?.cancel()
            pendingSave = nil
            memoryBlobs = [:]
            if keep && persist {
                latest = items
                writeNow()
            } else {
                disk.wipe()
            }
        }
    }

    /// Clear History: forget every file now, and (when history is kept) save the empty list.
    func clearAll() {
        queue.async { [self] in
            pendingSave?.cancel()
            pendingSave = nil
            memoryBlobs = [:]
            disk.wipe()
            latest = []
            if persist { writeNow() }
        }
    }
}

/// Decodes a pasteboard picture off the main thread and writes the picture and a small thumbnail.
enum ClipboardImageEncoder {
    /// The thumbnail's longest side, in pixels: twice a row's 32 pt icon, sharp on a Retina screen.
    static let thumbnailPixels = 96

    static func encode(_ data: Data, type: String, into disk: ClipboardDiskStore) -> ClipboardImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnailPixels,
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let png = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, thumbnail, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }

        let id = UUID().uuidString
        let file = "\(id).\(fileExtension(for: type))"
        let thumbFile = "\(id).thumb.png"
        do {
            try disk.writeBlob(data, name: file)
            try disk.writeBlob(png as Data, name: thumbFile)
        } catch {
            disk.deleteBlobs([file, thumbFile])
            return nil
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return ClipboardImage(file: file, thumbnail: thumbFile, width: width, height: height,
                              byteCount: data.count, digest: digest)
    }

    static func fileExtension(for type: String) -> String {
        switch type {
        case "public.tiff": return "tiff"
        case "public.jpeg": return "jpg"
        default: return "png"
        }
    }

    /// The pasteboard type a stored file goes back as.
    static func pasteboardType(forFile name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "tiff": return "public.tiff"
        case "jpg", "jpeg": return "public.jpeg"
        default: return "public.png"
        }
    }
}
