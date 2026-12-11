import Foundation
import TouchBarCore

/// The correctness contract for the editor: anything we encode, we can parse back
/// identically. If this holds, the editor can never write a config the bar rejects.
private func roundTrips(_ item: Item, _ name: String) {
    guard let data = try? encodeConfig([item]) else {
        expect(false, "round-trip: \(name)", "encode threw")
        return
    }
    switch Result(catching: { try parseConfig(data) }) {
    case .success(let parsed):
        expect(parsed == [item], "round-trip: \(name)",
               parsed.first.map { "got \($0)" } ?? "got nothing")
    case .failure(let error):
        expect(false, "round-trip: \(name)", "parse failed: \(error)")
    }
}

private extension Result where Failure == Error {
    init(catching body: () throws -> Success) {
        do { self = .success(try body()) } catch { self = .failure(error) }
    }
}

func runConfigWriterTests() {
    suite("ConfigWriter round-trip")

    // Every item type
    roundTrips(Item(type: .escape), "escape")
    roundTrips(Item(type: .battery), "battery")
    roundTrips(Item(type: .volumeSlider), "volumeSlider")
    roundTrips(Item(type: .mediaControls), "mediaControls")
    roundTrips(Item(type: .button(title: "hi")), "button")
    roundTrips(Item(type: .button(title: "")), "button with empty title")
    roundTrips(Item(type: .clock(format: "HH:mm")), "clock")
    roundTrips(Item(type: .clock(format: "E dd MMM")), "clock custom format")
    roundTrips(Item(type: .spacer(size: .small)), "spacer small")
    roundTrips(Item(type: .spacer(size: .large)), "spacer large")
    roundTrips(Item(type: .spacer(size: .flexible)), "spacer flexible")
    roundTrips(Item(type: .shellButton(script: .inline("echo hi"), interval: 30)), "shellButton inline")
    roundTrips(Item(type: .shellButton(script: .file("/tmp/x.sh"), interval: 60)), "shellButton file")
    roundTrips(Item(type: .albumArt(sourcePin: .nudge, swapGesture: .tap)), "albumArt defaults")
    roundTrips(Item(type: .albumArt(sourcePin: .sticky, swapGesture: .swipe)), "albumArt sticky + swipe")
    roundTrips(Item(type: .appSwap(apps: [
        AppSwapEntry(target: .bundleId("com.anthropic.claude"), icon: "claude"),
        AppSwapEntry(target: .path("/Applications/ChatGPT.app"), icon: nil),
    ])), "appSwap two entries (bundleId+icon, path+no icon)")
    roundTrips(Item(type: .appSwap(apps: [
        AppSwapEntry(target: .bundleId("com.apple.Safari"), icon: nil),
    ])), "appSwap single entry (boundary)")
    roundTrips(Item(type: .terminalColor), "terminalColor")

    // Forward compatibility: a config written by a newer app version must not be silently
    // dropped by an older one. .unknown must survive an encode/decode round trip intact.
    roundTrips(Item(type: .unknown("someFutureWidget")), "unknown item type (forward-compat)")
    roundTrips(Item(type: .button(title: "b"), tap: .unknown("someFutureAction")),
               "tap unknown action (forward-compat)")

    // Common parameters
    roundTrips(Item(type: .battery, align: .left), "align left")
    roundTrips(Item(type: .battery, align: .right), "align right")
    roundTrips(Item(type: .battery, align: .center, width: 80), "width")
    roundTrips(Item(type: .battery, align: .center, background: "#ff0000"), "background")
    roundTrips(Item(type: .escape, align: .left, width: 64, background: "#112233"), "all common params")

    // Every action type, as tap and as longTap
    let actions: [(Action, String)] = [
        (.hidKey(.playPause), "hidKey playPause"),
        (.hidKey(.brightnessDown), "hidKey brightnessDown"),
        (.hidKey(.illuminationUp), "hidKey illuminationUp"),
        (.keyPress(keyCode: 53, modifiers: []), "keyPress no modifiers"),
        (.keyPress(keyCode: 8, modifiers: [.command, .shift]), "keyPress with modifiers"),
        (.shellScript(.inline("ls -la")), "shellScript inline"),
        (.shellScript(.file("/tmp/a.sh")), "shellScript file"),
        (.appleScript(.inline("display dialog \"hi\"")), "appleScript inline"),
        (.appleScript(.file("/tmp/a.scpt")), "appleScript file"),
        (.openUrl("https://example.com"), "openUrl"),
        (.openApp(.bundleId("com.apple.Safari")), "openApp bundleId"),
        (.openApp(.path("/Applications/Safari.app")), "openApp path"),
        (.toggleApp(.bundleId("com.hnc.Discord")), "toggleApp bundleId"),
        (.toggleApp(.path("/Applications/Claude.app")), "toggleApp path"),
        (.typeText(text: "hello world", pressEnter: true), "typeText pressEnter true"),
        (.typeText(text: "x", pressEnter: false), "typeText pressEnter false"),
        (.killPort(port: 3000, confirm: true, force: false), "killPort defaults"),
        (.killPort(port: 8080, confirm: false, force: true), "killPort no confirm, force"),
    ]
    for (action, name) in actions {
        roundTrips(Item(type: .button(title: "b"), tap: action), "tap \(name)")
        roundTrips(Item(type: .button(title: "b"), longTap: action), "longTap \(name)")
    }
    roundTrips(Item(type: .button(title: "b"), tap: .hidKey(.mute), longTap: .hidKey(.playPause)),
               "tap and longTap together")

    suite("ConfigWriter shape")

    // Root must be {"items": [...]} — the shape parseConfig demands.
    let data = (try? encodeConfig([Item(type: .battery, align: .right)])) ?? Data()
    let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    expect(root?["items"] is [Any], "encodes a root object with an items array")

    // Absent optionals must not be emitted as nulls (they'd be noise in a hand-edited file).
    let text = String(decoding: (try? encodeConfig([Item(type: .battery)])) ?? Data(), as: UTF8.self)
    expect(!text.contains("null"), "omits absent optional fields rather than writing null", text)
    expect(!text.contains("\"width\""), "omits width when nil", text)
    expect(!text.contains("\"tap\""), "omits tap when nil", text)

    // albumArt at defaults must not write sourcePin/swapGesture keys, so v1-style configs stay clean.
    let artText = String(decoding: (try? encodeConfig([Item(type: .albumArt(sourcePin: .nudge, swapGesture: .tap))])) ?? Data(), as: UTF8.self)
    expect(!artText.contains("\"sourcePin\""), "omits sourcePin when default (nudge)", artText)
    expect(!artText.contains("\"swapGesture\""), "omits swapGesture when default (tap)", artText)

    // Non-default albumArt options must be written.
    let artNonDefaultText = String(decoding: (try? encodeConfig([Item(type: .albumArt(sourcePin: .sticky, swapGesture: .swipe))])) ?? Data(), as: UTF8.self)
    expect(artNonDefaultText.contains("\"sourcePin\""), "writes sourcePin when non-default", artNonDefaultText)
    expect(artNonDefaultText.contains("\"sticky\""), "writes sourcePin value when non-default", artNonDefaultText)
    expect(artNonDefaultText.contains("\"swapGesture\""), "writes swapGesture when non-default", artNonDefaultText)
    expect(artNonDefaultText.contains("\"swipe\""), "writes swapGesture value when non-default", artNonDefaultText)

    // A whole realistic bar round-trips as a unit, preserving order.
    let bar: [Item] = [
        Item(type: .button(title: "☀︎−"), align: .left, tap: .hidKey(.brightnessDown)),
        Item(type: .mediaControls, align: .center),
        Item(type: .volumeSlider, align: .center, width: 250),
        Item(type: .clock(format: "HH:mm"), align: .right),
        Item(type: .battery, align: .right),
    ]
    let parsedBar = (try? encodeConfig(bar)).flatMap { try? parseConfig($0) }
    expect(parsedBar == bar, "a full bar round-trips preserving order")

    suite("ConfigWriter never destroys a config (regression)")

    // A non-finite width once made JSONEncoder throw; encodeConfig swallowed it and
    // returned {"items":[]}, which was then written over the user's real config.
    for (badWidth, name) in [(Double.infinity, "infinity"), (Double.nan, "NaN"), (-Double.infinity, "-infinity")] {
        let items = [Item(type: .button(title: "keep me"), width: badWidth), Item(type: .battery)]
        if let encoded = try? encodeConfig(items), let parsed = try? parseConfig(encoded) {
            expect(parsed.count == 2, "width \(name): encoding keeps every item", "got \(parsed.count)")
            expect(parsed.first?.width == nil, "width \(name): the bad width is dropped, not the bar")
        } else {
            expect(false, "width \(name): encodeConfig still produces a valid config")
        }
    }

    // And the file on disk must survive a save attempt containing a bad value.
    do {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mytouchbar-nodestroy-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appendingPathComponent("items.json")

        let good: [Item] = [Item(type: .battery), Item(type: .escape), Item(type: .mediaControls)]
        try? writeConfigAtomically(good, to: target)

        try? writeConfigAtomically([Item(type: .button(title: "x"), width: .nan)], to: target)
        let after = (try? Data(contentsOf: target)).flatMap { try? parseConfig($0) }
        expect(after?.isEmpty == false, "a save with a NaN width never leaves an empty config on disk",
               "got \(after?.count ?? -1) items")
    }

    suite("ConfigWriter atomic save")

    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("mytouchbar-writer-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let target = dir.appendingPathComponent("items.json")

    try? Data("old".utf8).write(to: target)
    let ok = (try? writeConfigAtomically(bar, to: target)) != nil
    expect(ok, "writeConfigAtomically succeeds")
    let readBack = (try? Data(contentsOf: target)).flatMap { try? parseConfig($0) }
    expect(readBack == bar, "atomically written file parses back to the same bar")

    // Writing into a directory that does not exist yet must create it.
    let nested = dir.appendingPathComponent("a/b")
    let nestedTarget = nested.appendingPathComponent("items.json")
    let nestedOK = (try? writeConfigAtomically(bar, to: nestedTarget)) != nil
    expect(nestedOK, "writeConfigAtomically creates missing intermediate directories")
}
