import AVFoundation
import Foundation
import os
import TinkerCore

private let log = Logger(subsystem: "dev.tinker.app", category: "dictation")

/// One dictation, microphone to words: opens the default input, connects to the speech server,
/// streams the microphone to it, assembles its partial and final results into a transcript, and
/// reports what the toy needs. Single use: after `onFinished`, `onFailure` or `abort()` it does
/// nothing more, and the toy drops it. Nothing here outlives a dictation: the microphone, the
/// connection and every task are closed by `finish()`, `abort()` or a failure.
///
/// The microphone opens before the server has answered, and what it hears meanwhile waits in the
/// `AsyncStream`, so the first words of a hold-to-talk aren't lost while the connection is made.
@MainActor
final class DictationEngine {
    struct Callbacks {
        /// The server has answered and is taking audio.
        var onReady: () -> Void = {}
        /// Everything heard so far, settled text plus the live guess.
        var onTranscript: (String) -> Void = { _ in }
        var onLevel: (Float) -> Void = { _ in }
        /// Called once, with everything heard (maybe empty), after `finish()`.
        var onFinished: (String) -> Void = { _ in }
        var onFailure: (DictationFailure) -> Void = { _ in }
    }

    private var callbacks: Callbacks
    private let capture = DictationCapture()
    private let recognizer: DictationServerRecognizer
    private var transcript = DictationTranscript()
    private var startTask: Task<Void, Never>?
    private var pumpTask: Task<Void, Never>?
    private var readTask: Task<Void, Never>?
    private var settleTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var ended = false
    private var finishing = false
    /// The server has answered and the audio is flowing; `finish()` has something to settle.
    private var ready = false

    init(url: URL, callbacks: Callbacks) {
        self.callbacks = callbacks
        recognizer = DictationServerRecognizer(url: url)
    }

    func start() {
        capture.onLevel = { [weak self] level in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.levelArrived(level) } }
        }
        capture.onFailure = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.inputLost() } }
        }
        startTask = Task { [weak self] in await self?.run() }
    }

    /// Stops listening and lets the server settle what it has heard, then reports it. Only after
    /// `onReady`: before that nothing has started that could settle.
    func finish() {
        guard !ended, !finishing, ready else { return }
        finishing = true
        capture.stop()   // ends the buffer stream, which ends the pump, which asks the server to settle
        // Two independent tasks race to `settled()`, which the first one through wins and the other
        // is cancelled by. (A task group would wait for both children, and the read may never end
        // if the server never settles, so the timeout must not wait on it.)
        settleTask = Task { [weak self] in
            // The server settles its last words once the input has ended, and the parts stream ends
            // after the last of them is delivered.
            await self?.readTask?.value
            guard !Task.isCancelled else { return }
            self?.settled()
        }
        timeoutTask = Task { [weak self] in
            // If that takes too long, what is there is used.
            try? await Task.sleep(for: .seconds(DictationLimits.settleTimeout))
            guard !Task.isCancelled else { return }
            log.error("the server did not settle in time; using what it has")
            self?.settled()
        }
    }

    /// Drops everything without reporting: Esc, switching the toy off, a failure.
    func abort() {
        guard !ended else { return }
        ended = true
        teardown()
    }

    // MARK: Pipeline

    private func run() async {
        // 1. Hardware mute: say so rather than stream silence.
        let muted = await Task.detached(priority: .userInitiated) { DictationInputDevice.isMuted() }.value
        guard !Task.isCancelled, !ended else { return }
        if muted { return fail(.microphoneMuted) }

        // 2. Microphone first, so the first words wait in the stream while the server connects.
        do {
            try await capture.start()
        } catch DictationCapture.StartError.noInput {
            return fail(.noMicrophone)
        } catch {
            log.error("microphone failed to start: \(String(describing: error), privacy: .public)")
            return fail(.noMicrophone)
        }
        guard !Task.isCancelled, !ended else { capture.stop(); return }

        // 3. The speech server: connect, and wait for its `ready`.
        let format: AVAudioFormat
        let parts: AsyncThrowingStream<DictationPart, Error>
        let recognizer = recognizer
        do {
            format = try await recognizer.prepare()
            parts = try await recognizer.start()
        } catch {
            log.error("speech server failed to start: \(String(describing: error), privacy: .public)")
            await recognizer.cancel()
            return fail((error as? DictationServerError)?.failure ?? .recognizerFailed)
        }
        guard !Task.isCancelled, !ended else {
            // Stopped (Esc) while the server was answering: start nothing, and see the connection closed.
            await recognizer.cancel()
            return
        }

        // Conversion and reading run off the main actor; only transcript text comes back to it.
        let buffers = capture.buffers
        pumpTask = Task.detached(priority: .userInitiated) {
            let converter = DictationAudioConverter(outputFormat: format)
            for await raw in buffers {
                if let converted = converter.convert(raw.buffer) {
                    recognizer.feed(converted)
                }
            }
            recognizer.endInput()
        }
        readTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                for try await part in parts {
                    await self?.received(part)
                }
            } catch {
                await self?.recognizerFailed(error)
            }
        }
        log.debug("dictation ready")
        ready = true
        callbacks.onReady()
    }

    private func received(_ part: DictationPart) {
        guard !ended else { return }
        transcript.apply(text: part.text, isFinal: part.isFinal)
        callbacks.onTranscript(transcript.live)
    }

    private func levelArrived(_ level: Float) {
        guard !ended, !finishing else { return }
        callbacks.onLevel(level)
    }

    /// The server has said everything it will.
    private func settled() {
        guard !ended else { return }
        ended = true
        let text = transcript.live
        let done = callbacks.onFinished   // teardown clears the callbacks
        teardown()
        done(text)
    }

    private func recognizerFailed(_ error: Error) {
        guard !ended, !finishing else { return }   // a failure after the stop is just the end
        log.error("speech server failed: \(String(describing: error), privacy: .public)")
        // What was heard before a server dropped is kept and typed, as when the microphone goes.
        if error is DictationServerError, !transcript.isEmpty { return finish() }
        fail((error as? DictationServerError)?.failure ?? .recognizerFailed)
    }

    /// The input device went away and could not be reopened. What was heard so far is kept.
    private func inputLost() {
        guard !ended, !finishing else { return }
        log.error("input lost mid-dictation")
        if ready, !transcript.isEmpty { finish() } else { fail(.noMicrophone) }
    }

    private func fail(_ failure: DictationFailure) {
        guard !ended else { return }
        ended = true
        let failed = callbacks.onFailure
        teardown()
        failed(failure)
    }

    private func teardown() {
        capture.stop()
        startTask?.cancel()
        pumpTask?.cancel()
        readTask?.cancel()
        settleTask?.cancel()
        timeoutTask?.cancel()
        let recognizer = recognizer
        Task { await recognizer.cancel() }
        callbacks = Callbacks()
    }
}

extension DictationServerError {
    /// What the pill says.
    var failure: DictationFailure {
        switch self {
        case .unreachable: return .serverUnreachable(.unreachable)
        case .certificate: return .serverUnreachable(.certificate)
        case .refused(let reason): return .serverError(reason)
        case .dropped: return .serverError("The connection dropped")
        }
    }
}
