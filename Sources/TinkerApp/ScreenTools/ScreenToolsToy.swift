import AppKit
import SwiftUI
import TinkerCore

/// Screen Tools: three one-shot commands that read something off the screen. Each drags a
/// selection with `/usr/sbin/screencapture -i -x`, then reads the PNG — the text by sending it to
/// the OCR server set in Settings (never read on this Mac; with the server down it says so), a
/// QR code with Vision — or, for the colour, samples straight from the screen with
/// `NSColorSampler`, no screenshot needed. All three copy their result to the pasteboard and show
/// it in a `GlassHUD`.
///
/// Idle at rest: nothing runs, nothing is captured, until a shortcut or a menu item starts one.
/// Screen Recording is asked for the moment a capture is used, never on switching the toy on or
/// launching Tinker (`permissionGate`, set by the shell, the same seam Always On Top uses).
@MainActor
final class ScreenToolsToy: NSObject, @preconcurrency Toy, @preconcurrency ToyMenuProviding {
    nonisolated static let descriptor = ToyDescriptor(
        metadata: ToyMetadata(id: "screen-tools", name: "Screen Tools", symbol: "text.viewfinder",
                              summary: "Copy text, scan QR codes and pick colours from anywhere on screen."),
        restCost: .idle,
        permissionRequirements: [.screenRecording],
        shortcuts: [
            ToyShortcutSpec(id: "copy-text", title: "Copy text from the screen"),
            ToyShortcutSpec(id: "scan-qr", title: "Scan a QR code"),
            ToyShortcutSpec(id: "pick-colour", title: "Pick a colour"),
        ])
    var isEnabled = false
    /// Set by the shell; gates the two commands that capture the screen. Pick Colour needs no
    /// permission: `NSColorSampler` is a system picker, not Tinker reading the screen itself.
    var permissionGate: PermissionGate?

    private let settingsStore = ScreenToolsSettingsStore(store: DefaultsStore())
    /// True from the moment a command starts (a `screencapture` selection or the colour sampler)
    /// until its result (or its cancellation) is handled, so a second shortcut press can't start a
    /// second command fighting the first one's selection UI.
    private var isCapturing = false
    /// The running `screencapture`, while "Copy Text from Screen" or "Scan QR Code" is waiting on
    /// one, so `deactivate()` can end it instead of leaving its selection overlay running headless.
    private var activeCapture: Process?
    /// The selection being read by the OCR server. Not part of `isCapturing`: once the image is
    /// sent the next command may start while the server reads, and a newer read replaces it.
    private var reading: Task<Void, Never>?

    func activate() {}

    /// The toy is being switched off (or Tinker is quitting): end whatever `screencapture` is
    /// still waiting on a selection so it doesn't outlive this instance, dragging on with nothing
    /// left to hand its result to. `captureSelection`'s own completion still fires afterwards and
    /// still deletes any file it made — it never depends on `self` for that.
    func deactivate() {
        if let capture = activeCapture, capture.isRunning { capture.terminate() }
        activeCapture = nil
        reading?.cancel()
        reading = nil
    }

    func handleShortcut(id: String) {
        switch id {
        case "copy-text": copyTextFromScreen()
        case "scan-qr": scanQRCode()
        case "pick-colour": pickColour()
        default: break
        }
    }

    // MARK: Copy Text from Screen

    private func copyTextFromScreen() {
        guard beginCapture(needsScreenRecording: true) else { return }
        activeCapture = ScreenCapture.captureSelection { [weak self] url in
            self?.activeCapture = nil
            guard let url else { self?.isCapturing = false; return }   // Esc: nothing to do
            guard let self else {
                // Cleanup never depends on `self`: a toy switched off mid-capture still deletes
                // what it made, even though nothing is left to show a result.
                try? FileManager.default.removeItem(at: url)
                return
            }
            self.isCapturing = false   // the selection is done; the server's read doesn't hold the commands
            self.readText(inImageAt: url)
        }
    }

    /// Sends the selection to the OCR server and copies what it reads. The image file is deleted as
    /// soon as it is in memory; it is sent once, to the address in Settings, and not kept.
    private func readText(inImageAt url: URL) {
        guard let server = OCRServerAddress.url(from: settingsStore.load().ocrServerAddress) else {
            try? FileManager.default.removeItem(at: url)
            show(.noAddress)
            return
        }
        GlassHUD.shared.show(symbol: "text.viewfinder", title: "Reading Text…")
        reading?.cancel()
        reading = Task { [weak self] in
            let image = await Task.detached(priority: .userInitiated) { Self.takeImage(at: url) }.value
            let result: OCRResult
            if let image {
                result = await OCRServerClient().recognize(png: image, at: server)
            } else {
                result = .noText
            }
            guard !Task.isCancelled, let self else { return }
            self.reading = nil
            self.finishCopyText(result)
        }
    }

    /// The captured PNG's bytes, with the file gone: it held what was on screen, so it never outlives the read.
    private nonisolated static func takeImage(at url: URL) -> Data? {
        defer { try? FileManager.default.removeItem(at: url) }
        return try? Data(contentsOf: url)
    }

    private func finishCopyText(_ result: OCRResult) {
        switch result {
        case .failed(let failure):
            show(failure)
        case .noText:
            GlassHUD.shared.show(symbol: "text.viewfinder", title: "No Text Found")
        case .text(let reply):
            let text = ScreenToolsText.copiedText(from: reply, keepLineBreaks: settingsStore.load().keepLineBreaks)
            guard !text.isEmpty else {
                GlassHUD.shared.show(symbol: "text.viewfinder", title: "No Text Found")
                return
            }
            copyToPasteboard(text)
            // The word count first: on a long capture the HUD's one-line subtitle truncates the
            // preview after it, never the count.
            let words = ScreenToolsText.wordCount(text)
            let subtitle = "\(words) word\(words == 1 ? "" : "s") · \(ScreenToolsText.preview(of: text, maxLength: 40))"
            GlassHUD.shared.show(symbol: "doc.on.doc", title: "Copied Text", subtitle: subtitle)
        }
    }

    private func show(_ failure: OCRFailure) {
        GlassHUD.shared.show(symbol: failure.symbol, title: failure.title, subtitle: failure.detail)
    }

    // MARK: Scan QR Code

    private func scanQRCode() {
        guard beginCapture(needsScreenRecording: true) else { return }
        activeCapture = ScreenCapture.captureSelection { [weak self] url in
            self?.activeCapture = nil
            guard let url else { self?.isCapturing = false; return }   // Esc: nothing to do
            ScreenVision.scanBarcodes(at: url) { [weak self] payloads in
                // Cleanup never depends on `self`: a toy switched off mid-capture still deletes
                // whatever this made, even though nothing is left to show its result.
                try? FileManager.default.removeItem(at: url)
                guard let self else { return }
                self.isCapturing = false
                self.finishScanQR(payloads)
            }
        }
    }

    private func finishScanQR(_ payloads: [String]) {
        guard let payload = payloads.first else {
            GlassHUD.shared.show(symbol: "qrcode.viewfinder", title: "No Code Found")
            return
        }
        copyToPasteboard(payload)
        let kind = QRPayloadClassifier.classify(payload)
        GlassHUD.shared.show(symbol: "qrcode.viewfinder", title: title(for: kind, payload: payload),
                             subtitle: subtitle(for: kind))
        if settingsStore.load().openLinksFromQR, case .url(let url) = kind {
            NSWorkspace.shared.open(url)
        }
    }

    /// The HUD's bold line: the value itself for a URL or plain text, same as the pasteboard now
    /// holds. A Wi-Fi payload's raw `WIFI:T:WPA;S:...;;` string isn't something to read, so its
    /// network name stands in (a generic label when the payload didn't carry one).
    private func title(for kind: QRPayloadKind, payload: String) -> String {
        switch kind {
        case .wifi(let ssid): return ssid ?? "Wi-Fi Network"
        case .url, .text: return ScreenToolsText.preview(of: payload, maxLength: 40)
        }
    }

    private func subtitle(for kind: QRPayloadKind) -> String {
        switch kind {
        case .url: return "Website"
        case .wifi: return "Wi-Fi Network"
        case .text: return "Text"
        }
    }

    // MARK: Pick Colour

    private func pickColour() {
        guard beginCapture(needsScreenRecording: false) else { return }
        // NSColorSampler's handler isn't declared @MainActor, though Apple documents it as always
        // called on main; `assumeIsolated` says so to the type checker instead of hopping queues.
        NSColorSampler().show { [weak self] colour in
            MainActor.assumeIsolated {
                self?.isCapturing = false
                guard let self, let colour, let srgb = colour.usingColorSpace(.sRGB) else { return }
                let rgb = RGBColour(red: Double(srgb.redComponent), green: Double(srgb.greenComponent),
                                    blue: Double(srgb.blueComponent))
                let text = ColourFormatter.string(for: rgb, format: self.settingsStore.load().colourFormat)
                self.copyToPasteboard(text)
                GlassHUD.shared.show(symbol: "eyedropper", title: text)
            }
        }
    }

    // MARK: Shared

    /// True once nothing else is busy — a `screencapture` selection or the colour sampler already
    /// running — so the three commands can't overlap; false (and unchanged) otherwise, or when
    /// `needsScreenRecording` and a gate is set and refuses (a missing gate, as in a test, never
    /// blocks — the same rule Always On Top uses for its own screen-recording-gated shortcut).
    /// Pick Colour passes `false`: `NSColorSampler` is a system picker, not Tinker reading the
    /// screen, so it never needs the permission the other two do.
    private func beginCapture(needsScreenRecording: Bool) -> Bool {
        guard !isCapturing else { return false }
        if needsScreenRecording, let gate = permissionGate, !gate.ensure([.screenRecording]) {
            let notice = PermissionNotice.screenRecordingNeeded(for: "read the screen")
            GlassHUD.shared.show(symbol: notice.symbol, title: notice.title, subtitle: notice.subtitle)
            return false
        }
        isCapturing = true
        return true
    }

    private func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: ToyMenuProviding

    var menuGroup: MenuGroup { .screen }

    /// The three commands as direct rows: each is one drag or click, so a submenu only hid them.
    /// Each runs what its shortcut runs, so the row shows that shortcut's key once one is set.
    func menuRows(_ context: ToyMenuContext) -> [NSMenuItem] {
        [
            context.item("Copy Text from Screen", shortcut: "copy-text") { [weak self] in self?.copyTextFromScreen() },
            context.item("Scan QR Code", shortcut: "scan-qr") { [weak self] in self?.scanQRCode() },
            context.item("Pick Colour", shortcut: "pick-colour") { [weak self] in self?.pickColour() },
        ]
    }
}

// MARK: ToyStoredSettingsProviding

extension ScreenToolsToy: ToyStoredSettingsProviding {
    /// Every setting lives in defaults, so the page needs no instance and stays editable while
    /// the toy is off.
    static func makeStoredSettingsView() -> AnyView {
        AnyView(ScreenToolsSettingsView(store: ScreenToolsSettingsStore(store: DefaultsStore())))
    }
}
