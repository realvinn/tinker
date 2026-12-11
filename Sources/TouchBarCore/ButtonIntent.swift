import Foundation

/// A plain-English outcome for a Touch Bar button, as offered by the "what should this button
/// do?" wizard. `Action` is the technical representation the config actually stores; `ButtonIntent`
/// is the user-facing translation layer on top of it — one case per thing a person would say they
/// want ("open an app", "run a command"), each carrying a label, an explanation, a valid empty
/// starting `Action`, and enough smarts to suggest a title from whatever the user fills in.
public enum ButtonIntent: String, CaseIterable, Equatable {
    case openApp, toggleApp, openUrl, runCommand, pressKey, typeText, mediaKey, browserVideo, runAppleScript
    case freePort
    case toyShortcut

    /// All intents, most-common-first — the order the wizard should present them in.
    public static var all: [ButtonIntent] { allCases }

    public var title: String {
        switch self {
        case .openApp: return "Open an app"
        case .toggleApp: return "Show / hide an app"
        case .openUrl: return "Open a website"
        case .runCommand: return "Run a command"
        case .pressKey: return "Press a key"
        case .typeText: return "Type some text"
        case .mediaKey: return "Media / system key"
        case .browserVideo: return "Control browser video"
        case .runAppleScript: return "Run an AppleScript"
        case .freePort: return "Free up a port"
        case .toyShortcut: return "Run a Tinker shortcut"
        }
    }

    public var explanation: String {
        switch self {
        case .openApp:
            return "Launches the app, or brings it to the front if it's already running."
        case .toggleApp:
            return "Brings the app to the front, or hides it if it is already frontmost."
        case .openUrl:
            return "Opens the address in your default browser."
        case .runCommand:
            return "Runs a shell command in the background."
        case .pressKey:
            return "Sends a keyboard shortcut to the frontmost app."
        case .typeText:
            return "Types the text into the frontmost app, as if you'd typed it yourself."
        case .mediaKey:
            return "Sends a media or system key, like volume, brightness, or playback."
        case .browserVideo:
            return "Controls video playback in a browser tab (YouTube, Netflix, and the like)."
        case .runAppleScript:
            return "Runs an AppleScript."
        case .freePort:
            return "Quits the program listening on a port, like a dev server left running on 3000. Leaves Tinker, macOS and other users' processes alone, and asks before quitting an app."
        case .toyShortcut:
            return "Runs one of Tinker's own shortcuts — Keep Awake's \"Start/stop keeping awake\", Per-App Audio's \"Mute or unmute the front app\", or any other toy's — whether or not a key is bound to it."
        }
    }

    /// An empty-but-valid starting `Action` for this intent — enough to round-trip back through
    /// `init(action:)`, with fields the wizard's next step fills in.
    public var defaultAction: Action {
        switch self {
        case .openApp: return .openApp(.bundleId(""))
        case .toggleApp: return .toggleApp(.bundleId(""))
        case .openUrl: return .openUrl("")
        case .runCommand: return .shellScript(.inline(""))
        case .pressKey: return .keyPress(keyCode: 0, modifiers: [])
        case .typeText: return .typeText(text: "", pressEnter: false)
        case .mediaKey: return .hidKey(.volumeUp)
        case .browserVideo: return .browserMedia(command: .playPause, browser: .auto)
        case .runAppleScript: return .appleScript(.inline(""))
        case .freePort: return .killPort(port: 3000, confirm: true, force: false)
        case .toyShortcut: return .toyShortcut(toyId: "", shortcutId: "")
        }
    }

    /// Maps an `Action` back to the intent that produces that shape of action. `nil` for
    /// `.unknown`, which has no plain-English outcome to offer.
    public init?(action: Action) {
        switch action {
        case .openApp: self = .openApp
        case .toggleApp: self = .toggleApp
        case .openUrl: self = .openUrl
        case .shellScript: self = .runCommand
        case .keyPress: self = .pressKey
        case .typeText: self = .typeText
        case .hidKey: self = .mediaKey
        case .browserMedia: self = .browserVideo
        case .appleScript: self = .runAppleScript
        case .killPort: self = .freePort
        case .toyShortcut: self = .toyShortcut
        case .unknown: return nil
        }
    }

    /// Derives a button title from the action's own content, so the user almost never has to
    /// type one: the app name from a bundle id or path, the URL's host, the first line of a
    /// script, or the text itself. Falls back to the intent's `title` when nothing usable can be
    /// pulled from the action (e.g. it's still blank) — this never returns an empty string.
    public static func suggestedTitle(for action: Action) -> String {
        let candidate: String
        switch action {
        case .openApp(let target), .toggleApp(let target):
            candidate = appName(from: target)
        case .openUrl(let url):
            candidate = urlHost(from: url)
        case .typeText(let text, _):
            candidate = text
        case .shellScript(let source), .appleScript(let source):
            candidate = firstLine(of: source)
        case .killPort(let port, _, _):
            candidate = "Kill :\(port)"
        case .keyPress, .hidKey, .browserMedia, .unknown:
            candidate = ""
        // The toy/shortcut ids carry no display name here — TouchBarCore has no toy registry to
        // resolve them against — so this falls back to the intent's own title below; the app
        // layer, which does have one, titles it better before the user ever sees this fallback.
        case .toyShortcut:
            candidate = ""
        }

        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ButtonIntent(action: action)?.title ?? "New Button"
        }
        return truncate(trimmed, limit: 20)
    }

    // MARK: - suggestedTitle helpers

    private static func appName(from target: OpenAppTarget) -> String {
        switch target {
        case .bundleId(let id):
            guard let last = id.split(separator: ".").last, !last.isEmpty else { return "" }
            return capitalizeFirstLetter(String(last))
        case .path(let path):
            var name = URL(fileURLWithPath: path).lastPathComponent
            if name.hasSuffix(".app") {
                name = String(name.dropLast(4))
            }
            return name
        }
    }

    private static func urlHost(from urlString: String) -> String {
        guard let url = URL(string: urlString), let host = url.host, !host.isEmpty else { return "" }
        if host.hasPrefix("www.") {
            return String(host.dropFirst(4))
        }
        return host
    }

    private static func firstLine(of source: ScriptSource) -> String {
        switch source {
        case .inline(let text):
            return text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                .first.map(String.init) ?? ""
        case .file(let path):
            return URL(fileURLWithPath: path).lastPathComponent
        }
    }

    private static func capitalizeFirstLetter(_ s: String) -> String {
        guard let first = s.first else { return s }
        return first.uppercased() + s.dropFirst()
    }

    private static func truncate(_ s: String, limit: Int) -> String {
        guard s.count > limit else { return s }
        let end = s.index(s.startIndex, offsetBy: limit - 1)
        return String(s[..<end]) + "…"
    }
}
