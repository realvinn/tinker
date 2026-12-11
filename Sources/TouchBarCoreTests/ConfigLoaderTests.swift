import Foundation
import TouchBarCore

private func makeTempDir() -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("mytouchbar-tests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func runConfigLoaderTests() {
    suite("ConfigLoader")

    // fileURL is items.json inside the directory
    let dir = makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let loader = ConfigLoader(directory: dir)
    expect(loader.fileURL.lastPathComponent == "items.json", "fileURL is items.json")

    // Default directory is ~/.config/mytouchbar
    expect(ConfigLoader.defaultDirectory.path.hasSuffix("/.config/mytouchbar"),
           "defaultDirectory is ~/.config/mytouchbar",
           ConfigLoader.defaultDirectory.path)

    // Seeding creates the file when missing
    let seed = Data(#"{"items":[{"type":"escape"}]}"#.utf8)
    try? loader.seedIfMissing(seed)
    expect(FileManager.default.fileExists(atPath: loader.fileURL.path), "seedIfMissing creates items.json")

    // Seeding does not overwrite an existing file
    let userEdit = Data(#"{"items":[{"type":"battery"}]}"#.utf8)
    try? userEdit.write(to: loader.fileURL)
    try? loader.seedIfMissing(seed)
    let afterReseed = try? Data(contentsOf: loader.fileURL)
    expect(afterReseed == userEdit, "seedIfMissing does not overwrite existing config")

    // Seeding creates intermediate directories
    let nested = makeTempDir().appendingPathComponent("a/b/c")
    let nestedLoader = ConfigLoader(directory: nested)
    try? nestedLoader.seedIfMissing(seed)
    expect(FileManager.default.fileExists(atPath: nestedLoader.fileURL.path),
           "seedIfMissing creates intermediate directories")
    try? FileManager.default.removeItem(at: nested)

    // load() succeeds on good config
    try? Data(#"{"items":[{"type":"escape"},{"type":"battery"}]}"#.utf8).write(to: loader.fileURL)
    switch loader.load() {
    case .success(let items):
        expect(items.count == 2, "load() returns parsed items")
        expect(items.first?.type == .escape, "load() preserves item order")
    case .failure(let error):
        expect(false, "load() returns parsed items", "got \(error)")
    }

    // load() fails gracefully on malformed config
    try? Data("{ not json".utf8).write(to: loader.fileURL)
    switch loader.load() {
    case .success:
        expect(false, "load() fails on malformed json")
    case .failure(let error):
        if case .malformed = error { expect(true, "load() returns .malformed on bad json") }
        else { expect(false, "load() returns .malformed on bad json", "got \(error)") }
    }

    // load() fails gracefully when the file is missing
    try? FileManager.default.removeItem(at: loader.fileURL)
    switch loader.load() {
    case .success:
        expect(false, "load() fails when file missing")
    case .failure:
        expect(true, "load() fails when file missing")
    }

    // fallbackItems gives an escape key plus a tappable error button
    let fallback = fallbackItems(configPath: "/tmp/items.json")
    expect(fallback.count == 2, "fallbackItems has 2 items")
    expect(fallback.first?.type == .escape, "fallbackItems starts with escape")
    if case .button(let title)? = fallback.last?.type {
        expect(title.contains("config error"), "fallback button mentions config error", title)
    } else {
        expect(false, "fallback second item is a button")
    }
    expect(fallback.last?.tap == .openUrl("file:///tmp/items.json"),
           "fallback button opens the config file")

    // The config we ship as the first-run default must parse with OUR parser, and must
    // contain no .unknown items (a typo'd default would silently render as "?type").
    let defaultConfigPath = URL(fileURLWithPath: #filePath)   // Sources/MyTouchBarTests/ConfigLoaderTests.swift
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Resources/default-items.json")

    if let data = try? Data(contentsOf: defaultConfigPath), let items = try? parseConfig(data) {
        expect(!items.isEmpty, "shipped default-items.json parses to a non-empty bar")
        let unknowns = items.filter { if case .unknown = $0.type { return true } else { return false } }
        expect(unknowns.isEmpty, "shipped default-items.json has no unknown item types", "\(unknowns.count) unknown")
        let unknownActions = items.compactMap(\.tap).filter { if case .unknown = $0 { return true } else { return false } }
        expect(unknownActions.isEmpty, "shipped default-items.json has no unknown actions", "\(unknownActions.count) unknown")
    } else {
        expect(false, "shipped default-items.json is readable and parseable", defaultConfigPath.path)
    }
}
