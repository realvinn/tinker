import Foundation
import Network
import Testing
@testable import TinkerCore

// Replies as the OCR service sends them (its source, 2026-11-21): the shapes of `POST /ocr` and
// `GET /health`, and a real HTTP server on the loopback interface for the client.

// MARK: - Address

@Test func theOCRServerAddressTakesAnHTTPAddressOrABareHost() {
    #expect(OCRServerAddress.url(from: "http://server:8000")?.absoluteString == "http://server:8000")
    #expect(OCRServerAddress.url(from: "  https://ocr.team.example/  ")?.absoluteString == "https://ocr.team.example")
    #expect(OCRServerAddress.url(from: "HTTPS://Server.Example")?.scheme == "https")
    // A bare host:port is the service's own plain http.
    #expect(OCRServerAddress.url(from: "server:8000")?.absoluteString == "http://server:8000")
    #expect(OCRServerAddress.url(from: "192.0.2.7:8000")?.absoluteString == "http://192.0.2.7:8000")
    // A path is kept, for a server behind a reverse proxy.
    #expect(OCRServerAddress.url(from: "https://host/ocr-api/")?.absoluteString == "https://host/ocr-api")
}

@Test func anythingElseIsNotAnOCRServerAddress() {
    #expect(OCRServerAddress.url(from: "") == nil)
    #expect(OCRServerAddress.url(from: "   ") == nil)
    #expect(OCRServerAddress.url(from: "wss://server.example/stream") == nil)
    #expect(OCRServerAddress.url(from: "ftp://server.example") == nil)
    #expect(OCRServerAddress.url(from: "http://") == nil)
    #expect(OCRServerAddress.url(from: "https:///ocr") == nil)
}

@Test func theRequestPathsFollowTheBase() throws {
    let plain = try #require(OCRServerAddress.url(from: "http://server:8000"))
    #expect(OCRServerAddress.ocrURL(plain).absoluteString == "http://server:8000/ocr")
    #expect(OCRServerAddress.healthURL(plain).absoluteString == "http://server:8000/health")
    let proxied = try #require(OCRServerAddress.url(from: "https://host/ocr-api"))
    #expect(OCRServerAddress.ocrURL(proxied).absoluteString == "https://host/ocr-api/ocr")
}

// MARK: - What came back

private func parse(_ status: Int, _ body: String) -> OCRResult {
    OCRResult.parse(status: status, body: Data(body.utf8))
}

@Test func aReadIsItsText() {
    #expect(parse(200, #"{"markdown": "Technician: A. Sample  Date: 04/09/2026", "pages": 1, "ms": 344, "model": "PP-OCRv5"}"#)
            == .text("Technician: A. Sample  Date: 04/09/2026"))
    // Plain lines from a screenshot, or markdown paragraphs from a document model: both arrive as `markdown`.
    #expect(parse(200, #"{"markdown": "\n  one\ntwo\n\n", "pages": 1, "ms": 9, "model": "m"}"#) == .text("one\ntwo"))
}

@Test func aBlankImageIsNoTextNotAFault() {
    // The service answers a read that found nothing with 502 and says so; a 200 with nothing is the same.
    #expect(parse(502, #"{"error": "ocr_empty", "pages": 1, "hint": "the model returned no text for this input"}"#) == .noText)
    #expect(parse(200, #"{"markdown": "  \n ", "pages": 1, "ms": 5, "model": "m"}"#) == .noText)
}

@Test func aRefusalCarriesTheServersOwnWords() {
    let busy = parse(503, #"{"error": "insufficient_vram", "free_mb": 812, "need_mb": 3000, "hint": "the GPU is busy"}"#)
    #expect(busy == .failed(.refused(status: 503, code: "insufficient_vram", detail: "the GPU is busy")))
    #expect(parse(500, #"{"error": "ocr_failed", "detail": "boom"}"#)
            == .failed(.refused(status: 500, code: "ocr_failed", detail: "boom")))
    #expect(parse(401, #"{"error": "unauthorized"}"#) == .failed(.refused(status: 401, code: "unauthorized", detail: nil)))
    // Whatever else answered (a web server's error page, an empty body) is still a refusal, not a crash.
    #expect(parse(404, "<html>not found</html>") == .failed(.refused(status: 404, code: nil, detail: nil)))
    #expect(parse(200, "<html>welcome</html>") == .failed(.refused(status: 200, code: "not_an_ocr_reply", detail: nil)))
}

@Test func theFailuresSayWhatToDo() {
    #expect(OCRFailure.unreachable.title == "The OCR server is down")
    #expect(OCRFailure.unreachable.detail.contains("Settings"))
    #expect(OCRFailure.noAddress.detail.contains("Settings"))
    #expect(OCRFailure.certificate.detail.contains("full name"))
    #expect(OCRFailure.insecure.detail.contains("https://"))
    #expect(OCRFailure.unreachable.symbol == "network.slash")
    #expect(OCRFailure.refused(status: 500, code: "x", detail: nil).symbol == "exclamationmark.triangle")

    let token = OCRFailure.refused(status: 401, code: "unauthorized", detail: nil)
    #expect(token.title.contains("token"))
    let busy = OCRFailure.refused(status: 503, code: "insufficient_vram", detail: "the GPU is busy")
    #expect(busy.title == "The OCR server is busy")
    #expect(busy.detail == "the GPU is busy")
    let other = OCRFailure.refused(status: 500, code: "load_failed", detail: nil)
    #expect(other.title == "The OCR server couldn't read it")
    #expect(other.detail == "load failed")
    #expect(OCRFailure.refused(status: 418, code: nil, detail: nil).detail == "It answered HTTP 418")
}

// MARK: - Health

@Test func theHealthReplyNamesWhatIsRunning() {
    let health = #"{"ok": true, "role": "all", "backend": "rapidocr", "model": "PP-OCRv5", "device": "directml", "dtype": null, "task": null, "loaded": false, "providers": null, "vram_total_mb": null, "idle_seconds": 0, "max_pages": 40}"#
    let status = OCRServerStatus.parse(status: 200, body: Data(health.utf8))
    #expect(status == .success(OCRServerStatus(model: "PP-OCRv5", backend: "rapidocr", device: "directml")))
    #expect((try? status.get())?.summary == "PP-OCRv5 · directml")
    #expect(OCRServerStatus(model: nil, backend: "paddleocr-vl", device: nil).summary == "paddleocr-vl")
    #expect(OCRServerStatus(model: nil, backend: nil, device: nil).summary == "OCR server")
}

@Test func somethingThatIsNotAnOCRServerIsNotConnected() {
    // A web server answering /health with its index page, or any JSON that doesn't say ok.
    #expect(OCRServerStatus.parse(status: 200, body: Data("<html></html>".utf8))
            == .failure(.refused(status: 200, code: "not_an_ocr_server", detail: nil)))
    #expect(OCRServerStatus.parse(status: 200, body: Data(#"{"ok": false}"#.utf8))
            == .failure(.refused(status: 200, code: "not_an_ocr_server", detail: nil)))
    #expect(OCRServerStatus.parse(status: 401, body: Data(#"{"error": "unauthorized"}"#.utf8))
            == .failure(.refused(status: 401, code: "unauthorized", detail: nil)))
}

// MARK: - Settings and copied text

@Test func theOCRServerAddressIsSavedTrimmedAndNotByDefault() {
    let backing = InMemoryStore()
    let store = ScreenToolsSettingsStore(store: backing)
    #expect(store.load().ocrServerAddress.isEmpty)
    var settings = store.load()
    settings.ocrServerAddress = "  http://server:8000\n"
    store.save(settings)
    #expect(store.load().ocrServerAddress == "http://server:8000")
    settings.ocrServerAddress = ""
    store.save(settings)
    #expect(backing.strings[ScreenToolsSettingsStore.ocrServerKey] == nil)
    #expect(store.load() == ScreenToolsSettings())
}

@Test func theServersLinesAreCopiedAsLinesOrAsOneRun() {
    let reply = "Quarterly report\nPrepared by the finance\nteam\n\nTotals are in the exam-\nple table"
    #expect(ScreenToolsText.copiedText(from: reply, keepLineBreaks: true)
            == "Quarterly report\nPrepared by the finance\nteam\n\nTotals are in the example table")
    #expect(ScreenToolsText.copiedText(from: reply, keepLineBreaks: false)
            == "Quarterly report Prepared by the finance team Totals are in the example table")
    #expect(ScreenToolsText.copiedText(from: "a\r\nb\r\n\r\n\r\nc", keepLineBreaks: true) == "a\nb\n\nc")
    #expect(ScreenToolsText.copiedText(from: " \n\n ", keepLineBreaks: true).isEmpty)
}

// MARK: - The client, over a real connection

/// A real HTTP server on the loopback interface: the client's requests travel a real connection,
/// so what is tested is what leaves the app, not a stub of URLSession.
private final class LoopbackServer: @unchecked Sendable {
    struct Request: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    enum Reply: Sendable {
        case json(status: Int, String)
        /// Takes the request, never answers.
        case silence
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "ocr-loopback-server")
    private let lock = NSLock()
    private var seen: [Request] = []
    private var connections: [NWConnection] = []
    private let respond: @Sendable (Request) -> Reply

    var port: UInt16 { listener.port?.rawValue ?? 0 }
    var requests: [Request] { lock.withLock { seen } }
    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }

    private init(_ respond: @escaping @Sendable (Request) -> Reply) throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters)
        self.respond = respond
    }

    static func start(_ respond: @escaping @Sendable (Request) -> Reply) async throws -> LoopbackServer {
        let server = try LoopbackServer(respond)
        server.listener.newConnectionHandler = { [unowned server] connection in server.serve(connection) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once()
            server.listener.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.first() { continuation.resume() }
                case .failed(let error): if once.first() { continuation.resume(throwing: error) }
                default: break
                }
            }
            server.listener.start(queue: server.queue)
        }
        return server
    }

    func stop() {
        listener.cancel()
        let open = lock.withLock { connections }
        for connection in open { connection.cancel() }
    }

    private func serve(_ connection: NWConnection) {
        lock.withLock { connections.append(connection) }
        connection.start(queue: queue)
        receive(on: connection, buffer: Buffer())
    }

    private func receive(on connection: NWConnection, buffer: Buffer) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            if let data { buffer.data.append(data) }
            if let request = Self.parse(buffer.data) {
                self.lock.withLock { self.seen.append(request) }
                if case .json(let status, let body) = self.respond(request) {
                    let head = "HTTP/1.1 \(status) X\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
                }
                return
            }
            if isComplete || error != nil { connection.cancel(); return }
            self.receive(on: connection, buffer: buffer)
        }
    }

    /// The request once its head and its whole body have arrived; nil until then.
    private static func parse(_ data: Data) -> Request? {
        guard let split = data.range(of: Data("\r\n\r\n".utf8)),
              let head = String(data: data[..<split.lowerBound], encoding: .utf8) else { return nil }
        var lines = head.components(separatedBy: "\r\n")
        let start = lines.removeFirst().split(separator: " ")
        guard start.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let body = data[split.upperBound...]
        let expected = Int(headers["content-length"] ?? "0") ?? 0
        guard body.count >= expected else { return nil }
        return Request(method: String(start[0]), path: String(start[1]), headers: headers, body: Data(body.prefix(expected)))
    }

    private final class Buffer: @unchecked Sendable { var data = Data() }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var spent = false
        func first() -> Bool { lock.withLock { defer { spent = true }; return !spent } }
    }
}

private let readReply = #"{"markdown": "Hello\nworld", "pages": 1, "ms": 12, "model": "PP-OCRv5"}"#

@Test func theClientPostsTheImageAndReadsTheText() async throws {
    let png = Data((0..<6000).map { UInt8($0 % 251) })
    let server = try await LoopbackServer.start { _ in .json(status: 200, readReply) }
    defer { server.stop() }
    let result = await OCRServerClient().recognize(png: png, at: server.baseURL)
    #expect(result == .text("Hello\nworld"))
    let request = try #require(server.requests.first)
    #expect(request.method == "POST")
    #expect(request.path == "/ocr")
    #expect(request.headers["content-type"] == "image/png")
    #expect(request.body == png)
}

@Test func theClientKeepsAProxyPath() async throws {
    let server = try await LoopbackServer.start { _ in .json(status: 200, readReply) }
    defer { server.stop() }
    let base = try #require(OCRServerAddress.url(from: "\(server.baseURL.absoluteString)/ocr-api/"))
    _ = await OCRServerClient().recognize(png: Data([1, 2, 3]), at: base)
    #expect(server.requests.first?.path == "/ocr-api/ocr")
}

@Test func aBlankReadAndARefusalComeBackAsThemselves() async throws {
    let blank = try await LoopbackServer.start { _ in .json(status: 502, #"{"error": "ocr_empty", "pages": 1}"#) }
    defer { blank.stop() }
    #expect(await OCRServerClient().recognize(png: Data([1]), at: blank.baseURL) == .noText)

    let busy = try await LoopbackServer.start { _ in
        .json(status: 503, #"{"error": "insufficient_vram", "hint": "the GPU is busy"}"#)
    }
    defer { busy.stop() }
    #expect(await OCRServerClient().recognize(png: Data([1]), at: busy.baseURL)
            == .failed(.refused(status: 503, code: "insufficient_vram", detail: "the GPU is busy")))
}

@Test func theClientAsksHealthAndSaysWhatAnswered() async throws {
    let server = try await LoopbackServer.start { _ in
        .json(status: 200, #"{"ok": true, "backend": "rapidocr", "model": "PP-OCRv5", "device": "directml"}"#)
    }
    defer { server.stop() }
    let status = await OCRServerClient().status(at: server.baseURL)
    #expect((try? status.get())?.summary == "PP-OCRv5 · directml")
    #expect(server.requests.first?.method == "GET")
    #expect(server.requests.first?.path == "/health")
}

@Test func aServerThatIsOffIsDown() async throws {
    // A port that just stopped listening: the connection is refused at once.
    let gone = try await LoopbackServer.start { _ in .json(status: 200, readReply) }
    let base = gone.baseURL
    gone.stop()
    #expect(await OCRServerClient().recognize(png: Data([1]), at: base) == .failed(.unreachable))
    let health = await OCRServerClient().status(at: base)
    guard case .failure(let failure) = health else {
        Issue.record("a server that is off answered /health")
        return
    }
    #expect(failure == .unreachable)
}

@Test func anAddressThatNeverAnswersIsDownAfterTheConnectTime() async {
    // 192.0.2.1 is reserved for documentation and routes nowhere: the first packet is never
    // answered (or, offline, never leaves). Either way it is down, not slow.
    let client = OCRServerClient(connectTimeout: 0.5, readTimeout: 30)
    let started = Date()
    let result = await client.recognize(png: Data(repeating: 7, count: 4096), at: URL(string: "http://192.0.2.1:8000")!)
    #expect(result == .failed(.unreachable))
    #expect(Date().timeIntervalSince(started) < 10)
}

@Test func aServerThatTakesTheImageAndGoesQuietTimesOut() async throws {
    // It connected and took the image, so this is slow rather than down.
    let server = try await LoopbackServer.start { _ in .silence }
    defer { server.stop() }
    let client = OCRServerClient(connectTimeout: 0.5, readTimeout: 1)
    #expect(await client.recognize(png: Data(repeating: 7, count: 4096), at: server.baseURL) == .failed(.timedOut))
}

@Test func theClientClassifiesTransportErrors() {
    func classify(_ code: URLError.Code, expired: Bool = false, connected: Bool = false) -> OCRFailure {
        OCRServerClient.classify(URLError(code), expired: expired, connected: connected)
    }
    #expect(classify(.cannotConnectToHost) == .unreachable)
    #expect(classify(.cannotFindHost) == .unreachable)
    #expect(classify(.notConnectedToInternet) == .unreachable)
    #expect(classify(.networkConnectionLost, connected: true) == .unreachable)
    #expect(classify(.timedOut, connected: false) == .unreachable)
    #expect(classify(.timedOut, connected: true) == .timedOut)
    #expect(classify(.cancelled, expired: true) == .unreachable)
    #expect(classify(.secureConnectionFailed) == .certificate)
    #expect(classify(.serverCertificateUntrusted) == .certificate)
    #expect(classify(.appTransportSecurityRequiresSecureConnection) == .insecure)
}
