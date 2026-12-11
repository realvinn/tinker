import Foundation

/// A tab or window position reported by ChromeControl's switch AppleScript: `index` of `count`.
public struct ChromePosition: Equatable {
    public let index: Int
    public let count: Int
    public init(index: Int, count: Int) {
        self.index = index
        self.count = count
    }
}

/// Parses the `"index,count"` string the switch script returns (e.g. "3,28"). Tolerates
/// surrounding whitespace; returns nil for anything that isn't exactly two integer fields.
public func parseChromePosition(_ raw: String) -> ChromePosition? {
    let parts = raw.split(separator: ",", omittingEmptySubsequences: false)
    guard parts.count == 2,
          let index = Int(parts[0].trimmingCharacters(in: .whitespaces)),
          let count = Int(parts[1].trimmingCharacters(in: .whitespaces))
    else { return nil }
    return ChromePosition(index: index, count: count)
}
