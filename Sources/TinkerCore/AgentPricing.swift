import Foundation

/// US dollars per million tokens for one model.
public struct ModelPrice: Equatable, Sendable {
    public let input: Double
    public let output: Double
    /// Writing to the prompt cache with the default five-minute lifetime.
    public let cacheWrite: Double
    /// Writing with the one-hour lifetime.
    public let cacheWrite1h: Double
    public let cacheRead: Double

    public init(input: Double, output: Double, cacheWrite: Double? = nil, cacheWrite1h: Double? = nil,
                cacheRead: Double? = nil) {
        self.input = input
        self.output = output
        self.cacheWrite = cacheWrite ?? input * 1.25
        self.cacheWrite1h = cacheWrite1h ?? input * 2
        self.cacheRead = cacheRead ?? input * 0.1
    }

    /// What `usage` would have cost at these prices.
    public func cost(of usage: TokenUsage) -> Double {
        let write5m = max(0, usage.cacheWrite - usage.cacheWrite1h)
        let dollars = Double(usage.input) * input
            + Double(usage.output) * output
            + Double(write5m) * cacheWrite
            + Double(usage.cacheWrite1h) * cacheWrite1h
            + Double(usage.cacheRead) * cacheRead
        return dollars / 1_000_000
    }
}

/// A small built-in price list, and the one place that says what an "estimated API value" means:
/// the tokens a log shows, priced at the published per-token API rates, as if every one had been
/// bought through the API. Nobody paid that on a subscription, so it is a measure of how much
/// work was done, not a bill. It ignores batch and fast-mode pricing, long-prompt surcharges and
/// regional pricing, and the logs' own token counts are the only input.
///
/// Prices: Anthropic's published first-party API rates, read from Anthropic's model list in the
/// session of 13 Nov 2026. Cache writes are 1.25x the input price (five-minute lifetime) and 2x
/// (one-hour), cache reads 0.1x unless the model's own row says otherwise. Haiku 5.5's cache-read
/// price was not listed and is assumed to be the usual 0.1x.
///
/// A model that is not listed is counted in tokens and left out of the dollar figure (Settings
/// and the menu say how many tokens that was); guessing a family's price for a model nobody has
/// priced would be worse than saying nothing. Codex's models have no entries because no
/// authoritative price list for them was available to check against, so Codex shows tokens only.
/// Add an entry to `table` to price one, and move the date above when the list is checked again.
public enum PriceTable {
    public static let table: [String: ModelPrice] = [
        "claude-fable-5-2": ModelPrice(input: 8, output: 40, cacheRead: 0.20),
        "claude-mythos-5-2": ModelPrice(input: 8, output: 40, cacheRead: 0.20),
        "claude-fable-5-1": ModelPrice(input: 10, output: 50, cacheRead: 0.25),
        "claude-mythos-5-1": ModelPrice(input: 10, output: 50, cacheRead: 0.25),
        "claude-fable-5": ModelPrice(input: 10, output: 50, cacheRead: 1.00),
        "claude-opus-5-5": ModelPrice(input: 4, output: 20, cacheRead: 0.20),
        "claude-opus-5": ModelPrice(input: 5, output: 25),
        "claude-opus-4-8": ModelPrice(input: 5, output: 25),
        "claude-opus-4-7": ModelPrice(input: 5, output: 25),
        "claude-opus-4-6": ModelPrice(input: 5, output: 25),
        "claude-sonnet-5-5": ModelPrice(input: 2, output: 10, cacheRead: 0.10),
        "claude-sonnet-5": ModelPrice(input: 2, output: 10),
        "claude-sonnet-4-6": ModelPrice(input: 3, output: 15),
        "claude-haiku-5-5": ModelPrice(input: 0.10, output: 0.50),
        "claude-haiku-4-5": ModelPrice(input: 1, output: 5),
    ]

    /// The price for a model id, or nil for one that is not listed. A trailing date
    /// (`-20251001`) and a context suffix (`[1m]`) are ignored; nothing else is guessed.
    public static func price(for model: String, in table: [String: ModelPrice] = PriceTable.table) -> ModelPrice? {
        table[normalised(model)]
    }

    static func normalised(_ model: String) -> String {
        var id = model.lowercased()
        if let bracket = id.firstIndex(of: "[") { id = String(id[..<bracket]) }
        if let dash = id.lastIndex(of: "-") {
            let tail = id[id.index(after: dash)...]
            if tail.count == 8, tail.allSatisfy(\.isNumber) { id = String(id[..<dash]) }
        }
        return id
    }
}
