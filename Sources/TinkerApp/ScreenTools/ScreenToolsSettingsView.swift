import SwiftUI
import TinkerCore

/// Screen Tools' Settings sections: which OCR server reads the text, what "Copy Text from Screen"
/// keeps, what "Scan QR Code" does with a link, and what format "Pick Colour" copies in. No live
/// state to show — the three commands are one-shot — so this is the same view whether the toy is
/// on or off (the pane's stored-settings path), and every edit is saved at once. The Shortcuts
/// section below it (all three commands, unbound until picked here) comes from the pane itself.
struct ScreenToolsSettingsView: View {
    let store: ScreenToolsSettingsStore
    @StateBox private var settings: ScreenToolsSettings
    @StateBox private var connection = ConnectionTest.idle

    private enum ConnectionTest: Equatable {
        case idle, testing
        case connected(String)
        case failed(OCRFailure)
    }

    init(store: ScreenToolsSettingsStore) {
        self.store = store
        _settings = StateBox(initialValue: store.load())
    }

    /// The three commands, in menu order, as Quick Actions lists its own: symbol, menu title, one line.
    private static let commands: [(symbol: String, title: String, detail: String)] = [
        ("doc.on.doc", "Copy Text from Screen", "Drag over any text on screen; your OCR server reads it and Tinker copies it."),
        ("qrcode.viewfinder", "Scan QR Code", "Drag over a QR code to copy what it says."),
        ("eyedropper", "Pick Colour", "Click any pixel to copy its colour."),
    ]

    var body: some View {
        Section {
            ForEach(Self.commands, id: \.title) { command in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: command.symbol)
                        .font(.system(size: 16))
                        .foregroundStyle(.tint)
                        .frame(width: 20)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(command.title)
                        Text(command.detail)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
                .padding(.vertical, 2)
            }
        } header: {
            Text("Commands")
        } footer: {
            Text("Also in the Tinker menu, under Screen.")
        }

        Section {
            TextField("Server address", text: Binding(
                get: { settings.ocrServerAddress },
                set: { text in
                    settings.ocrServerAddress = text
                    save()
                    connection = .idle
                }), prompt: Text("http://your-server:8000"))
                .textContentType(.URL)
                .autocorrectionDisabled()
            LabeledContent("Connection") {
                HStack(spacing: 8) {
                    connectionStatus
                    Button("Test") { testConnection() }
                        .disabled(connection == .testing || OCRServerAddress.url(from: settings.ocrServerAddress) == nil)
                }
            }
        } header: {
            Text("Text recognition")
        } footer: {
            Text("Copy Text from Screen sends the part you select to this server when you use it, and copies the text it reads back. Nothing is read on this Mac and nothing is kept. If the server is down, Tinker says so.")
        }

        Section {
            Toggle("Keep line breaks", isOn: $settings.keepLineBreaks)
                .onChange(of: settings.keepLineBreaks) { save() }
        } header: {
            Text("Copied text")
        } footer: {
            Text("On, each recognised line keeps its own line when pasted. Off, the lines run together into one paragraph.")
        }

        Section {
            Picker("Format", selection: $settings.colourFormat) {
                ForEach(ScreenToolsColourFormat.allCases, id: \.self) { format in
                    Text(format.title).tag(format)
                }
            }
            .onChange(of: settings.colourFormat) { save() }
        } header: {
            Text("Picked colour")
        } footer: {
            Text("What \"Pick Colour\" copies, e.g. \(sample).")
        }

        Section {
            Toggle("Open links from QR codes", isOn: $settings.openLinksFromQR)
                .onChange(of: settings.openLinksFromQR) { save() }
        } header: {
            Text("QR codes")
        } footer: {
            Text("A scanned code is always copied. With this on, a web address in it also opens in your browser.")
        }
    }

    /// Dodger blue, shown in whichever format is picked, so the footer reads as a worked example
    /// rather than naming the format alone.
    private var sample: String {
        ColourFormatter.string(for: RGBColour(red: 30.0 / 255, green: 144.0 / 255, blue: 1.0),
                              format: settings.colourFormat)
    }

    @ViewBuilder private var connectionStatus: some View {
        switch connection {
        case .idle:
            EmptyView()
        case .testing:
            ProgressView().controlSize(.small)
        case .connected(let summary):
            Label {
                Text("Connected · \(summary)").lineLimit(1).truncationMode(.middle)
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

    /// The result lands only if the address is still the one tested: an edit resets the row to
    /// idle, and a late answer for the address as it was is dropped.
    private func testConnection() {
        guard let url = OCRServerAddress.url(from: settings.ocrServerAddress) else { return }
        let tested = settings.ocrServerAddress
        connection = .testing
        Task { @MainActor in
            let result = await OCRServerClient().status(at: url)
            guard connection == .testing, settings.ocrServerAddress == tested else { return }
            switch result {
            case .success(let status): connection = .connected(status.summary)
            case .failure(let failure): connection = .failed(failure)
            }
        }
    }

    private func save() { store.save(settings) }
}
