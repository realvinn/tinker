import Foundation

// The protocol of the streaming speech server Dictation talks to, the only thing that recognises
// its speech: a WebSocket that takes 16 kHz mono 16-bit PCM and sends back JSON. Read off a live
// server:
//
//   → {"type":"start","sample_rate":16000,"channels":1}        first, as text
//   ← {"type":"ready","sample_rate":16000,"engine":"…",…}       or {"type":"error",…}
//   → binary frames of little-endian Int16 samples
//   ← {"type":"partial","revision":3,"text":"Can you send me the notes after","t0":3.56,…}
//   ← {"type":"final","seq":1,"text":"Can you send me the notes after?","t0":3.56,"t1":6.32,…}
//   → {"type":"stop"}
//   ← {"type":"final",…,"reason":"flush"}   for the segment still open, then
//   ← {"type":"flushed","next_seq":3}       and the server closes the socket
//
// The server cuts speech into segments at pauses (and at a maximum length). A partial is its
// current guess for the open segment, whole, not a delta: each one replaces the last, and may
// rewrite words it sent before ("Hell" → "Hello,", "3" → "3:30"). A final settles a segment, with
// punctuation, sometimes after a second rescoring pass, and never changes. The next segment's
// partials start again from revision 1 with only that segment's words.

/// One message from the server.
public enum DictationServerMessage: Equatable, Sendable {
    case ready(engine: String?)
    /// The open segment's current guess; `start` is where the segment began, in seconds.
    case partial(text: String, revision: Int, start: Double)
    /// A settled segment.
    case final(seq: Int, text: String, start: Double, end: Double)
    /// After `stop`: everything has been settled and the server is closing.
    case flushed
    case error(String, recoverable: Bool)
    /// A message this client doesn't use (a newer server's extras): ignored.
    case other(String)

    /// Nil for text that isn't a JSON object with a `type`.
    public static func parse(_ text: String) -> DictationServerMessage? {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["type"] as? String else { return nil }
        func number(_ key: String) -> Double? { (object[key] as? NSNumber)?.doubleValue }
        switch type {
        case "ready":
            return .ready(engine: object["engine"] as? String)
        case "partial":
            return .partial(text: object["text"] as? String ?? "", revision: Int(number("revision") ?? 0),
                            start: number("t0") ?? 0)
        case "final":
            return .final(seq: Int(number("seq") ?? -1), text: object["text"] as? String ?? "",
                          start: number("t0") ?? 0, end: number("t1") ?? 0)
        case "flushed":
            return .flushed
        case "error":
            return .error(object["error"] as? String ?? "Unknown error",
                          recoverable: object["recoverable"] as? Bool ?? false)
        default:
            return .other(type)
        }
    }
}

/// What the client sends.
public enum DictationServerRequest {
    public static let sampleRate = 16_000
    public static let start = #"{"type":"start","sample_rate":16000,"channels":1}"#
    public static let stop = #"{"type":"stop"}"#
}

/// Turns the server's messages into transcript updates (`DictationTranscript.apply`): a partial is
/// the live guess, a final is settled text. Guards the orderings the transcript can't:
/// - a partial older than one already shown (a lower revision of the same segment) is dropped;
/// - a partial for a segment already settled (arriving after its final) is dropped;
/// - a final that arrives after the next segment's first partial (its rescoring outlasted the
///   pause) settles its own text and then puts the newer partial back, rather than wiping it until
///   the next one arrives;
/// - a final seen twice is settled once.
/// Segments are told apart by time: the next one starts at or after the previous one's end (later
/// still after a pause). Times are compared with `slack`, so a server nudging a segment's start by
/// a few milliseconds between messages doesn't split it in two.
public struct DictationServerSegments: Sendable {
    public struct Update: Equatable, Sendable {
        public var text: String
        public var isFinal: Bool
        public init(text: String, isFinal: Bool) { self.text = text; self.isFinal = isFinal }
    }

    static let slack = 0.1

    private var partial: (text: String, revision: Int, start: Double)?
    private var settled = Set<Int>()
    /// The end of the latest settled segment.
    private var settledThrough = -Double.infinity

    public init() {}

    public mutating func take(_ message: DictationServerMessage) -> [Update] {
        switch message {
        case .partial(let text, let revision, let start):
            guard start >= settledThrough - Self.slack else { return [] }   // its segment is settled
            if let shown = partial {
                if abs(shown.start - start) < Self.slack, shown.revision >= revision { return [] }
                if start < shown.start - Self.slack { return [] }   // an older segment's late guess
            }
            partial = (text, revision, start)
            return [Update(text: text, isFinal: false)]
        case .final(let seq, let text, _, let end):
            guard seq < 0 || settled.insert(seq).inserted else { return [] }
            settledThrough = max(settledThrough, end)
            var updates = [Update(text: text, isFinal: true)]
            if let shown = partial, shown.start >= end - Self.slack {
                updates.append(Update(text: shown.text, isFinal: false))   // the next segment's guess stays
            } else {
                partial = nil
            }
            return updates
        case .ready, .flushed, .error, .other:
            return []
        }
    }
}

public enum DictationServerAddress {
    /// The server's address as typed in Settings, or nil when it can't be one: a `ws://` or
    /// `wss://` URL with a host. Surrounding spaces are ignored.
    public static func url(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(), scheme == "ws" || scheme == "wss",
              let host = components.host, !host.isEmpty,
              let url = components.url else { return nil }
        return url
    }
}
