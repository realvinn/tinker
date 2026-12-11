import Foundation

private struct ConfigRootOut: Encodable {
    let items: [Item]
    let gestures: GestureConfig?
}

/// Serialises a bar to the same `{"items": [...], "gestures": {...}}` shape the parser reads.
/// Sorted keys + pretty printing keep the file pleasant to hand-edit afterwards.
///
/// Throws rather than returning a fallback: an earlier version swallowed encode errors and
/// returned `{"items":[]}`, which `writeConfigAtomically` then wrote over the user's real
/// config — silently destroying the whole bar while reporting a successful save. A
/// non-finite `width` (the inspector's number field happily parses "inf" and "nan") was
/// enough to trigger it.
public func encodeBarConfig(_ config: BarConfig) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    // Only write the gestures block when it differs from the defaults, so v1-style configs
    // stay clean.
    let gestures = config.gestures == .default ? nil : config.gestures
    return try encoder.encode(ConfigRootOut(items: sanitized(config.items), gestures: gestures))
}

/// Items only, default gestures. Retained for callers that don't touch gestures.
public func encodeConfig(_ items: [Item]) throws -> Data {
    try encodeBarConfig(BarConfig(items: items))
}

/// Replaces values JSON cannot represent. `JSONEncoder`'s default
/// `nonConformingFloatEncodingStrategy` is `.throw`, so an infinite or NaN `width` would
/// otherwise abort the whole save.
private func sanitized(_ items: [Item]) -> [Item] {
    items.map { item in
        var result = item
        if let width = item.width, !width.isFinite {
            result = result.with(width: .some(nil))
        }
        if case .shellButton(let script, let interval) = item.type, !interval.isFinite {
            result = result.with(type: .shellButton(script: script, interval: 60))
        }
        return result
    }
}

/// Writes the config by replacing the file wholesale, never truncating in place.
///
/// The bar's watcher is armed on this exact path and handles the inode swap a rename
/// causes. A non-atomic write would let the bar read a half-written file and fall back
/// to the "config error" bar mid-save.
public func writeConfigAtomically(_ items: [Item], to url: URL) throws {
    try writeBarConfigAtomically(BarConfig(items: items), to: url)
}

/// Same as above, preserving the gesture block.
public func writeBarConfigAtomically(_ config: BarConfig, to url: URL) throws {
    // Encode BEFORE touching the filesystem, so an encoding failure cannot leave the
    // existing config damaged or replaced.
    let data = try encodeBarConfig(config)

    let directory = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

    // Write a sibling temp file, then rename it over the target.
    let temp = directory.appendingPathComponent(".items.json.\(UUID().uuidString).tmp")
    try data.write(to: temp)

    do {
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: url)
        }
    } catch {
        try? FileManager.default.removeItem(at: temp)
        throw error
    }
}
