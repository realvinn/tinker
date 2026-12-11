import Foundation

/// Strips tracking parameters from a URL and unwraps a Google search-result redirect, for Quick
/// Actions' "Clean Link on Clipboard". Pure string work on the URL's own text, not a parsed and
/// rebuilt `URL`: `URLComponents` decodes a kept parameter's value on the way in and would have to
/// re-encode it on the way out, and the two encodings don't always match byte for byte. Splitting
/// on `?`, `&`, `=` and `#` by hand keeps every kept parameter exactly as it was typed.
public enum LinkCleaner {
    /// `clean(_:)`'s answer: the (possibly unchanged) text, and how many trackers came out —
    /// unwrapping a Google redirect counts as one, on top of whatever it strips from the parameters
    /// underneath.
    public struct Result: Equatable, Sendable {
        public let text: String
        public let removedCount: Int
    }

    /// Query parameter names stripped outright, wherever they turn up.
    private static let trackerNames: Set<String> = [
        "fbclid", "gclid", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "igshid",
        "mc_cid", "mc_eid", "_hsenc", "_hsmi", "mkt_tok", "ref_src",
    ]
    /// Hosts (and their subdomains) where "si" is itself a share-tracking id; everywhere else it's
    /// left alone, since plenty of other sites use "si" for something real.
    private static let siTrackedHosts: Set<String> = ["youtube.com", "youtu.be", "open.spotify.com"]

    /// `text` unchanged (`removedCount` 0) unless it's an `http`/`https` URL with something to
    /// remove: a non-URL, a URL with no query string, and a URL that's already clean all come back
    /// exactly as given.
    public static func clean(_ text: String) -> Result {
        guard looksLikeURL(text) else { return Result(text: text, removedCount: 0) }
        var working = text
        var removedCount = 0
        if let destination = googleRedirectDestination(working) {
            working = destination
            removedCount += 1
        }
        let stripped = stripTrackers(working)
        return Result(text: stripped.text, removedCount: removedCount + stripped.removedCount)
    }

    // MARK: URL surgery

    /// `scheme://host/path?query#fragment`, split without decoding anything.
    private static func splitURLParts(_ text: String) -> (base: String, query: String?, fragment: String?) {
        var remainder = Substring(text)
        var fragment: String?
        if let hashIndex = remainder.firstIndex(of: "#") {
            fragment = String(remainder[remainder.index(after: hashIndex)...])
            remainder = remainder[..<hashIndex]
        }
        var query: String?
        var base = String(remainder)
        if let questionIndex = remainder.firstIndex(of: "?") {
            query = String(remainder[remainder.index(after: questionIndex)...])
            base = String(remainder[..<questionIndex])
        }
        return (base, query, fragment)
    }

    /// The host in `scheme://host/path`, lower-cased; empty when there's no `://`.
    private static func host(fromBase base: String) -> String {
        guard let schemeRange = base.range(of: "://") else { return "" }
        let afterScheme = base[schemeRange.upperBound...]
        let end = afterScheme.firstIndex(of: "/") ?? afterScheme.endIndex
        return String(afterScheme[..<end]).lowercased()
    }

    /// The path in `scheme://host/path`, leading slash included; empty when there is none.
    private static func path(fromBase base: String) -> String {
        guard let schemeRange = base.range(of: "://") else { return "" }
        let afterScheme = base[schemeRange.upperBound...]
        guard let slashIndex = afterScheme.firstIndex(of: "/") else { return "" }
        return String(afterScheme[slashIndex...])
    }

    private static func looksLikeURL(_ text: String) -> Bool {
        let lower = text.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { return false }
        return !host(fromBase: splitURLParts(text).base).isEmpty
    }

    // MARK: Google redirects

    /// The decoded `q=` destination of a `google.com/url?q=…` (or `www.google.com`, any
    /// subdomain) redirect, or nil when `text` isn't one.
    private static func googleRedirectDestination(_ text: String) -> String? {
        let (base, query, _) = splitURLParts(text)
        let host = host(fromBase: base)
        guard host == "google.com" || host.hasSuffix(".google.com"), path(fromBase: base) == "/url",
              let query else { return nil }
        for pair in query.split(separator: "&", omittingEmptySubsequences: false) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0] == "q" else { continue }
            return String(parts[1]).removingPercentEncoding
        }
        return nil
    }

    // MARK: Tracking parameters

    private static func stripTrackers(_ text: String) -> Result {
        let (base, query, fragment) = splitURLParts(text)
        guard let query, !query.isEmpty else { return Result(text: text, removedCount: 0) }
        let siTracked = isSiTrackedHost(host(fromBase: base))
        var removedCount = 0
        var kept: [Substring] = []
        for pair in query.split(separator: "&", omittingEmptySubsequences: false) {
            let name = String(pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
            if isTracker(name, siTracked: siTracked) {
                removedCount += 1
            } else {
                kept.append(pair)
            }
        }
        guard removedCount > 0 else { return Result(text: text, removedCount: 0) }
        var result = base
        if !kept.isEmpty { result += "?" + kept.joined(separator: "&") }
        if let fragment { result += "#" + fragment }
        return Result(text: result, removedCount: removedCount)
    }

    private static func isTracker(_ name: String, siTracked: Bool) -> Bool {
        guard !name.isEmpty else { return false }
        if name.hasPrefix("utm_") { return true }
        if trackerNames.contains(name) { return true }
        return name == "si" && siTracked
    }

    private static func isSiTrackedHost(_ host: String) -> Bool {
        siTrackedHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}
