import AppKit
import Carbon.HIToolbox
import os
import SwiftUI
import TinkerCore

private let log = Logger(subsystem: "dev.tinker.app", category: "hotkeys")

/// Says `text` through VoiceOver, when it is on. The recorder's feedback is otherwise a beep and a
/// footer line nothing moves the VoiceOver cursor to.
private func announce(_ text: String) { VoiceOver.announce(text) }

/// The "Shortcuts" section of a toy's Settings page: a row per declared `ToyShortcutSpec`, each with
/// a recorder, Reset to default and Clear. It works whether the toy is on or off, because bindings
/// live in the store (`ShortcutRef.storageKey`); `ToyManager` re-claims a changed key at once while
/// the toy is on. A key another Tinker shortcut already has, or one without ⌘, ⌥ or ⌃, is refused
/// with a beep and a line saying why, and the old binding stays.
struct ToyShortcutsSection: View {
    let manager: ToyManager
    let descriptor: ToyDescriptor
    /// Why the last change was refused. Cleared by the next accepted one.
    @StateBox private var refusal: String?

    var body: some View {
        Section {
            ForEach(descriptor.shortcuts, id: \.id) { spec in
                row(spec, ShortcutRef(toyId: descriptor.id, shortcutId: spec.id))
            }
        } header: {
            Text("Shortcuts")
        } footer: {
            if let refusal {
                WarningLabel(refusal)
            } else if descriptor.shortcuts.allSatisfy(\.isFixed) {
                Text("\(descriptor.metadata.name) uses this key while it is on; it can't be changed.")
            } else {
                Text("Click a shortcut, then press the new keys (Esc cancels, Delete clears). They work in any app while \(descriptor.metadata.name) is on.")
            }
        }
    }

    @ViewBuilder private func row(_ spec: ToyShortcutSpec, _ ref: ShortcutRef) -> some View {
        if spec.isFixed {
            // A key the toy is built around: shown, never recorded. The manager still counts it as
            // taken, so no other toy's recorder can be given it.
            LabeledContent(spec.title, value: manager.binding(for: ref)?.label ?? "")
        } else {
            editableRow(spec, ref)
        }
    }

    private func editableRow(_ spec: ToyShortcutSpec, _ ref: ShortcutRef) -> some View {
        let key = manager.binding(for: ref)
        return LabeledContent {
            HStack(spacing: 4) {
                ShortcutRecorder(manager: manager, title: spec.title, bindingLabel: key?.label,
                                 onRecord: { change(ref, to: $0) }, onClear: { change(ref, to: nil) })
                    .frame(width: 128)
                Button {
                    apply(manager.resetBinding(for: ref), ref)
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .help("Reset to \(spec.defaultKey?.label ?? "none")")
                .accessibilityLabel("Reset \(spec.title) to \(spec.defaultKey?.label ?? "no shortcut")")
                .disabled(!manager.isCustomized(ref))
                Button {
                    change(ref, to: nil)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .help("Clear")
                .accessibilityLabel("Clear \(spec.title)")
                .disabled(key == nil)
            }
            .buttonStyle(.borderless)
        } label: {
            Text(spec.title)
            if let other = manager.conflict(for: ref) {
                // Only reachable through saved values that predate a toy's default: only one of
                // the two can be claimed, so say which other one to change.
                WarningLabel("Also bound to \(describe(other)), so only one of them works.")
                    .font(.callout)   // a Label doesn't get LabeledContent's second-line size
            }
        }
    }

    private func change(_ ref: ShortcutRef, to key: KeyCombo?) {
        apply(manager.setBinding(key, for: ref), ref)
    }

    private func apply(_ result: ShortcutRefusal?, _ ref: ShortcutRef) {
        guard let result else {
            refusal = nil
            let bound = manager.binding(for: ref)?.displayString ?? "nothing"
            let origin = manager.isCustomized(ref) ? "" : " (default)"
            log.notice("\(ref.globalId, privacy: .public) bound to \(bound, privacy: .public)\(origin, privacy: .public)")
            return
        }
        NSSound.beep()
        let message: String
        switch result {
        case .taken(let key, by: let owner):
            message = "\(key.label) is already the shortcut for \(describe(owner))."
        case .needsModifier(let key):
            message = "\(key.label) on its own would stop that key working in every app. Add ⌘, ⌥ or ⌃."
        case .unknownShortcut:
            message = "That shortcut no longer exists."
        case .fixed:
            message = "That key is part of what this toy does, so it can't be changed."
        }
        refusal = message
        announce(message)
        log.info("\(ref.globalId, privacy: .public) refused: \(message, privacy: .public)")
    }

    /// "Auto Clicker › Start/stop auto-clicking", or just the title within this toy.
    private func describe(_ ref: ShortcutRef) -> String {
        let title = manager.shortcutSpec(ref)?.title ?? ref.shortcutId
        guard ref.toyId != descriptor.id else { return "“\(title)”" }
        let toy = manager.descriptor(id: ref.toyId)?.metadata.name ?? ref.toyId
        return "\(toy) › \(title)"
    }
}

/// A push button showing the current binding. Clicked, it records: the next key pressed with ⌘, ⌥
/// or ⌃ (or an F-key) is offered to `onRecord`; Esc cancels, Delete clears, and clicking away or
/// leaving the window stops. While it records, Tinker's hotkeys are suspended, so pressing a key
/// Tinker already holds reaches the recorder (and is refused as taken) instead of firing.
private struct ShortcutRecorder: NSViewRepresentable {
    let manager: ToyManager
    let title: String
    let bindingLabel: String?
    let onRecord: (KeyCombo) -> Void
    let onClear: () -> Void

    func makeNSView(context: Context) -> ShortcutRecorderButton {
        let button = ShortcutRecorderButton()
        updateNSView(button, context: context)
        return button
    }

    func updateNSView(_ button: ShortcutRecorderButton, context: Context) {
        button.shortcutTitle = title
        button.bindingLabel = bindingLabel
        button.onRecord = onRecord
        button.onClear = onClear
        button.suspendHotkeys = { [weak manager] in manager?.suspendHotkeys() }
    }
}

private final class ShortcutRecorderButton: NSButton {
    var shortcutTitle = "" { didSet { refresh() } }
    var bindingLabel: String? { didSet { if bindingLabel != oldValue { refresh() } } }
    var onRecord: ((KeyCombo) -> Void)?
    var onClear: (() -> Void)?
    var suspendHotkeys: (() -> CancelHandle?)?

    private var isRecording = false
    private var heldModifiers: KeyCombo.Modifiers = []
    /// Only while recording: a local monitor sees keys before the menu's key equivalents and the
    /// window's own handling, and costs nothing once removed.
    private var monitor: Any?
    private var suspension: CancelHandle?
    private var resignKeyObserver: NSObjectProtocol?

    init() {
        super.init(frame: .zero)
        bezelStyle = .push
        setButtonType(.momentaryPushIn)
        target = self
        action = #selector(clicked)
        toolTip = "Click, then press the new shortcut. Esc cancels; Delete clears."
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var acceptsFirstResponder: Bool { true }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        // The pane was rebuilt or the window closed mid-recording: give the keys back.
        if newWindow == nil { stopRecording(resign: false) }
        super.viewWillMove(toWindow: newWindow)
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { stopRecording(resign: false) }
        return resigned
    }

    @objc private func clicked() {
        if isRecording { stopRecording(resign: true) } else { startRecording() }
    }

    private func startRecording() {
        guard let window, window.makeFirstResponder(self) else { return }
        isRecording = true
        heldModifiers = []
        suspension = suspendHotkeys?()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .leftMouseDown]) { [weak self] event in
            let swallow = MainActor.assumeIsolated { self?.swallows(event) ?? false }
            return swallow ? nil : event
        }
        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopRecording(resign: true) }
        }
        refresh()
        announce("Recording. Press the new shortcut; Escape cancels, Delete clears.")
    }

    /// Idempotent. `resign` also gives up first responder; not from inside `resignFirstResponder`.
    private func stopRecording(resign: Bool) {
        guard isRecording else { return }
        isRecording = false
        heldModifiers = []
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let resignKeyObserver { NotificationCenter.default.removeObserver(resignKeyObserver) }
        resignKeyObserver = nil
        suspension?.cancel()
        suspension = nil
        if resign, window?.firstResponder === self { window?.makeFirstResponder(nil) }
        refresh()
    }

    /// Handles an event while recording. True swallows it: no key reaches the window or the menu.
    private func swallows(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown:
            // A click on this button is its own action (which stops); anywhere else stops too.
            if event.window !== window || !bounds.contains(convert(event.locationInWindow, from: nil)) {
                stopRecording(resign: true)
            }
            return false
        case .flagsChanged:
            heldModifiers = KeyCombo.Modifiers(event.modifierFlags)
            refresh()
            return true
        case .keyDown:
            if event.isARepeat { return true }
            let modifiers = KeyCombo.Modifiers(event.modifierFlags)
            if modifiers.isEmpty {
                switch Int(event.keyCode) {
                case kVK_Escape:
                    stopRecording(resign: true)
                    return true
                case kVK_Delete, kVK_ForwardDelete:
                    onClear?()
                    stopRecording(resign: true)
                    return true
                default:
                    break
                }
            }
            // Offered while hotkeys are still suspended, so resuming claims the new key once
            // rather than the old one and then the new.
            onRecord?(KeyCombo(keyCode: event.keyCode, modifiers: modifiers))
            stopRecording(resign: true)
            return true
        default:
            return false
        }
    }

    private func refresh() {
        let text: String
        if isRecording {
            text = heldModifiers.isEmpty ? "Type shortcut…" : KeyCombo(keyCode: 0, modifiers: heldModifiers).modifierSymbols + "…"
        } else {
            text = bindingLabel ?? "None"
        }
        title = text
        bezelColor = isRecording ? .controlAccentColor : nil
        setAccessibilityLabel("\(shortcutTitle) shortcut")
        let value = isRecording ? "Recording" : (bindingLabel ?? "None")
        if value != accessibilityValue() as? String {
            setAccessibilityValue(value)
            NSAccessibility.post(element: self, notification: .valueChanged)
        }
    }
}
