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

func runKillPortActionTests() {
    suite("killPort action")

    // Parsing: the port is required; asking first and a plain quit are the defaults.
    expect(tapAction(#"{"type":"killPort","port":3000}"#) == .killPort(port: 3000, confirm: true, force: false),
           "killPort parses with confirm on and force off by default")
    expect(tapAction(#"{"type":"killPort","port":8080,"confirm":false,"force":true}"#)
            == .killPort(port: 8080, confirm: false, force: true),
           "killPort parses both flags")
    expect(tapAction(#"{"type":"killPort","port":65535}"#) == .killPort(port: 65535, confirm: true, force: false),
           "killPort accepts the highest port")

    // A bad port degrades to .unknown and the rest of the config survives.
    for (json, name) in [
        (#"{"type":"killPort"}"#, "missing port"),
        (#"{"type":"killPort","port":0}"#, "port 0"),
        (#"{"type":"killPort","port":65536}"#, "port above 65535"),
        (#"{"type":"killPort","port":-1}"#, "negative port"),
        (#"{"type":"killPort","port":"3000"}"#, "port as a string"),
        (#"{"type":"killPort","port":3000.5}"#, "fractional port"),
    ] {
        expect(tapAction(json) == .unknown("killPort(missing or invalid port)"),
               "killPort with \(name) degrades to unknown", "got \(String(describing: tapAction(json)))")
    }

    // A mistyped flag falls back to the safe default instead of failing the whole config.
    expect(tapAction(#"{"type":"killPort","port":3000,"confirm":"no","force":"yes"}"#)
            == .killPort(port: 3000, confirm: true, force: false),
           "mistyped killPort flags fall back to ask-first, plain quit")

    // Writing: only non-default flags, so the usual button stays minimal.
    let plain = written(.killPort(port: 3000, confirm: true, force: false))
    expect(plain?["type"] as? String == "killPort", "killPort writes its type")
    expect(plain?["port"] as? Int == 3000, "killPort writes its port")
    expect(plain?["confirm"] == nil && plain?["force"] == nil, "killPort omits default flags",
           "\(String(describing: plain))")
    let flagged = written(.killPort(port: 3000, confirm: false, force: true))
    expect(flagged?["confirm"] as? Bool == false, "killPort writes confirm false")
    expect(flagged?["force"] as? Bool == true, "killPort writes force true")

    // Round trip, as tap and as longTap, for every flag combination.
    for confirm in [true, false] {
        for force in [true, false] {
            let action = Action.killPort(port: 5173, confirm: confirm, force: force)
            for item in [Item(type: .button(title: "b"), tap: action), Item(type: .button(title: "b"), longTap: action)] {
                let back = (try? encodeConfig([item])).flatMap { try? parseConfig($0) }
                expect(back == [item], "killPort round-trips (confirm \(confirm), force \(force), \(item.tap == nil ? "longTap" : "tap"))")
            }
        }
    }

    // It never needs Accessibility: it signals processes, it posts no events.
    expect(!requiresAccessibility([Item(type: .button(title: "b"), tap: .killPort(port: 3000, confirm: true, force: false))]),
           "killPort doesn't ask for Accessibility")

    // The wizard's intent.
    expect(ButtonIntent(action: .killPort(port: 1, confirm: false, force: true)) == .freePort,
           "any killPort maps to the Free up a port intent")
    expect(ButtonIntent.suggestedTitle(for: .killPort(port: 3000, confirm: true, force: false)) == "Kill :3000",
           "killPort's suggested title names the port")
}
