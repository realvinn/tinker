import Foundation

// MARK: Log formats
//
// Neither tool documents its session logs, and both change them between releases, so this is what
// was actually there when the parsers were written (13 Nov 2026: Claude Code 2.1.323, Codex CLI
// 0.167.2 and its 0.167.0 alpha). Structure only. Parsing takes only the fields named here, accepts
// anything else, and treats a missing or odd field as "this line has nothing for us": a format
// that drifts shows up as numbers going to zero, never as a crash or a wrong total.
//
// Claude Code: `~/.claude/projects/<project>/<session>.jsonl`, plus `<session>/subagents/**.jsonl`
// for sub-agents (the parser walks every `.jsonl` below the projects folder). One JSON object per
// line, `type` naming the kind (`user`, `assistant`, `attachment`, `system`, `cost-state`,
// `ai-title`, …). The lines that matter have `type == "assistant"` and carry
//   timestamp                          ISO 8601, UTC, fractional seconds
//   requestId                          "req_…" (absent on synthetic lines)
//   message.id                         "msg_…"
//   message.model                      "claude-opus-5-5", … or "<synthetic>" for client-made notices
//   message.usage.input_tokens         uncached input
//   message.usage.output_tokens
//   message.usage.cache_creation_input_tokens
//   message.usage.cache_read_input_tokens
//   message.usage.cache_creation.{ephemeral_5m_input_tokens, ephemeral_1h_input_tokens}
// A reply is logged once per content block (text, thinking, each tool call), every copy carrying
// the same ids and usage, and a streamed reply can first appear with a partial `output_tokens`.
// So records are de-duplicated on message.id + requestId across all files and the largest value of
// each field wins. Sub-agent and resumed-session files can repeat records from another file; the
// same key covers that. `cost-state` lines hold a running dollar total per session; they are
// ignored, since the figure here must be derivable from the tokens.
//
// Codex: `~/.codex/sessions/YYYY/MM/DD/rollout-<time>-<id>.jsonl`. A week or so after a session,
// Codex compresses it to `.jsonl.zst`, which is not read (no decompressor ships with macOS, and
// the 7-day window is mostly plain files). Lines are `{timestamp, ordinal, type, payload}`. Used:
//   type "turn_context"       payload.model ("gpt-…"): the model for the token counts after it
//   type "event_msg" with payload.type "token_count":
//     payload.info.total_token_usage.{input_tokens, cached_input_tokens, cache_write_input_tokens,
//                                     output_tokens, reasoning_output_tokens, total_tokens}
//         running totals for the session; `input_tokens` INCLUDES the cached part, and
//         `output_tokens` includes reasoning
//     payload.info.last_token_usage.{…same keys}   the latest request alone
//     payload.rate_limits.{limit_id, primary, secondary}, each {used_percent, window_minutes,
//         resets_at}: `resets_at` is Unix seconds; primary is the 300-minute window and secondary
//         the 10080-minute one. Only `limit_id == "codex"` carries them; a second event with
//         `limit_id == "premium"` and null windows follows many requests.
// `token_count` is logged more than once per request (the second repeats the totals under another
// limit id), so adding `last_token_usage` per event would double count. The running totals are
// used instead: a request's usage is the growth of `total_token_usage` since the event before it
// in the same file, and an unchanged total is a repeat. The account's plan type and credit balance
// sit in the same object; they are not read. The newer `token_usage_record` lines carry the same
// numbers per response and are not needed.
// Claude's plan limits (the percentages claude.ai shows) are not in the logs at all: they come
// from an authenticated request, which this toy never makes.

/// Quick byte-level tests so the many lines that cannot matter are never parsed as JSON.
enum LineBytes {
    /// True when `needle` occurs in `data`.
    static func contains(_ data: Data, _ needle: StaticString) -> Bool {
        guard needle.utf8CodeUnitCount > 0 else { return true }
        return data.withUnsafeBytes { haystack -> Bool in
            guard let base = haystack.baseAddress else { return false }
            return memmem(base, haystack.count, needle.utf8Start, needle.utf8CodeUnitCount) != nil
        }
    }

    static func object(_ line: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    }

    /// A non-negative whole number from whatever the JSON held (an int, a double, an NSNumber).
    static func count(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double.isFinite else { return nil }
        return Int(max(0, min(double, 9e15)))
    }

    static func double(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }
}

/// Claude Code transcript lines.
public enum ClaudeLogParser {
    /// The usage a line records, or nil when it records none (any other kind of line, a client-made
    /// "<synthetic>" notice, an empty or malformed record).
    public static func parse(line: Data) -> UsageEvent? {
        guard LineBytes.contains(line, "\"usage\""), LineBytes.contains(line, "assistant"),
              let object = LineBytes.object(line),
              (object["type"] as? String) == "assistant",
              let message = object["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let model = message["model"] as? String, !model.isEmpty, model != "<synthetic>",
              let stamp = object["timestamp"] as? String, let time = LogTime.parse(stamp)
        else { return nil }

        let creation = usage["cache_creation"] as? [String: Any]
        let write5m = LineBytes.count(creation?["ephemeral_5m_input_tokens"]) ?? 0
        let write1h = LineBytes.count(creation?["ephemeral_1h_input_tokens"]) ?? 0
        let written = LineBytes.count(usage["cache_creation_input_tokens"]) ?? (write5m + write1h)
        let tokens = TokenUsage(input: LineBytes.count(usage["input_tokens"]) ?? 0,
                                output: LineBytes.count(usage["output_tokens"]) ?? 0,
                                cacheWrite: written, cacheWrite1h: write1h,
                                cacheRead: LineBytes.count(usage["cache_read_input_tokens"]) ?? 0)
        guard !tokens.isEmpty else { return nil }

        let messageID = message["id"] as? String
        let requestID = object["requestId"] as? String
        let key = (messageID == nil && requestID == nil) ? nil : "\(messageID ?? "")|\(requestID ?? "")"
        return UsageEvent(agent: .claude, model: model, time: time, usage: tokens, key: key)
    }
}

/// What the Codex parser carries from line to line of one file.
public struct CodexFileState: Equatable, Sendable {
    /// The model named by the latest `turn_context`.
    public var model: String?
    /// The session's running totals at the last `token_count`, in the log's own terms.
    var lastTotal: CodexTotals?

    public init() {}
}

/// Codex's counters as logged: `input` includes `cached`.
struct CodexTotals: Equatable, Sendable {
    var input = 0, cached = 0, cacheWrite = 0, output = 0

    init(input: Int = 0, cached: Int = 0, cacheWrite: Int = 0, output: Int = 0) {
        self.input = input; self.cached = cached; self.cacheWrite = cacheWrite; self.output = output
    }

    init?(_ object: [String: Any]?) {
        guard let object else { return nil }
        let input = LineBytes.count(object["input_tokens"])
        let output = LineBytes.count(object["output_tokens"])
        guard input != nil || output != nil else { return nil }
        self.init(input: input ?? 0, cached: LineBytes.count(object["cached_input_tokens"]) ?? 0,
                  cacheWrite: LineBytes.count(object["cache_write_input_tokens"]) ?? 0, output: output ?? 0)
    }

    /// True when no counter went backwards from `previous`.
    func continues(_ previous: CodexTotals) -> Bool {
        input >= previous.input && cached >= previous.cached && cacheWrite >= previous.cacheWrite && output >= previous.output
    }

    func minus(_ other: CodexTotals) -> CodexTotals {
        CodexTotals(input: input - other.input, cached: cached - other.cached,
                    cacheWrite: cacheWrite - other.cacheWrite, output: output - other.output)
    }

    /// The four disjoint kinds: fresh input is what is left of `input` after the cached and
    /// cache-written parts.
    var usage: TokenUsage {
        TokenUsage(input: input - cached - cacheWrite, output: output, cacheWrite: cacheWrite, cacheRead: cached)
    }
}

public struct CodexLineResult: Equatable, Sendable {
    public var event: UsageEvent?
    public var limits: RateLimitSnapshot?
}

/// Codex rollout lines. Stateful because a request's usage is the growth of a running total.
public enum CodexLogParser {
    public static func parse(line: Data, state: inout CodexFileState) -> CodexLineResult {
        guard LineBytes.contains(line, "token_count") || LineBytes.contains(line, "turn_context"),
              let object = LineBytes.object(line), let payload = object["payload"] as? [String: Any]
        else { return CodexLineResult() }

        // Dispatch on the line's own type: a context line's long instructions can mention either word.
        if (object["type"] as? String) == "turn_context" {
            let nested = ((payload["collaboration_mode"] as? [String: Any])?["settings"] as? [String: Any])?["model"] as? String
            if let model = (payload["model"] as? String) ?? nested, !model.isEmpty { state.model = model }
            return CodexLineResult()
        }

        guard (object["type"] as? String) == "event_msg", (payload["type"] as? String) == "token_count",
              let stamp = object["timestamp"] as? String, let time = LogTime.parse(stamp)
        else { return CodexLineResult() }

        var result = CodexLineResult()
        result.limits = limits(in: payload["rate_limits"] as? [String: Any], observedAt: time)

        if let info = payload["info"] as? [String: Any],
           let total = CodexTotals(info["total_token_usage"] as? [String: Any]) {
            let last = CodexTotals(info["last_token_usage"] as? [String: Any])
            var delta: CodexTotals?
            if let previous = state.lastTotal {
                if total == previous {
                    delta = nil                                   // the same request logged again
                } else if total.continues(previous) {
                    delta = total.minus(previous)
                } else {
                    delta = last ?? total                         // the totals restarted (a new session in the file, a compaction)
                }
            } else {
                // The first reading in this file: the latest request alone if the log says what it
                // was (a resumed session's totals already include earlier work), else the total.
                delta = last ?? total
            }
            state.lastTotal = total
            if let delta {
                let usage = delta.usage
                if !usage.isEmpty {
                    result.event = UsageEvent(agent: .codex, model: state.model ?? "unknown", time: time, usage: usage)
                }
            }
        }
        return result
    }

    private static func limits(in object: [String: Any]?, observedAt: Date) -> RateLimitSnapshot? {
        guard let object else { return nil }
        // Only the main limit's windows; another limit id carries nulls.
        if let id = object["limit_id"] as? String, id != "codex" { return nil }
        let primary = window(object["primary"] as? [String: Any])
        let secondary = window(object["secondary"] as? [String: Any])
        guard primary != nil || secondary != nil else { return nil }
        return RateLimitSnapshot(observedAt: observedAt, primary: primary, secondary: secondary)
    }

    private static func window(_ object: [String: Any]?) -> RateLimitWindow? {
        guard let object, let used = LineBytes.double(object["used_percent"]),
              let minutes = LineBytes.count(object["window_minutes"]), minutes > 0,
              let reset = LineBytes.double(object["resets_at"]), reset > 0 else { return nil }
        return RateLimitWindow(usedPercent: used, windowMinutes: minutes, resetsAt: Date(timeIntervalSince1970: reset))
    }
}
