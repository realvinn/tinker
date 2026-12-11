import Foundation

public enum KeyModifier: String, Decodable, Equatable, CaseIterable {
    case command, shift, option, control
}

public enum ScriptSource: Equatable {
    case inline(String)
    case file(String)
}

public enum OpenAppTarget: Equatable {
    case bundleId(String)
    case path(String)
}

/// One app in an `appSwap` button's list: which app to launch, and the icon name to show for it
/// (a lucide/white template name like "claude" or "openai"; nil falls back to the app's own icon).
public struct AppSwapEntry: Equatable {
    public let target: OpenAppTarget
    public let icon: String?
    public init(target: OpenAppTarget, icon: String? = nil) {
        self.target = target
        self.icon = icon
    }
}

public enum MediaCommand: String, Decodable, Equatable, CaseIterable {
    case playPause, next, previous
}

public enum BrowserChoice: String, Decodable, Equatable, CaseIterable {
    /// Whichever of Safari / Chrome is frontmost or running.
    case auto, safari, chrome
}

/// Aux-key codes from <IOKit/hidsystem/ev_keymap.h>. Verified against the macOS 26.5 SDK.
public enum HIDKey: String, Decodable, Equatable, CaseIterable {
    case volumeUp, volumeDown, mute
    case brightnessUp, brightnessDown
    case playPause, next, previous
    case illuminationUp, illuminationDown

    public var code: UInt8 {
        switch self {
        case .volumeUp: return 0          // NX_KEYTYPE_SOUND_UP
        case .volumeDown: return 1        // NX_KEYTYPE_SOUND_DOWN
        case .brightnessUp: return 2      // NX_KEYTYPE_BRIGHTNESS_UP
        case .brightnessDown: return 3    // NX_KEYTYPE_BRIGHTNESS_DOWN
        case .mute: return 7              // NX_KEYTYPE_MUTE
        case .playPause: return 16        // NX_KEYTYPE_PLAY
        case .next: return 17             // NX_KEYTYPE_NEXT
        case .previous: return 18         // NX_KEYTYPE_PREVIOUS
        case .illuminationUp: return 21   // NX_KEYTYPE_ILLUMINATION_UP
        case .illuminationDown: return 22 // NX_KEYTYPE_ILLUMINATION_DOWN
        }
    }
}

public enum Action: Equatable {
    case hidKey(HIDKey)
    case keyPress(keyCode: UInt16, modifiers: [KeyModifier])
    case appleScript(ScriptSource)
    case shellScript(ScriptSource)
    case openUrl(String)
    case openApp(OpenAppTarget)
    /// Toggle an app: focus it if it isn't frontmost, or hide it (returning to the previous
    /// app) if it is. Launches it if not running. Pressing again returns to the prior state.
    case toggleApp(OpenAppTarget)
    /// Control video in a browser tab (YouTube/Netflix) via JS injection.
    case browserMedia(command: MediaCommand, browser: BrowserChoice)
    /// Type a literal string into the frontmost app (e.g. a command in Terminal). When
    /// `pressEnter` is true, a Return follows so the command runs.
    case typeText(text: String, pressEnter: Bool)
    /// Free a TCP port: quit the user's own processes listening on it (a dev server left running
    /// on 3000), never Tinker, macOS's own or another user's, and an app's only after asking.
    /// `confirm` asks first (the default; `"confirm": false` skips it, and then leaves apps
    /// alone); `force` sends SIGKILL instead of asking the process to quit. `port` is 1…65535.
    case killPort(port: UInt16, confirm: Bool, force: Bool)
    /// Runs a toy's own shortcut (Keep Awake's start/stop, Per-App Audio's mute-front-app, …) by its
    /// `ToyShortcutSpec` id, whether or not a key is bound to it. `toy`/`shortcut` are ids, not
    /// display names — TouchBarCore carries no toy registry to resolve them against, so dispatching
    /// (and showing a friendly name when the toy is off or the id is stale) is the app layer's job.
    case toyShortcut(toyId: String, shortcutId: String)
    /// An action whose "type" we don't recognise. Dispatches to a no-op that logs.
    case unknown(String)
}

extension Action: Decodable {
    private enum CodingKeys: String, CodingKey {
        case type, key, keyCode, modifiers, script, source, file, url, bundleId, path
        case command, browser, text, enter
        case port, confirm, force
        case toy, shortcut
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)

        switch type {
        case "hidKey":
            // Decode as a String and map, so an unrecognised key degrades to .unknown
            // instead of throwing and marking the whole config malformed.
            let name = try container.decodeIfPresent(String.self, forKey: .key) ?? ""
            guard let key = HIDKey(rawValue: name) else {
                self = .unknown("hidKey(\(name.isEmpty ? "missing key" : name))")
                return
            }
            self = .hidKey(key)

        case "keyPress":
            // A missing/non-numeric keyCode degrades to .unknown like hidKey above —
            // throwing here would mark the whole config malformed and wipe the user's bar.
            if let code = try? container.decode(UInt16.self, forKey: .keyCode) {
                // Unrecognised modifier names are dropped rather than failing the whole config.
                let names = try container.decodeIfPresent([String].self, forKey: .modifiers) ?? []
                self = .keyPress(keyCode: code, modifiers: names.compactMap(KeyModifier.init(rawValue:)))
            } else {
                self = .unknown("keyPress(missing or invalid keyCode)")
            }

        case "appleScript":
            guard let source = try Action.decodeScriptSource(container, inlineKey: .source) else {
                self = .unknown("appleScript(missing source or file)")
                return
            }
            self = .appleScript(source)

        case "shellScript":
            guard let source = try Action.decodeScriptSource(container, inlineKey: .script) else {
                self = .unknown("shellScript(missing script or file)")
                return
            }
            self = .shellScript(source)

        case "openUrl":
            // Same degrade-don't-throw rule: a missing url becomes .unknown so the rest
            // of the config survives.
            if let url = try container.decodeIfPresent(String.self, forKey: .url) {
                self = .openUrl(url)
            } else {
                self = .unknown("openUrl(missing url)")
            }

        case "openApp":
            if let bundleId = try container.decodeIfPresent(String.self, forKey: .bundleId) {
                self = .openApp(.bundleId(bundleId))
            } else if let path = try container.decodeIfPresent(String.self, forKey: .path) {
                self = .openApp(.path(path))
            } else {
                self = .unknown("openApp(missing bundleId or path)")
            }

        case "toggleApp":
            if let bundleId = try container.decodeIfPresent(String.self, forKey: .bundleId) {
                self = .toggleApp(.bundleId(bundleId))
            } else if let path = try container.decodeIfPresent(String.self, forKey: .path) {
                self = .toggleApp(.path(path))
            } else {
                self = .unknown("toggleApp(missing bundleId or path)")
            }

        case "browserMedia":
            let commandName = try container.decodeIfPresent(String.self, forKey: .command) ?? ""
            guard let command = MediaCommand(rawValue: commandName) else {
                self = .unknown("browserMedia(bad command '\(commandName)')")
                return
            }
            let browserName = try container.decodeIfPresent(String.self, forKey: .browser) ?? "auto"
            self = .browserMedia(command: command, browser: BrowserChoice(rawValue: browserName) ?? .auto)

        case "typeText":
            guard let text = try container.decodeIfPresent(String.self, forKey: .text) else {
                self = .unknown("typeText(missing text)")
                return
            }
            // Default to pressing Return so a typed command runs unless the config opts out.
            let enter = try container.decodeIfPresent(Bool.self, forKey: .enter) ?? true
            self = .typeText(text: text, pressEnter: enter)

        case "killPort":
            // No port, or one outside 1…65535, degrades to .unknown like the cases above. The
            // flags are read leniently: a mistyped one falls back to the safe default (ask first,
            // plain quit) rather than failing the whole config.
            guard let number = try? container.decode(Int.self, forKey: .port),
                  let port = UInt16(exactly: number), port > 0 else {
                self = .unknown("killPort(missing or invalid port)")
                return
            }
            let confirm = (try? container.decodeIfPresent(Bool.self, forKey: .confirm)) ?? true
            let force = (try? container.decodeIfPresent(Bool.self, forKey: .force)) ?? false
            self = .killPort(port: port, confirm: confirm, force: force)

        case "toyShortcut":
            // Either id missing, null or the wrong JSON type degrades to .unknown, same as every
            // case above — read leniently (`try?`, not `try`) so a bad value fails just this
            // action, not the whole config. A stale or hand-typo'd (but well-typed) id is resolved
            // against the toy registry at dispatch time, not here — that's a HUD, not a parse error.
            if let toy = ((try? container.decodeIfPresent(String.self, forKey: .toy)) ?? nil),
               let shortcut = ((try? container.decodeIfPresent(String.self, forKey: .shortcut)) ?? nil) {
                self = .toyShortcut(toyId: toy, shortcutId: shortcut)
            } else {
                self = .unknown("toyShortcut(missing toy or shortcut)")
            }

        default:
            self = .unknown(type)
        }
    }

    /// Reads either an inline script string (under `inlineKey`) or a `file` path.
    private static func decodeScriptSource(
        _ container: KeyedDecodingContainer<CodingKeys>,
        inlineKey: CodingKeys
    ) throws -> ScriptSource? {
        if let inline = try container.decodeIfPresent(String.self, forKey: inlineKey) {
            return .inline(inline)
        }
        if let file = try container.decodeIfPresent(String.self, forKey: .file) {
            return .file(file)
        }
        return nil
    }
}

extension Action: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)

        switch self {
        case .hidKey(let key):
            try container.encode("hidKey", forKey: .type)
            try container.encode(key.rawValue, forKey: .key)

        case .keyPress(let keyCode, let modifiers):
            try container.encode("keyPress", forKey: .type)
            try container.encode(keyCode, forKey: .keyCode)
            if !modifiers.isEmpty {
                try container.encode(modifiers.map(\.rawValue), forKey: .modifiers)
            }

        case .appleScript(let source):
            try container.encode("appleScript", forKey: .type)
            try Action.encode(source, into: &container, inlineKey: .source)

        case .shellScript(let source):
            try container.encode("shellScript", forKey: .type)
            try Action.encode(source, into: &container, inlineKey: .script)

        case .openUrl(let url):
            try container.encode("openUrl", forKey: .type)
            try container.encode(url, forKey: .url)

        case .openApp(let target):
            try container.encode("openApp", forKey: .type)
            switch target {
            case .bundleId(let id): try container.encode(id, forKey: .bundleId)
            case .path(let path): try container.encode(path, forKey: .path)
            }

        case .toggleApp(let target):
            try container.encode("toggleApp", forKey: .type)
            switch target {
            case .bundleId(let id): try container.encode(id, forKey: .bundleId)
            case .path(let path): try container.encode(path, forKey: .path)
            }

        case .browserMedia(let command, let browser):
            try container.encode("browserMedia", forKey: .type)
            try container.encode(command.rawValue, forKey: .command)
            try container.encode(browser.rawValue, forKey: .browser)

        case .typeText(let text, let pressEnter):
            try container.encode("typeText", forKey: .type)
            try container.encode(text, forKey: .text)
            try container.encode(pressEnter, forKey: .enter)

        case .killPort(let port, let confirm, let force):
            try container.encode("killPort", forKey: .type)
            try container.encode(port, forKey: .port)
            // Only the non-defaults, so the usual button reads {"type":"killPort","port":3000}.
            if !confirm { try container.encode(false, forKey: .confirm) }
            if force { try container.encode(true, forKey: .force) }

        case .toyShortcut(let toyId, let shortcutId):
            try container.encode("toyShortcut", forKey: .type)
            try container.encode(toyId, forKey: .toy)
            try container.encode(shortcutId, forKey: .shortcut)

        case .unknown(let name):
            // Preserve whatever the user typed so the editor never silently deletes it.
            try container.encode(name, forKey: .type)
        }
    }

    private static func encode(
        _ source: ScriptSource,
        into container: inout KeyedEncodingContainer<CodingKeys>,
        inlineKey: CodingKeys
    ) throws {
        switch source {
        case .inline(let text): try container.encode(text, forKey: inlineKey)
        case .file(let path): try container.encode(path, forKey: .file)
        }
    }
}
