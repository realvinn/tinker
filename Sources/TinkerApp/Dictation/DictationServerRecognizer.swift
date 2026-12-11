import AVFoundation
import Foundation
import os
import TinkerCore

// Dictation's client for the streaming speech server: the only thing that turns speech into words.
// Kept free of AppKit, like DictationSpeech.swift, so a command-line probe can compile it with that
// file and TinkerCore's DictationServer.swift and run a sound file through the real client.

private let log = Logger(subsystem: "dev.tinker.app", category: "dictation")

/// Why the server couldn't be used. `DictationEngine` turns these into the pill's messages.
enum DictationServerError: Error, Equatable {
    /// No answer: wrong address, server down, or not on the network that reaches it.
    case unreachable
    /// TLS failed. Typically a short host name for a server whose certificate carries its full one.
    case certificate
    /// The server refused, or failed mid-dictation; its own words.
    case refused(String)
    /// The connection closed before the server had settled what it heard.
    case dropped
}

/// One dictation over one WebSocket: `prepare` connects and waits for the server's `ready`, `feed`
/// sends each buffer as it arrives, `endInput` asks the server to settle, and the parts stream ends
/// at its `flushed` (the protocol is described in TinkerCore's DictationServer.swift). Single use,
/// in this order: `prepare`, `start`, `feed` for each buffer, `endInput`. `cancel` drops everything
/// at any point.
///
/// Audio is streamed as it is heard and nothing is kept: the server sees the dictation, and only
/// while it runs. The live guess the pill shows is the server's latest partial, which it keeps
/// revising; what is typed at the end is the settled finals.
final class DictationServerRecognizer: @unchecked Sendable {
    /// What the server takes: 16 kHz mono, little-endian 16-bit integers. The engine's converter
    /// turns whatever the microphone delivers into it.
    static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(DictationServerRequest.sampleRate),
                                      channels: 1, interleaved: true)!
    /// How long the server has to answer the start with `ready` before the dictation fails.
    static let connectTimeout: TimeInterval = 5

    private let session: URLSession
    private let socket: URLSessionWebSocketTask
    private let state = OSAllocatedUnfairLock(initialState: State())

    private struct State {
        var stopSent = false
        var cancelled = false
        var timedOut = false
        /// The server has answered: the connect deadline no longer applies.
        var answered = false
    }

    /// The engine the server named in its `ready`, for the log and Settings' connection test.
    private(set) var engineName: String?

    init(url: URL) {
        session = URLSession(configuration: .ephemeral)
        socket = session.webSocketTask(with: url)
        socket.maximumMessageSize = 1 << 20
    }

    /// Connects, starts the server's session and waits for its `ready`. Returns the format the audio
    /// must arrive in, and throws a `DictationServerError` when the server can't be used.
    func prepare() async throws -> AVAudioFormat {
        socket.resume()
        // The handshake and the server's answer share one deadline. Hitting it cancels the socket,
        // which makes the pending send or receive throw.
        let socket = socket
        let state = state
        let timer = Task {
            try? await Task.sleep(for: .seconds(Self.connectTimeout))
            guard !Task.isCancelled else { return }
            // Under the lock, so an answer landing at the deadline isn't cut off after the fact.
            let expired = state.withLock { state -> Bool in
                guard !state.answered else { return false }
                state.timedOut = true
                return true
            }
            if expired { socket.cancel(with: .goingAway, reason: nil) }
        }
        defer { timer.cancel() }
        let reply: URLSessionWebSocketTask.Message
        do {
            try await socket.send(.string(DictationServerRequest.start))
            reply = try await socket.receive()
            let late = state.withLock { state -> Bool in
                state.answered = true
                return state.timedOut
            }
            if late { throw DictationServerError.unreachable }
        } catch {
            close()
            throw Self.classify(error, timedOut: state.withLock { $0.timedOut })
        }
        guard case .string(let text) = reply, let message = DictationServerMessage.parse(text) else {
            close()
            throw DictationServerError.refused("It answered in a way Tinker doesn't understand")
        }
        switch message {
        case .ready(let engine):
            engineName = engine
            log.debug("dictation server ready: \(engine ?? "unnamed engine", privacy: .public)")
            return Self.format
        case .error(let reason, _):
            close()
            throw DictationServerError.refused(reason)
        default:
            close()
            throw DictationServerError.refused("It answered in a way Tinker doesn't understand")
        }
    }

    /// Starts reading and returns the parts as they arrive. The stream ends at the server's
    /// `flushed` once the input has ended (or after `cancel()`), and throws a `DictationServerError`
    /// if the server fails or the connection drops first.
    func start() async throws -> AsyncThrowingStream<DictationPart, Error> {
        let socket = socket
        let state = state
        return AsyncThrowingStream { continuation in
            let task = Task { [weak self] in
                var segments = DictationServerSegments()
                while !Task.isCancelled {
                    let reply: URLSessionWebSocketTask.Message
                    do {
                        reply = try await socket.receive()
                    } catch {
                        // After `stop` (or a cancel) a closed socket is just the end; before it,
                        // the server or the network went away mid-dictation.
                        let expected = state.withLock { $0.stopSent || $0.cancelled }
                        if expected {
                            continuation.finish()
                        } else {
                            log.error("dictation server connection dropped: \(String(describing: error), privacy: .public)")
                            continuation.finish(throwing: DictationServerError.dropped)
                        }
                        self?.close()
                        return
                    }
                    guard case .string(let text) = reply, let message = DictationServerMessage.parse(text) else { continue }
                    switch message {
                    case .flushed:
                        continuation.finish()
                        self?.close()
                        return
                    case .error(let reason, let recoverable):
                        log.error("dictation server error (recoverable \(recoverable, privacy: .public)): \(reason, privacy: .public)")
                        guard !recoverable else { continue }
                        continuation.finish(throwing: DictationServerError.refused(reason))
                        self?.close()
                        return
                    default:
                        for update in segments.take(message) {
                            continuation.yield(DictationPart(text: update.text, isFinal: update.isFinal))
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Sends one buffer, in the prepared format. Called from one task, in order.
    func feed(_ buffer: AVAudioPCMBuffer) {
        guard buffer.format.commonFormat == .pcmFormatInt16, let samples = buffer.int16ChannelData,
              buffer.frameLength > 0, !state.withLock({ $0.stopSent || $0.cancelled }) else { return }
        let data = Data(bytes: samples[0], count: Int(buffer.frameLength) * MemoryLayout<Int16>.size)
        socket.send(.data(data)) { error in
            if let error { log.debug("dictation server send failed: \(String(describing: error), privacy: .public)") }
        }
    }

    /// The microphone has stopped: asks the server to settle the open segment. The engine's pump
    /// calls this after its last `feed`, and sends queue in order, so `stop` follows the last of the
    /// audio (sent any earlier it could overtake buffers the pump is still converting, and lose the
    /// last words). Once only. The parts stream then ends at the server's `flushed`, which the
    /// engine waits for, with its timeout.
    func endInput() {
        let first = state.withLock { state -> Bool in
            defer { state.stopSent = true }
            return !state.stopSent && !state.cancelled
        }
        guard first else { return }
        socket.send(.string(DictationServerRequest.stop)) { _ in }
    }

    /// Drops the connection without waiting for the server to settle.
    func cancel() async {
        state.withLock { $0.cancelled = true }
        close()
    }

    private func close() {
        socket.cancel(with: .normalClosure, reason: nil)
        session.finishTasksAndInvalidate()
    }

    private static func classify(_ error: Error, timedOut: Bool) -> DictationServerError {
        if timedOut { return .unreachable }
        let code = (error as NSError).code
        // NSURLErrorSecureConnectionFailed and the certificate errors (-1200 … -1206).
        if (error as NSError).domain == NSURLErrorDomain, (-1206)...(-1200) ~= code { return .certificate }
        return .unreachable
    }

    /// Settings' connection test: connects, waits for `ready` and hangs up. The engine's name on
    /// success.
    static func test(_ url: URL) async -> Result<String?, DictationServerError> {
        let recognizer = DictationServerRecognizer(url: url)
        do {
            _ = try await recognizer.prepare()
            let name = recognizer.engineName
            recognizer.endInput()
            await recognizer.cancel()
            return .success(name)
        } catch let error as DictationServerError {
            return .failure(error)
        } catch {
            return .failure(.unreachable)
        }
    }
}
