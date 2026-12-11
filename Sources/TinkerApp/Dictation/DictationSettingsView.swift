import SwiftUI
import TinkerCore

/// Dictation's Settings sections: the speech server (its address, and a test of the connection),
/// typing versus pasting, the recommended shortcuts, and what to know about the microphone.
/// `ToySettingsPane` adds the header above and the Shortcuts section below. The choices are saved
/// at once and read at the start of each dictation, so the page is the same while the toy is off.
struct DictationSettingsView: View {
    private let store = DictationSettingsStore(store: DefaultsStore())

    @StateBox private var settings: DictationSettings
    @StateBox private var connection = ConnectionTest.idle

    private enum ConnectionTest: Equatable {
        case idle, testing
        case connected(String?)
        case failed(DictationFailure)
    }

    init() {
        _settings = StateBox(initialValue: DictationSettingsStore(store: DefaultsStore()).load())
    }

    var body: some View {
        serverSection
        typingSection
        if let manager = ActionDispatcher.toyManager {
            RecommendedShortcutsSection(
                manager: manager,
                preset: ShortcutPreset(toyId: DictationToy.descriptor.id, entries: DictationShortcuts.recommended),
                footer: "Dictation claims no key until you choose one. Start/stop begins on one press and finishes on the next; Hold to dictate listens only while you hold the keys down.")
        }
        Section {
            Text("Dictation listens only between starting and finishing, to your Mac's current microphone, and never changes your audio devices. A Bluetooth headset switches to call quality while its microphone is in use, so anything playing through it sounds duller until you finish. If the microphone is muted, for example by Sound Devices, the pill says so instead of listening.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("Good to know")
        } footer: {
            Text("Esc cancels while you're dictating, and nothing is typed. The first time Dictation types, macOS asks for Accessibility; until you allow it the text goes on the clipboard instead.")
        }
    }

    // MARK: Server

    @ViewBuilder private var serverSection: some View {
        Section {
            TextField("Server address", text: Binding(
                get: { settings.serverAddress },
                set: { text in
                    settings.serverAddress = text
                    store.save(settings)
                    connection = .idle
                }), prompt: Text("wss://server.example/stream"))
                .textContentType(.URL)
                .autocorrectionDisabled()
            LabeledContent("Connection") {
                HStack(spacing: 8) {
                    connectionStatus
                    Button("Test") { testConnection() }
                        .disabled(connection == .testing || DictationServerAddress.url(from: settings.serverAddress) == nil)
                }
            }
        } header: {
            Text("Speech Server")
        } footer: {
            Text("A streaming speech server turns what you say into text, so Dictation needs one: nothing is recognised on this Mac. While you dictate, what the microphone hears is streamed to this server and its words come back as you speak. Nothing is sent at any other time, and Tinker doesn't record or keep any of it. The server's guess for your latest words keeps changing until it settles them at a pause, and what's typed when you finish is its settled text. The server decides the language.")
        }
    }

    @ViewBuilder private var connectionStatus: some View {
        switch connection {
        case .idle:
            EmptyView()
        case .testing:
            ProgressView().controlSize(.small)
        case .connected(let engine):
            Label {
                Text(engine.map { "Connected · \($0)" } ?? "Connected").lineLimit(1).truncationMode(.middle)
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
        case .failed(let failure):
            Label {
                Text(failure.title).lineLimit(1)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            .help(failure.detail)
        }
    }

    /// The result lands only if nothing changed meanwhile: an edit to the address resets the row to
    /// idle, and a result for the address as it was is then dropped.
    private func testConnection() {
        guard let url = DictationServerAddress.url(from: settings.serverAddress) else { return }
        let tested = settings.serverAddress
        connection = .testing
        Task { @MainActor in
            let result = await DictationServerRecognizer.test(url)
            guard connection == .testing, settings.serverAddress == tested else { return }
            switch result {
            case .success(let engine): connection = .connected(engine)
            case .failure(let error): connection = .failed(error.failure)
            }
        }
    }

    // MARK: Typing

    @ViewBuilder private var typingSection: some View {
        Section {
            Toggle("Paste instead of type", isOn: Binding(
                get: { settings.pasteInstead },
                set: { on in
                    settings.pasteInstead = on
                    store.save(settings)
                }))
        } header: {
            Text("Inserting")
        } footer: {
            Text("The words go in when you finish, not as you speak: the server keeps revising its latest words, and text typed into another app can't be taken back. Typing leaves your clipboard alone. Pasting is quicker for long dictations and works in apps that ignore typed text; Tinker puts your clipboard back afterwards and marks the borrowed text, so clipboard managers that follow the convention, Clipboard History among them, don't record it.")
        }
    }
}
