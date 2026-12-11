import Foundation
import os

// Screen Tools' "Copy Text from Screen" through an OCR server instead of Vision on this Mac. The
// server is a small HTTP service in front of an OCR model; what Tinker relies on of it (as of
// 2026-11-21, from the service's own source):
//
//   POST {base}/ocr      the image's own bytes as the body, `Content-Type: image/png`
//     200  {"markdown": "…", "pages": 1, "ms": 344, "model": "PP-OCRv5"}
//     502  {"error": "ocr_empty"}        the model read the image and found no text: not a fault
//     401  {"error": "unauthorized"}     the server has a token set
//     503  {"error": "insufficient_vram" | "directml_unavailable", "hint": "…"}   busy, or no GPU
//     507  {"error": "model_too_large", "hint": "…"}                              out of memory
//     413 / 415 / 500  {"error": "…", "detail": "…"}
//   GET  {base}/health   200 {"ok": true, "backend": "rapidocr", "model": "PP-OCRv5",
//                             "device": "directml", "loaded": false, …}
//
// The text comes back as plain lines (a screenshot) or markdown (a document model); either way it
// is in `markdown`. Nothing here is specific to one machine: the address is the user's, set in
// Settings, and is not in the source.

// MARK: - Address

public enum OCRServerAddress {
    /// The server's base URL from what was typed in Settings: `http://host:8000`, `https://host`,
    /// or a bare `host:8000` (taken as http, which is what the service itself speaks). Nil unless
    /// it ends up an http(s) address with a host. A path is kept, so a server behind a reverse
    /// proxy at `/ocr-api` works; a trailing slash is not.
    public static func url(from text: String) -> URL? {
        var address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else { return nil }
        if !address.contains("://") { address = "http://" + address }
        while address.hasSuffix("/") { address.removeLast() }
        guard var parts = URLComponents(string: address), let scheme = parts.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = parts.host, !host.isEmpty else { return nil }
        parts.scheme = scheme
        return parts.url
    }

    static func ocrURL(_ base: URL) -> URL { base.appendingPathComponent("ocr") }
    static func healthURL(_ base: URL) -> URL { base.appendingPathComponent("health") }
}

// MARK: - What came back

/// What a read came to. `failed` carries what the pill says; the server being down is not a
/// fallback to Vision but a message: when a server is down, Tinker says it's down.
public enum OCRResult: Equatable, Sendable {
    case text(String)
    /// The server read the image and found nothing: the same answer Vision gives for a blank selection.
    case noText
    case failed(OCRFailure)

    /// What the server's answer to `POST /ocr` means.
    public static func parse(status: Int, body: Data) -> OCRResult {
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        if (200..<300).contains(status) {
            guard let markdown = object?["markdown"] as? String else {
                return .failed(.refused(status: status, code: "not_an_ocr_reply", detail: nil))
            }
            let text = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? .noText : .text(text)
        }
        let code = object?["error"] as? String
        if code == "ocr_empty" { return .noText }
        return .failed(.refused(status: status, code: code, detail: Self.detail(in: object)))
    }

    fileprivate static func detail(in object: [String: Any]?) -> String? {
        (object?["hint"] as? String) ?? (object?["detail"] as? String)
    }
}

/// Why a read didn't happen, as the pill says it: a title, one line of what to do, a symbol.
public enum OCRFailure: Error, Equatable, Sendable {
    /// The OCR server engine is chosen but no address is set.
    case noAddress
    /// No answer at all: the server is off, the address is wrong, or this Mac isn't on the network that reaches it.
    case unreachable
    /// TLS failed: typically `https://` to a plain-http port, or a short host name for a server whose certificate carries its full one.
    case certificate
    /// macOS refuses plain `http://` to a full domain name (it allows it for a short name or an IP
    /// address; checked 2026-11-21 with a URLSession probe).
    case insecure
    /// It took the image and then didn't answer in time, typically a model still loading.
    case timedOut
    /// It answered, and refused or failed, in its own words.
    case refused(status: Int, code: String?, detail: String?)

    public var symbol: String {
        switch self {
        case .refused: return "exclamationmark.triangle"
        default: return "network.slash"
        }
    }

    public var title: String {
        switch self {
        case .noAddress: return "No OCR server set"
        case .unreachable: return "The OCR server is down"
        case .certificate, .insecure: return "Can't reach the OCR server"
        case .timedOut: return "The OCR server didn't answer"
        case .refused(let status, let code, _):
            if status == 401 { return "The OCR server wants a token" }
            if code == "insufficient_vram" || code == "model_too_large" { return "The OCR server is busy" }
            return "The OCR server couldn't read it"
        }
    }

    public var detail: String {
        switch self {
        case .noAddress: return "Add its address in Screen Tools' Settings"
        case .unreachable: return "Start it, or check its address in Settings"
        case .certificate: return "Check the address: https needs its full name"
        case .insecure: return "Use https://, or the server's short name or IP"
        case .timedOut: return "It may be loading its model. Try again"
        case .refused(let status, let code, let detail):
            if status == 401 { return "It asked for a token, which Tinker doesn't send" }
            return detail ?? code?.replacingOccurrences(of: "_", with: " ") ?? "It answered HTTP \(status)"
        }
    }
}

/// What `GET /health` says, for Settings' connection test.
public struct OCRServerStatus: Equatable, Sendable {
    public let model: String?
    public let backend: String?
    public let device: String?

    /// "PP-OCRv5 · directml": what's running and where, for the row that says it's connected.
    public var summary: String {
        let parts = [model ?? backend, device].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? "OCR server" : parts.joined(separator: " · ")
    }

    public static func parse(status: Int, body: Data) -> Result<OCRServerStatus, OCRFailure> {
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        guard status == 200 else {
            return .failure(.refused(status: status, code: object?["error"] as? String,
                                     detail: OCRResult.detail(in: object)))
        }
        // Anything else that answers `/health` with 200 (a web server's index, another service)
        // isn't an OCR server, and saying "connected" to it would be a lie.
        guard let object, object["ok"] as? Bool == true else {
            return .failure(.refused(status: status, code: "not_an_ocr_server", detail: nil))
        }
        return .success(OCRServerStatus(model: object["model"] as? String, backend: object["backend"] as? String,
                                        device: object["device"] as? String))
    }
}

// MARK: - Client

private let log = Logger(subsystem: "dev.tinker.app", category: "screen-tools")

/// Sends a captured image to the server and reads what comes back. One request per call, on a
/// session of its own, so nothing is cached, kept or reused: the image goes out when you ask for
/// it, and not at any other time.
public struct OCRServerClient: Sendable {
    /// How long to wait for the connection. A server that is off, or on a network this Mac isn't
    /// on, never answers the first packet, so this is also how long "down" takes to be said.
    public var connectTimeout: TimeInterval
    /// How long the server has to answer once it has the image: a document model loading cold can
    /// take a good while, a screenshot on a loaded one well under a second.
    public var readTimeout: TimeInterval

    public init(connectTimeout: TimeInterval = 5, readTimeout: TimeInterval = 90) {
        self.connectTimeout = connectTimeout
        self.readTimeout = readTimeout
    }

    /// Reads the text in a PNG. Never throws: every way it can go wrong is an `OCRFailure`.
    public func recognize(png: Data, at base: URL) async -> OCRResult {
        var request = URLRequest(url: OCRServerAddress.ocrURL(base))
        request.httpMethod = "POST"
        request.setValue("image/png", forHTTPHeaderField: "Content-Type")
        switch await send(request, body: png) {
        case .success(let reply): return OCRResult.parse(status: reply.status, body: reply.body)
        case .failure(let failure): return .failed(failure)
        }
    }

    /// Settings' connection test: asks `/health` and says what answered.
    public func status(at base: URL) async -> Result<OCRServerStatus, OCRFailure> {
        var request = URLRequest(url: OCRServerAddress.healthURL(base))
        request.httpMethod = "GET"
        switch await send(request, body: nil) {
        case .success(let reply): return OCRServerStatus.parse(status: reply.status, body: reply.body)
        case .failure(let failure): return .failure(failure)
        }
    }

    // MARK: Transport

    private struct Reply { let status: Int; let body: Data }

    /// URLSession's request timeout is the silence allowed *at any point*, so on its own it can't
    /// tell "never connected" (say so in five seconds) from "took the image and is thinking"
    /// (allow ninety). The watch can: it sees the first bytes of the body leave, which only happens
    /// once the connection, and the TLS handshake over it, is up.
    private func send(_ request: URLRequest, body: Data?) async -> Result<Reply, OCRFailure> {
        var request = request
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        if body == nil {
            // A health check answers at once: no answer within the connect time is no answer.
            request.timeoutInterval = connectTimeout
            configuration.timeoutIntervalForResource = connectTimeout
        } else {
            request.timeoutInterval = readTimeout
            configuration.timeoutIntervalForResource = connectTimeout + readTimeout + 30
        }
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        let watch = ConnectionWatch()
        let work = Task { () -> (Data, URLResponse) in
            if let body { return try await session.upload(for: request, from: body, delegate: watch) }
            return try await session.data(for: request, delegate: watch)
        }
        let timer = Task { [connectTimeout] in
            try? await Task.sleep(for: .seconds(connectTimeout))
            guard !Task.isCancelled, body != nil, watch.expireIfNotConnected() else { return }
            work.cancel()
        }
        defer { timer.cancel() }

        do {
            let (data, response) = try await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                work.cancel()
            }
            guard let http = response as? HTTPURLResponse else { return .failure(.unreachable) }
            return .success(Reply(status: http.statusCode, body: data))
        } catch {
            let failure = Self.classify(error, expired: watch.expired, connected: watch.connected)
            log.error("OCR server request failed: \(String(describing: error), privacy: .public)")
            return .failure(failure)
        }
    }

    static func classify(_ error: Error, expired: Bool, connected: Bool) -> OCRFailure {
        if expired { return .unreachable }
        switch (error as? URLError)?.code {
        case .timedOut:
            return connected ? .timedOut : .unreachable
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
             .clientCertificateRequired:
            return .certificate
        case .appTransportSecurityRequiresSecureConnection:
            return .insecure
        default:
            // Refused, no route, no such host, offline, dropped halfway: from where the user sits
            // the server isn't there.
            return .unreachable
        }
    }
}

/// Sees whether the request got as far as sending its body, and lets the connect deadline end it
/// if not. Per-request delegate, called on the session's queue.
private final class ConnectionWatch: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private struct State {
        var connected = false
        var expired = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var connected: Bool { state.withLock { $0.connected } }
    var expired: Bool { state.withLock { $0.expired } }

    /// Under the lock, so a body that starts leaving at the deadline isn't cut off after the fact.
    func expireIfNotConnected() -> Bool {
        state.withLock { state in
            guard !state.connected else { return false }
            state.expired = true
            return true
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        state.withLock { $0.connected = true }
    }
}
