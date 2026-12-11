import AppKit
import TinkerCore
import TouchBarCore
import SwiftUI

/// The **"＋ New button"** wizard — the single guided entry point for creating a custom button,
/// replacing the old flow of picking a generic "Button" from the "+ Add item" catalogue and then
/// hunting through the Inspector below for the right `Action` case. Three steps on one scrolling
/// sheet: what should this button do (`ButtonIntent`), that intent's one field, then a name + icon
/// — each reusing the exact editors the Inspector already uses, so the result is byte-identical
/// to a hand-made button.
///
/// Everything lives in local `@State` until "Add to bar": nothing touches `EditorModel` (and so
/// nothing reaches disk, autosave debounce or not) until the user explicitly confirms. Cancel —
/// or dismissing the sheet any other way — simply discards this view's state.
struct NewButtonWizard: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss

    @StateBox private var intent: ButtonIntent?
    /// Only meaningful once `intent != nil`; reset to `intent.defaultAction` on every intent
    /// change so switching intents never carries over a stale field from a different shape.
    @StateBox private var action: Action = .openUrl("")
    @StateBox private var title = ""
    /// Guards the auto-fill: title tracks `ButtonIntent.suggestedTitle(for:)` until the user
    /// types their own, then it's theirs for good.
    @StateBox private var titleWasEdited = false
    @StateBox private var icon: String?
    /// `pressKey`'s own validity flag. macOS keyCode 0 is the letter A — a legitimately captured
    /// bare `A` — so `keyCode != 0` cannot mean "was a key captured?". This is set the moment
    /// `KeyCaptureField` reports a change through its bindings, independent of what value it
    /// reports.
    @StateBox private var keyCaptured = false

    var body: some View {
        VStack(spacing: 0) {
            Text("New button")
                .font(.title3.bold())
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 2)

            Form {
                Section("What should this button do?") {
                    ForEach(ButtonIntent.all, id: \.self) { candidate in
                        intentRow(candidate)
                    }
                }

                if let intent {
                    Section {
                        fieldEditor(for: intent)
                    } header: {
                        Text(intent.title)
                    } footer: {
                        Text(intent.explanation)
                    }

                    Section("Name and icon") {
                        TextField("Title", text: Binding(
                            get: { title },
                            set: { title = $0; titleWasEdited = true }
                        ))
                        iconMenu
                    }
                }
            }
            .formStyle(.grouped)

            Divider()
            footer
        }
        .frame(width: 480, height: 620)
        .onChange(of: action) { _, newAction in
            guard !titleWasEdited else { return }
            title = Self.suggestedTitle(for: newAction)
        }
    }

    /// `ButtonIntent.suggestedTitle`, plus the one shape it can't title on its own: a Tinker
    /// shortcut's friendly name lives in the running `ToyManager`'s registered specs, not in
    /// TouchBarCore, which only ever sees the toy/shortcut ids.
    private static func suggestedTitle(for action: Action) -> String {
        if case .toyShortcut(let toyId, let shortcutId) = action,
           let title = ActionDispatcher.toyManager?.shortcutSpec(ShortcutRef(toyId: toyId, shortcutId: shortcutId))?.title {
            return title
        }
        return ButtonIntent.suggestedTitle(for: action)
    }

    // MARK: - Step 1: intent

    @ViewBuilder
    private func intentRow(_ candidate: ButtonIntent) -> some View {
        let selected = intent == candidate
        Button {
            selectIntent(candidate)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(candidate.title).fontWeight(.medium)
                    Text(candidate.explanation)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
    }

    /// Picking an intent (including re-picking the one already selected) always starts that
    /// intent's field fresh from its `defaultAction` — carrying over a stale value from a
    /// differently-shaped action would make no sense once the field itself has changed kind.
    private func selectIntent(_ newIntent: ButtonIntent) {
        intent = newIntent
        keyCaptured = false
        action = Self.defaultAction(for: newIntent)
    }

    /// `ButtonIntent.defaultAction`, plus the one shape it can't fill in on its own: a Tinker
    /// shortcut, whose registry lives in the running `ToyManager`, not in TouchBarCore. Picks the
    /// first registered shortcut, so the picker below never opens on a blank selection when at
    /// least one toy declares one.
    private static func defaultAction(for intent: ButtonIntent) -> Action {
        guard intent == .toyShortcut, let first = ActionDispatcher.firstToyShortcutAction() else {
            return intent.defaultAction
        }
        return first
    }

    // MARK: - Step 2: the intent's field

    /// Shows ONLY the field for the selected intent, reusing the same editors the Inspector's
    /// `ActionEditor` uses for the equivalent `Action` case — `ScriptSourceEditor`, `OpenAppEditor`
    /// and `KeyCaptureField` are composed here, not reimplemented.
    @ViewBuilder
    private func fieldEditor(for intent: ButtonIntent) -> some View {
        switch intent {
        case .openApp, .toggleApp:
            OpenAppEditor(target: appTarget) { newTarget in
                action = (intent == .openApp) ? .openApp(newTarget) : .toggleApp(newTarget)
            }

        case .openUrl:
            TextField("URL", text: Binding(
                get: { if case .openUrl(let url) = action { return url }; return "" },
                set: { action = .openUrl($0) }
            ), prompt: Text("https://example.com"))

        case .runCommand:
            ScriptSourceEditor(source: scriptSource) { action = .shellScript($0) }

        case .runAppleScript:
            ScriptSourceEditor(source: scriptSource, inlineLabel: "Source") { action = .appleScript($0) }

        case .pressKey:
            KeyCaptureField(keyCode: pressKeyCode, modifiers: pressKeyModifiers)

        case .typeText:
            if case .typeText(let text, let pressEnter) = action {
                TextField("Text to type", text: Binding(
                    get: { text },
                    set: { action = .typeText(text: $0, pressEnter: pressEnter) }
                ), axis: .vertical)
                    .lineLimit(1...4)
                    .font(.system(.body, design: .monospaced))
                Toggle("Press Return after", isOn: Binding(
                    get: { pressEnter },
                    set: { action = .typeText(text: text, pressEnter: $0) }
                ))
                .toggleStyle(.checkbox)
            }

        case .mediaKey:
            if case .hidKey(let key) = action {
                Picker("Key", selection: Binding(
                    get: { key },
                    set: { action = .hidKey($0) }
                )) {
                    ForEach(HIDKey.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }

        case .browserVideo:
            if case .browserMedia(let command, let browser) = action {
                Picker("Command", selection: Binding(
                    get: { command },
                    set: { action = .browserMedia(command: $0, browser: browser) }
                )) {
                    ForEach(MediaCommand.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Picker("Browser", selection: Binding(
                    get: { browser },
                    set: { action = .browserMedia(command: command, browser: $0) }
                )) {
                    ForEach(BrowserChoice.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }

        case .freePort:
            if case .killPort(let port, let confirm, let force) = action {
                KillPortEditor(port: port, confirm: confirm, force: force) {
                    action = .killPort(port: $0, confirm: $1, force: $2)
                }
            }

        case .toyShortcut:
            if case .toyShortcut(let toyId, let shortcutId) = action {
                ToyShortcutPicker(toyId: toyId, shortcutId: shortcutId) { newToy, newShortcut in
                    action = .toyShortcut(toyId: newToy, shortcutId: newShortcut)
                }
            }
        }
    }

    /// The current action's app target, for `openApp`/`toggleApp`. Falls back to an empty bundle
    /// id if `action` isn't one of those two shapes, which never happens in practice — the field
    /// only renders for the matching intent, and `selectIntent` always resets `action` in lockstep.
    private var appTarget: OpenAppTarget {
        switch action {
        case .openApp(let target), .toggleApp(let target): return target
        default: return .bundleId("")
        }
    }

    /// Same fallback reasoning as `appTarget`, for `runCommand`/`runAppleScript`.
    private var scriptSource: ScriptSource {
        switch action {
        case .shellScript(let source), .appleScript(let source): return source
        default: return .inline("")
        }
    }

    /// Wraps `keyCode` so both halves of a captured combo funnel through one place. A real
    /// capture marks `keyCaptured`; a CLEARED field (keyCode 0 + no modifiers — what
    /// KeyCaptureField's Clear button writes) un-marks it, so "Add to bar" stays disabled
    /// instead of committing an empty `.keyPress(keyCode: 0)` (= letter A).
    private var pressKeyCode: Binding<UInt16> {
        Binding(
            get: { if case .keyPress(let code, _) = action { return code }; return 0 },
            set: { newCode in
                let modifiers: [KeyModifier] = { if case .keyPress(_, let m) = action { return m }; return [] }()
                action = .keyPress(keyCode: newCode, modifiers: modifiers)
                keyCaptured = !(newCode == 0 && modifiers.isEmpty)
            }
        )
    }

    private var pressKeyModifiers: Binding<[KeyModifier]> {
        Binding(
            get: { if case .keyPress(_, let modifiers) = action { return modifiers }; return [] },
            set: { newModifiers in
                let code: UInt16 = { if case .keyPress(let c, _) = action { return c }; return 0 }()
                action = .keyPress(keyCode: code, modifiers: newModifiers)
                keyCaptured = !(code == 0 && newModifiers.isEmpty)
            }
        )
    }

    // MARK: - Step 3: name and icon

    /// Same menu the Inspector offers for an existing button's icon, just bound to this wizard's
    /// local state instead of `model.updateSelected`.
    private var iconMenu: some View {
        LabeledContent("Icon") {
            Menu {
                Button("None — show the title") { icon = nil }
                Divider()
                ForEach(TemplateIcons.names, id: \.self) { name in
                    Button {
                        icon = name
                    } label: {
                        if let image = IconLibrary.image(named: name) {
                            Label { Text(IconLibrary.displayName(for: name)) } icon: { Image(nsImage: image) }
                        } else {
                            Text(IconLibrary.displayName(for: name))
                        }
                    }
                }
            } label: {
                Text(icon.map(IconLibrary.displayName(for:)) ?? "None — show the title")
            }
            .menuStyle(.borderlessButton)
            .frame(maxWidth: 220)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Add to bar") { commit() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!canAdd)
        }
        .padding(16)
    }

    /// Whether `action` is meaningfully filled in: non-empty app target / URL / command / text;
    /// the explicit `keyCaptured` flag for `pressKey` (never `keyCode != 0` — see its doc);
    /// media and browser-video intents have no field left to leave blank, so they're always valid.
    private var canAdd: Bool {
        guard intent != nil else { return false }
        switch action {
        case .openApp(let target), .toggleApp(let target):
            return !isBlank(target)
        case .openUrl(let url):
            return !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .shellScript(let source), .appleScript(let source):
            return !isBlank(source)
        case .keyPress:
            return keyCaptured
        case .typeText(let text, _):
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .hidKey, .browserMedia:
            return true
        case .killPort(let port, _, _):
            return port > 0
        case .toyShortcut(let toyId, let shortcutId):
            return !toyId.trimmingCharacters(in: .whitespaces).isEmpty
                && !shortcutId.trimmingCharacters(in: .whitespaces).isEmpty
        case .unknown:
            return false
        }
    }

    private func isBlank(_ target: OpenAppTarget) -> Bool {
        switch target {
        case .bundleId(let id): return id.trimmingCharacters(in: .whitespaces).isEmpty
        case .path(let path): return path.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    private func isBlank(_ source: ScriptSource) -> Bool {
        switch source {
        case .inline(let text): return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .file(let path): return path.trimmingCharacters(in: .whitespaces).isEmpty
        }
    }

    // MARK: - Commit

    /// Appends a new `.button` row and writes this wizard's local state into it through the
    /// model's existing update path — `append` then `updateSelected`, the same two calls any
    /// other caller uses — so the result is indistinguishable from a hand-made button. This is
    /// the only place this view ever touches `model`.
    private func commit() {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = trimmed.isEmpty ? ButtonIntent.suggestedTitle(for: action) : trimmed

        model.append(.button(title: finalTitle))
        model.updateSelected { item in
            item = item.with(icon: .some(icon), tap: .some(action))
        }
        dismiss()
    }
}
