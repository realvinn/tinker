import AppKit
import SwiftUI
import TinkerCore
import TouchBarCore
import os

private let log = Logger(subsystem: "dev.tinker.app", category: "dictation")

/// Dictation toy: press a shortcut, speak, and the words are typed where the cursor is, in any app.
/// A streaming speech server recognises the speech: its address is set in Settings, what the
/// microphone hears is streamed to it only while a dictation runs, and nothing is recognised on
/// this Mac. Without a server that answers there is nothing to dictate with, and the pill says so.
///
/// Two shortcuts, both unbound until the person picks keys (Settings offers recommended ones):
/// "Start/stop" begins on one press and finishes on the next; "Hold to dictate" listens while the
/// key is down and finishes when it comes back up. Esc cancels without typing anything: it is
/// claimed as a hotkey only while a dictation runs (no always-on event tap) and released the
/// moment it ends.
///
/// Nothing runs at rest, so `activate()` does nothing and the toy is `.idle`: the microphone, the
/// server connection, the pill and the Esc key exist only between a start and the end of that
/// dictation, and `deactivate()` ends one in progress. The words are inserted once, when the
/// dictation ends (`DictationSettings` says why not as you speak); until then the pill shows them
/// live.
///
/// What each layer does:
/// - `DictationSession` (TinkerCore) decides what each press, release, Esc and recogniser report
///   means, as a state machine; this class performs the effects it returns.
/// - `DictationEngine` owns the microphone and the server connection for one dictation.
/// - `DictationPill` shows the state, the live words and the input level.
/// - `DictationInserter` types or pastes the result.
@MainActor
final class DictationToy: NSObject, @preconcurrency Toy, @preconcurrency ToyMenuProviding {
    nonisolated static let descriptor = ToyDescriptor(
        metadata: ToyMetadata(id: "dictation", name: "Dictation", symbol: "waveform.badge.mic",
                              summary: "Speak and the words are typed where your cursor is, in any app."),
        restCost: .idle,
        permissionRequirements: [.microphone, .accessibility],
        shortcuts: [
            ToyShortcutSpec(id: DictationShortcuts.toggle, title: "Start/stop dictating"),
            ToyShortcutSpec(id: DictationShortcuts.hold, title: "Hold to dictate", isHold: true),
        ])
    var isEnabled = false

    /// Set by the shell; Accessibility is asked at the first insertion.
    var permissionGate: PermissionGate?
    /// Claims a key for as long as the returned handle lives (the manager lets it go while a
    /// shortcut recorder listens). Used for Esc while a dictation runs. Set by the shell.
    var holdKey: ((_ globalId: String, _ key: KeyCombo) -> CancelHandle?)?
    private var escapeHold: CancelHandle?
    private let settingsStore = DictationSettingsStore(store: DefaultsStore())
    private var session = DictationSession()
    private var engine: DictationEngine?
    private let pill = DictationPill()
    private var liveText = ""
    private var level: Float = 0
    /// Bumped by every start and abort: a start that was waiting on an answer (the microphone
    /// dialog) drops its result when this has moved on.
    private var generation = 0
    private var startTask: Task<Void, Never>?
    private var limitTask: Task<Void, Never>?
    private var errorTask: Task<Void, Never>?
    private var lastInsertion: DictationInsertion?

    private static let cancelId = HotkeyRouter.globalId(toyId: descriptor.id, shortcutId: DictationShortcuts.cancel)
    private static let escape = KeyCombo(keyCode: 0x35, modifiers: [])   // kVK_Escape

    func activate() {}

    func deactivate() {
        generation += 1
        startTask?.cancel()
        engine?.abort()
        engine = nil
        endSessionResources()
        errorTask?.cancel()
        pill.hide()
        session = DictationSession()
    }

    func handleShortcut(id: String) {
        switch id {
        case DictationShortcuts.toggle: send(.togglePressed)
        case DictationShortcuts.hold: send(.holdPressed)
        case DictationShortcuts.cancel: send(.cancelRequested)
        default: break
        }
    }

    func handleShortcutRelease(id: String) {
        if id == DictationShortcuts.hold { send(.holdReleased) }
    }

    // MARK: Session

    private func send(_ event: DictationEvent) {
        let wasActive = session.isActive
        let phaseBefore = touchBarPhase
        for effect in session.handle(event) { perform(effect) }
        refreshPill()
        // The menu's "Dictating" row and the menu-bar icon's dot start and stop with the session.
        if session.isActive != wasActive { ToyMenuState.changed() }
        if touchBarPhase != phaseBefore { ToyWidgetSignal.post(Self.descriptor.id) }   // the Touch Bar's mic
    }

    // MARK: Touch Bar widget

    /// Where the dictation is, in the Touch Bar widget's terms (a failure reads as idle: the pill
    /// shows the error).
    var touchBarPhase: DictationFace.Phase {
        switch session.phase {
        case .idle, .failed: return .idle
        case .preparing: return .preparing
        case .listening: return .listening
        case .finishing: return .finishing
        }
    }

    /// The widget's tap: the start/finish shortcut's own path, so it starts a dictation, finishes
    /// the one that runs, and cancels nothing.
    func toggleFromTouchBar() { send(.togglePressed) }

    private func perform(_ effect: DictationEffect) {
        switch effect {
        case .begin:
            begin()
        case .finish:
            limitTask?.cancel()
            engine?.finish()
        case .abort:
            generation += 1
            startTask?.cancel()
            engine?.abort()
            engine = nil
            endSessionResources()
        case .insert(let text):
            engine = nil
            endSessionResources()
            insert(text)
        case .showError(let failure):
            log.notice("dictation ended: \(failure.title, privacy: .public)")
            engine = nil
            endSessionResources()
            errorTask?.cancel()
            errorTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(DictationLimits.errorDuration))
                guard !Task.isCancelled else { return }
                self?.send(.errorDismissed)
            }
        case .hide:
            errorTask?.cancel()
            pill.hide()
        }
    }

    private func begin() {
        generation += 1
        let mine = generation
        errorTask?.cancel()
        liveText = ""
        level = 0
        escapeHold?.cancel()
        escapeHold = holdKey?(Self.cancelId, Self.escape)
        limitTask?.cancel()
        limitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(DictationLimits.maxDuration))
            guard !Task.isCancelled else { return }
            self?.send(.limitReached)
        }
        startTask?.cancel()
        startTask = Task { [weak self] in await self?.startEngine(generation: mine) }
    }

    /// Everything a dictation holds besides the engine: the Esc key and the time limit.
    private func endSessionResources() {
        escapeHold?.cancel()
        escapeHold = nil
        limitTask?.cancel()
        limitTask = nil
    }

    /// Microphone permission, then the server's address, then the engine. The await can be
    /// overtaken by an abort or another start, which `generation` catches.
    private func startEngine(generation mine: Int) async {
        let settings = settingsStore.load()

        guard await PermissionsManager.requestMicrophone() else {
            if mine == generation { send(.failed(.microphoneDenied)) }
            return
        }
        guard mine == generation else { return }

        // The server's language is its own, and there is nothing else to dictate with: no address
        // is a message in the pill, as is a server that doesn't answer.
        guard let url = DictationServerAddress.url(from: settings.serverAddress) else {
            send(.failed(.serverUnreachable(.noAddress)))
            return
        }

        var callbacks = DictationEngine.Callbacks()
        callbacks.onReady = { [weak self] in self?.send(.ready) }
        callbacks.onTranscript = { [weak self] text in
            guard let self else { return }
            liveText = text
            refreshPill()
        }
        callbacks.onLevel = { [weak self] value in
            guard let self else { return }
            level = value
            refreshPill()
        }
        callbacks.onFinished = { [weak self] text in self?.send(.finished(text: text)) }
        callbacks.onFailure = { [weak self] failure in self?.send(.failed(failure)) }
        let engine = DictationEngine(url: url, callbacks: callbacks)
        self.engine = engine
        engine.start()
    }

    // MARK: Pill

    private func refreshPill() {
        switch session.phase {
        case .idle: break
        case .preparing: pill.show(.init(kind: .preparing))
        case .listening: pill.show(.init(kind: .listening, text: liveText, level: level))
        case .finishing: pill.show(.init(kind: .finishing, text: liveText))
        case .failed(let failure): pill.show(.init(kind: .failure(failure)))
        }
    }

    // MARK: Inserting

    private func insert(_ text: String) {
        let settings = settingsStore.load()
        let target = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        let continued = DictationText.continued(text, after: lastInsertion, target: target, now: Date())
        let gate = permissionGate
        Task { [weak self] in
            let outcome = await DictationInserter.insert(continued, paste: settings.pasteInstead, permissionGate: gate)
            switch outcome {
            case .typed, .pasted:
                // Remember only how it ended, so the next dictation can carry on from it.
                self?.lastInsertion = DictationInsertion(inserted: continued, target: target, date: Date())
            case .copied:
                self?.lastInsertion = nil
                // Accessibility is off (macOS has just asked, the first time), so the words are on
                // the clipboard to stay. The two lines Clipboard History shows for the same thing.
                let notice = PermissionNotice.copiedInstead
                GlassHUD.shared.show(symbol: notice.symbol, title: notice.title, subtitle: notice.subtitle)
            }
        }
    }

    // MARK: ToyMenuProviding

    var menuGroup: MenuGroup { .text }

    /// "Dictate" while idle, with the start/stop shortcut's key. While a dictation runs the row
    /// steps aside: the status area at the top of the menu carries the one click that finishes it
    /// (and the same key), so there is one row for it, as with Auto Clicker.
    func menuRows(_ context: ToyMenuContext) -> [NSMenuItem] {
        guard !session.isActive else { return [] }
        return [context.item("Dictate", shortcut: DictationShortcuts.toggle) { [weak self] in self?.send(.togglePressed) }]
    }

    /// From the start press until the words are in or the dictation is cancelled. The click is the
    /// start/stop press, which finishes a running dictation and types what was said; a dictation
    /// that ended on its own in the meantime is not started again by a late click.
    func menuStatuses(_ context: ToyMenuContext) -> [ToyMenuStatus] {
        guard session.isActive else { return [] }
        return [context.status("Dictating — click to finish", shortcut: DictationShortcuts.toggle) { [weak self] in
            guard let self, self.session.isActive else { return }
            self.send(.togglePressed)
        }]
    }
}

// MARK: ToyStoredSettingsProviding

extension DictationToy: ToyStoredSettingsProviding {
    /// Every setting is saved and read at the start of a dictation, so the page is the same with the
    /// toy off.
    static func makeStoredSettingsView() -> AnyView { AnyView(DictationSettingsView()) }
}
