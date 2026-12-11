import Foundation
import TouchBarCore

/// The `tap` action of a one-button config, or nil when the config doesn't parse.
private func tapAction(_ actionJSON: String) -> Action? {
    let json = #"{"items":[{"type":"button","title":"b","tap":"# + actionJSON + "}]}"
    return (try? parseConfig(Data(json.utf8)))?.first?.tap
}

/// The action's JSON object as the writer emits it.
private func written(_ action: Action) -> [String: Any]? {
    guard let data = try? encodeConfig([Item(type: .button(title: "b"), tap: action)]),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let items = root["items"] as? [[String: Any]] else { return nil }
    return items.first?["tap"] as? [String: Any]
}

func runToyShortcutActionTests() {
    suite("toyShortcut action")

    // Parsing: both ids are required.
    expect(tapAction(#"{"type":"toyShortcut","toy":"keep-awake","shortcut":"toggle"}"#)
            == .toyShortcut(toyId: "keep-awake", shortcutId: "toggle"),
           "toyShortcut parses toy and shortcut ids")

    // A missing id degrades to .unknown and the rest of the config survives — never a broken bar.
    for (json, name) in [
        (#"{"type":"toyShortcut","shortcut":"toggle"}"#, "missing toy"),
        (#"{"type":"toyShortcut","toy":"keep-awake"}"#, "missing shortcut"),
        (#"{"type":"toyShortcut"}"#, "missing both"),
        (#"{"type":"toyShortcut","toy":1,"shortcut":"toggle"}"#, "toy as a number"),
        (#"{"type":"toyShortcut","toy":"keep-awake","shortcut":true}"#, "shortcut as a bool"),
    ] {
        expect(tapAction(json) == .unknown("toyShortcut(missing toy or shortcut)"),
               "toyShortcut with \(name) degrades to unknown", "got \(String(describing: tapAction(json)))")
    }

    // Writing: both ids, nothing else.
    let plain = written(.toyShortcut(toyId: "keep-awake", shortcutId: "toggle"))
    expect(plain?["type"] as? String == "toyShortcut", "toyShortcut writes its type")
    expect(plain?["toy"] as? String == "keep-awake", "toyShortcut writes its toy id")
    expect(plain?["shortcut"] as? String == "toggle", "toyShortcut writes its shortcut id")

    // Round trip, as tap and as longTap.
    let action = Action.toyShortcut(toyId: "per-app-audio", shortcutId: "toggleMute")
    for item in [Item(type: .button(title: "b"), tap: action), Item(type: .button(title: "b"), longTap: action)] {
        let back = (try? encodeConfig([item])).flatMap { try? parseConfig($0) }
        expect(back == [item], "toyShortcut round-trips (\(item.tap == nil ? "longTap" : "tap"))")
    }

    // It never needs Accessibility: dispatch is the app layer's job, and posts no CGEvents itself.
    expect(!requiresAccessibility([Item(type: .button(title: "b"),
                                        tap: .toyShortcut(toyId: "keep-awake", shortcutId: "toggle"))]),
           "toyShortcut doesn't ask for Accessibility")

    // The wizard's intent.
    expect(ButtonIntent(action: .toyShortcut(toyId: "keep-awake", shortcutId: "toggle")) == .toyShortcut,
           "any toyShortcut maps to the Run a Tinker shortcut intent")
}
