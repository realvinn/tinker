import TinkerCore
import TouchBarCore
import SwiftUI

/// The action kinds a user can pick. `.unknown` is deliberately absent: it exists only to
/// preserve something we failed to parse, and must never be authored on purpose.
enum ActionKind: String, CaseIterable, Identifiable {
    case none
    case hidKey
    case keyPress
    case shellScript
    case appleScript
    case openUrl
    case openApp
    case toggleApp
    case browserMedia
    case typeText
    case killPort
    case toyShortcut

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: return "None"
        case .hidKey: return "Media / system key"
        case .keyPress: return "Key press"
        case .shellScript: return "Shell script"
        case .appleScript: return "AppleScript"
        case .openUrl: return "Open URL"
        case .openApp: return "Open app"
        case .toggleApp: return "Toggle app (show / hide)"
        case .browserMedia: return "Browser video (YouTube/Netflix)"
        case .typeText: return "Type text / command"
        case .killPort: return "Free a port (quit its server)"
        case .toyShortcut: return "Tinker shortcut"
        }
    }

    init(_ action: Action?) {
        switch action {
        case .none: self = .none
        case .hidKey: self = .hidKey
        case .keyPress: self = .keyPress
        case .shellScript: self = .shellScript
        case .appleScript: self = .appleScript
        case .openUrl: self = .openUrl
        case .openApp: self = .openApp
        case .toggleApp: self = .toggleApp
        case .browserMedia: self = .browserMedia
        case .typeText: self = .typeText
        case .killPort: self = .killPort
        case .toyShortcut: self = .toyShortcut
        case .unknown: self = .none
        }
    }

    /// A sensible starting value when the user switches the action kind.
    var defaultAction: Action? {
        switch self {
        case .none: return nil
        case .hidKey: return .hidKey(.playPause)
        case .keyPress: return .keyPress(keyCode: 53, modifiers: [])
        case .shellScript: return .shellScript(.inline(""))
        case .appleScript: return .appleScript(.inline(""))
        case .openUrl: return .openUrl("")
        case .openApp: return .openApp(.bundleId(""))
        case .toggleApp: return .toggleApp(.bundleId(""))
        case .browserMedia: return .browserMedia(command: .playPause, browser: .auto)
        case .typeText: return .typeText(text: "", pressEnter: true)
        case .killPort: return .killPort(port: 3000, confirm: true, force: false)
        // The first registered shortcut, so the picker below never opens on a blank selection
        // when at least one toy declares one.
        case .toyShortcut: return ActionDispatcher.firstToyShortcutAction() ?? .toyShortcut(toyId: "", shortcutId: "")
        }
    }
}

/// Edits one action slot (`tap` or `longTap`).
struct ActionEditor: View {
    let title: String
    let action: Action?
    let onChange: (Action?) -> Void

    private var kind: ActionKind { ActionKind(action) }

    var body: some View {
        Section(title) {
            // Label hidden: the section header already says which slot this edits, so a second
            // "Action" label in the row is noise.
            Picker("Action", selection: Binding(
                get: { kind },
                set: { onChange($0.defaultAction) }
            )) {
                ForEach(ActionKind.allCases) { Text($0.label).tag($0) }
            }
            .labelsHidden()

            switch action {
            case .hidKey(let key):
                Picker("Key", selection: Binding(
                    get: { key },
                    set: { onChange(.hidKey($0)) }
                )) {
                    ForEach(HIDKey.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }

            case .keyPress(let code, let modifiers):
                TextField("Key code", value: Binding(
                    get: { code },
                    set: { onChange(.keyPress(keyCode: $0, modifiers: modifiers)) }
                ), format: .number)
                ModifierToggles(modifiers: modifiers) {
                    onChange(.keyPress(keyCode: code, modifiers: $0))
                }
                Text("53 = esc · 8 = C · 48 = tab")
                    .font(.caption).foregroundStyle(.secondary)

            case .shellScript(let source):
                ScriptSourceEditor(source: source) { onChange(.shellScript($0)) }

            case .appleScript(let source):
                ScriptSourceEditor(source: source, inlineLabel: "Source") { onChange(.appleScript($0)) }

            case .openUrl(let url):
                TextField("URL", text: Binding(get: { url }, set: { onChange(.openUrl($0)) }))

            case .openApp(let target):
                OpenAppEditor(target: target) { onChange(.openApp($0)) }

            case .toggleApp(let target):
                OpenAppEditor(target: target) { onChange(.toggleApp($0)) }
                Text("tap to show; tap again to hide and return")
                    .font(.caption).foregroundStyle(.secondary)

            case .browserMedia(let command, let browser):
                Picker("Command", selection: Binding(
                    get: { command },
                    set: { onChange(.browserMedia(command: $0, browser: browser)) }
                )) {
                    ForEach(MediaCommand.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Picker("Browser", selection: Binding(
                    get: { browser },
                    set: { onChange(.browserMedia(command: command, browser: $0)) }
                )) {
                    ForEach(BrowserChoice.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Text("needs 'Allow JavaScript from Apple Events' in the browser")
                    .font(.caption).foregroundStyle(.secondary)

            case .typeText(let text, let pressEnter):
                TextField("Text to type", text: Binding(
                    get: { text },
                    set: { onChange(.typeText(text: $0, pressEnter: pressEnter)) }
                ), axis: .vertical)
                    .lineLimit(1...4)
                    .font(.system(.body, design: .monospaced))
                Toggle("Press Return after", isOn: Binding(
                    get: { pressEnter },
                    set: { onChange(.typeText(text: text, pressEnter: $0)) }
                ))
                .toggleStyle(.checkbox)
                Text("types into the frontmost app (e.g. Terminal); needs Accessibility")
                    .font(.caption).foregroundStyle(.secondary)

            case .killPort(let port, let confirm, let force):
                KillPortEditor(port: port, confirm: confirm, force: force) {
                    onChange(.killPort(port: $0, confirm: $1, force: $2))
                }

            case .toyShortcut(let toyId, let shortcutId):
                ToyShortcutPicker(toyId: toyId, shortcutId: shortcutId) { newToy, newShortcut in
                    onChange(.toyShortcut(toyId: newToy, shortcutId: newShortcut))
                }

            case .unknown(let name):
                WarningLabel("Unrecognised action: \(name)")

            case .none:
                EmptyView()
            }
        }
    }
}

/// The kill-port fields: the port, whether to ask first, and whether to force quit. Shared by the
/// Inspector and the New Button wizard, so both write the same action.
struct KillPortEditor: View {
    let port: UInt16
    let confirm: Bool
    let force: Bool
    let onChange: (_ port: UInt16, _ confirm: Bool, _ force: Bool) -> Void

    var body: some View {
        // An Int field so an out-of-range entry is simply not taken (the old port stays), rather
        // than wrapping; no grouping, so 8080 doesn't read "8,080".
        TextField("Port", value: Binding(
            get: { Int(port) },
            set: { if let newPort = UInt16(exactly: $0), newPort > 0 { onChange(newPort, confirm, force) } }
        ), format: .number.grouping(.never), prompt: Text("3000"))
            .monospacedDigit()
        Toggle("Ask before quitting", isOn: Binding(
            get: { confirm },
            set: { onChange(port, $0, force) }
        ))
        .toggleStyle(.checkbox)
        Toggle("Force quit (no chance to clean up)", isOn: Binding(
            get: { force },
            set: { onChange(port, confirm, $0) }
        ))
        .toggleStyle(.checkbox)
        Text("Quits your own programs listening on this TCP port; an app (OrbStack, Spotify) only with Ask before quitting on. Never Tinker, macOS's own or other users' processes.")
            .font(.caption).foregroundStyle(.secondary)
    }
}

/// Picks a registered toy's shortcut for a `.toyShortcut` action: one row per declared
/// `ToyShortcutSpec`, grouped by toy and titled from the spec — so a toy's shortcuts show up here
/// the moment it registers one, with no editor change needed. Shared by the Inspector and the New
/// Button wizard, so both write the same action.
struct ToyShortcutPicker: View {
    let toyId: String
    let shortcutId: String
    let onChange: (_ toyId: String, _ shortcutId: String) -> Void

    private var descriptors: [ToyDescriptor] {
        (ActionDispatcher.toyManager?.descriptors ?? []).filter { $0.shortcuts.contains(where: \.isTappable) }
    }

    /// A button sends one tap, with no release after it, so the hold-to-talk shortcut (it would
    /// listen until stopped some other way) and the fixed ones (a key the toy guards, not a command)
    /// are left out.
    private func tappable(_ descriptor: ToyDescriptor) -> [ToyShortcutSpec] {
        descriptor.shortcuts.filter(\.isTappable)
    }

    var body: some View {
        if descriptors.isEmpty {
            Text("No toy has a shortcut to run yet.")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Picker("Shortcut", selection: Binding(
                get: { ShortcutRef(toyId: toyId, shortcutId: shortcutId) },
                set: { onChange($0.toyId, $0.shortcutId) }
            )) {
                ForEach(descriptors, id: \.id) { descriptor in
                    Section(descriptor.metadata.name) {
                        ForEach(tappable(descriptor), id: \.id) { shortcut in
                            Text(shortcut.title)
                                .tag(ShortcutRef(toyId: descriptor.id, shortcutId: shortcut.id))
                        }
                    }
                }
            }
            Text("Works even with no key bound to it. If the toy is off when the button is tapped, Tinker says so instead of doing nothing.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct ModifierToggles: View {
    let modifiers: [KeyModifier]
    let onChange: ([KeyModifier]) -> Void

    var body: some View {
        HStack {
            ForEach(KeyModifier.allCases, id: \.self) { modifier in
                Toggle(modifier.rawValue, isOn: Binding(
                    get: { modifiers.contains(modifier) },
                    set: { isOn in
                        var next = modifiers.filter { $0 != modifier }
                        if isOn { next.append(modifier) }
                        // Keep a canonical order so the JSON doesn't churn.
                        onChange(KeyModifier.allCases.filter(next.contains))
                    }
                ))
                .toggleStyle(.checkbox)
            }
        }
    }
}

struct ScriptSourceEditor: View {
    let source: ScriptSource
    var inlineLabel: String = "Script"
    let onChange: (ScriptSource) -> Void

    private var isFile: Bool { if case .file = source { return true } else { return false } }

    var body: some View {
        Picker("Script from", selection: Binding(
            get: { isFile },
            set: { onChange($0 ? .file("") : .inline("")) }
        )) {
            Text("Typed here").tag(false)
            Text("A file").tag(true)
        }
        .pickerStyle(.segmented)

        switch source {
        case .inline(let text):
            TextField(inlineLabel, text: Binding(get: { text }, set: { onChange(.inline($0)) }),
                      axis: .vertical)
                .lineLimit(2...6)
                .font(.system(.body, design: .monospaced))
        case .file(let path):
            TextField("Path", text: Binding(get: { path }, set: { onChange(.file($0)) }))
                .font(.system(.body, design: .monospaced))
        }
    }
}

struct OpenAppEditor: View {
    let target: OpenAppTarget
    let onChange: (OpenAppTarget) -> Void

    @StateBox private var choosing = false

    var body: some View {
        // The friendly path: pick from the Mac's installed/running apps.
        HStack(spacing: 8) {
            if let icon = AppTargetDisplay.icon(target) {
                Image(nsImage: icon).resizable().frame(width: 18, height: 18)
            }
            Text(AppTargetDisplay.name(target)).lineLimit(1)
            Spacer()
            Button("Choose app…") { choosing = true }
                .popover(isPresented: $choosing) {
                    AppPickerView { app in
                        onChange(app.target)
                        choosing = false
                    }
                }
        }

        // The raw escape hatch, still editable for apps the scan can't see.
        switch target {
        case .bundleId(let id):
            TextField("Bundle ID", text: Binding(get: { id }, set: { onChange(.bundleId($0)) }),
                      prompt: Text("com.apple.Safari"))
                .font(.system(.body, design: .monospaced))
        case .path(let path):
            TextField("Path", text: Binding(get: { path }, set: { onChange(.path($0)) }),
                      prompt: Text("/Applications/Safari.app"))
                .font(.system(.body, design: .monospaced))
        }
    }
}
