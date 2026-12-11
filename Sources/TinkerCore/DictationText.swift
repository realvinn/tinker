import CoreGraphics
import Foundation

// The text half of Dictation, apart from the microphone, the network, AppKit and the event tap so
// the tests drive it: putting the speech server's partial and final results together, joining
// segments, and cutting the text into pieces a synthetic key event can carry.

/// What the recogniser has said so far. Two kinds of result arrive: a volatile one (the server's
/// partial) is its current guess for the audio since the last settled word, and each replaces the
/// one before; a final one is settled for good and the guess for that stretch is dropped. (The
/// server's partials cover the segment still open, whole rather than as a delta, and a final
/// settles a segment: `DictationServerSegments` sorts out the order they arrive in.)
public struct DictationTranscript: Equatable, Sendable {
    public private(set) var committed = ""
    public private(set) var volatile = ""

    public init() {}

    /// Takes one result. Empty text still counts: an empty final settles silence, an empty volatile
    /// clears the guess.
    public mutating func apply(text: String, isFinal: Bool) {
        let cleaned = DictationText.normalised(text)
        if isFinal {
            committed = DictationText.join(committed, cleaned)
            volatile = ""
        } else {
            volatile = cleaned
        }
    }

    /// Everything heard, the settled text followed by the current guess: what the pill shows, and
    /// what is typed when the dictation ends. After a clean finish the recogniser has settled its
    /// guess, so the two agree; after a forced one (it took too long) the guess is kept rather than
    /// lost.
    public var live: String { DictationText.join(committed, volatile) }

    public var isEmpty: Bool { committed.isEmpty && volatile.isEmpty }
}

public enum DictationText {
    /// Leading and trailing whitespace removed and every run of whitespace, line breaks included,
    /// folded to one space.
    public static func normalised(_ text: String) -> String {
        var out = ""
        var pendingSpace = false
        for character in text {
            if character.isWhitespace || character.isNewline {
                pendingSpace = !out.isEmpty
            } else {
                if pendingSpace { out.append(" ") }
                pendingSpace = false
                out.append(character)
            }
        }
        return out
    }

    /// The text as it is typed: line breaks folded to spaces, because a typed Return would send a
    /// chat message or run a command line. One leading space survives, since `continued` puts it
    /// there on purpose to separate this dictation from the one before.
    public static func forTyping(_ text: String) -> String { keepingLeadingSpace(of: text, normalised(text)) }

    /// The text as it is pasted: trimmed, inner line breaks kept (a paste can carry them safely).
    /// A leading plain space survives for the same reason as in `forTyping`.
    public static func forPasting(_ text: String) -> String {
        keepingLeadingSpace(of: text, text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// `trimmed` with the single space `continued` leads with put back; `original` is the text
    /// before trimming. Only exactly one space counts, so stray padding is still trimmed, and text
    /// that is all whitespace stays empty.
    private static func keepingLeadingSpace(of original: String, _ trimmed: String) -> String {
        var characters = original.makeIterator()
        guard characters.next() == " ", let second = characters.next(), !second.isWhitespace,
              !trimmed.isEmpty else { return trimmed }
        return " " + trimmed
    }

    // MARK: Joining

    /// `head` and `tail` as one run of text. Both are normalised. A space goes between them unless
    /// the tail starts with punctuation that closes a phrase, the head ends with an opening bracket,
    /// or the join falls between two characters of a script written without spaces (Chinese,
    /// Japanese, Thai). A tail that starts a sentence is capitalised after a sentence end.
    public static func join(_ head: String, _ tail: String) -> String {
        let head = normalised(head), tail = normalised(tail)
        if head.isEmpty { return tail }
        if tail.isEmpty { return head }
        return head + separator(after: head.last!, before: tail.first!) + capitalised(tail, after: head.last!)
    }

    /// The text of a dictation that follows an earlier insertion: a leading space and a capital when
    /// they continue the same line, otherwise the text as it is. Only the previous insertion's last
    /// character is remembered, never its words.
    public static func continued(_ text: String, after previous: DictationInsertion?, target: Int32, now: Date) -> String {
        let text = normalised(text)
        guard let previous, !text.isEmpty, previous.target == target,
              now.timeIntervalSince(previous.date) >= 0,
              now.timeIntervalSince(previous.date) <= DictationLimits.continuationWindow else { return text }
        return separator(after: previous.lastCharacter, before: text.first!)
            + capitalised(text, after: previous.lastCharacter)
    }

    static func separator(after last: Character, before first: Character) -> String {
        if last.isWhitespace || first.isWhitespace { return "" }
        if closesPhrase.contains(first) || opensPhrase.contains(last) { return "" }
        if isUnspaced(last) || isUnspaced(first) { return "" }
        return " "
    }

    private static func capitalised(_ text: String, after last: Character) -> String {
        guard sentenceEnds.contains(last), let first = text.first, first.isLowercase else { return text }
        return first.uppercased() + text.dropFirst()
    }

    private static let closesPhrase: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]", "}", "…", "%",
                                                        "\u{201D}", "\u{2019}", "»"]
    private static let opensPhrase: Set<Character> = ["(", "[", "{", "\u{201C}", "\u{2018}", "«", "/"]
    private static let sentenceEnds: Set<Character> = [".", "!", "?", "。", "！", "？"]

    /// Han, kana, Thai and the CJK and full-width punctuation blocks: written without a space
    /// between words, so a join between them takes none. Hangul is not here: Korean uses spaces.
    private static func isUnspaced(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x3000...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x0E00...0x0E7F:
            return true
        default:
            return false
        }
    }

    /// The last `maxCharacters` of `text`, cut at a word boundary and led by an ellipsis when
    /// something was dropped: the pill's live transcript keeps the newest words in view.
    public static func tail(_ text: String, maxCharacters: Int) -> String {
        guard maxCharacters > 0, text.count > maxCharacters else { return text }
        let start = text.index(text.endIndex, offsetBy: -maxCharacters)
        var kept = text[start...]
        // If the cut fell inside a word, drop that partial word (when a whole word remains).
        if !text[text.index(before: start)].isWhitespace, let space = kept.firstIndex(where: \.isWhitespace) {
            let rest = kept[kept.index(after: space)...]
            if !rest.isEmpty { kept = rest }
        }
        return "…" + kept.drop(while: \.isWhitespace)
    }

    // MARK: Chunking

    /// The most UTF-16 code units one synthetic key event carries (`keyboardSetUnicodeString`
    /// documents 20; longer strings are cut off by some apps).
    public static let maxUnitsPerKeyEvent = 20

    /// `text` in pieces of at most `maxUnits` UTF-16 units, cut between characters so an emoji, a
    /// combining sequence or a surrogate pair is never split. A single character longer than the
    /// limit (a long ZWJ sequence) is cut between its scalars as a last resort, since the alternative
    /// is dropping it. Joined, the pieces are exactly `text`.
    public static func chunks(of text: String, maxUnits: Int = maxUnitsPerKeyEvent) -> [String] {
        let limit = Swift.max(2, maxUnits)   // a scalar can be two units
        var pieces: [String] = []
        var current = ""
        var units = 0
        func flush() {
            if !current.isEmpty { pieces.append(current) }
            current = ""
            units = 0
        }
        for character in text {
            let size = character.utf16.count
            if size > limit {
                flush()
                for scalar in character.unicodeScalars {
                    let scalarSize = scalar.utf16.count
                    if units + scalarSize > limit { flush() }
                    current.unicodeScalars.append(scalar)
                    units += scalarSize
                }
                continue
            }
            if units + size > limit { flush() }
            current.append(character)
            units += size
        }
        flush()
        return pieces
    }
}

/// The last thing a dictation typed, kept only so the next one can carry on from it.
public struct DictationInsertion: Equatable, Sendable {
    public let lastCharacter: Character
    /// A process id: the app the text went to.
    public let target: Int32
    public let date: Date

    public init(lastCharacter: Character, target: Int32, date: Date) {
        self.lastCharacter = lastCharacter; self.target = target; self.date = date
    }

    /// Nil for empty text.
    public init?(inserted text: String, target: Int32, date: Date) {
        guard let last = text.last else { return nil }
        self.init(lastCharacter: last, target: target, date: date)
    }
}

public enum DictationLimits {
    /// A dictation ends by itself after this long, so a forgotten toggle doesn't leave the
    /// microphone open for the afternoon.
    public static let maxDuration: TimeInterval = 5 * 60
    /// A dictation into the same app within this long of the last one continues its line.
    public static let continuationWindow: TimeInterval = 30
    /// How long a stop waits for the recogniser to settle its last words before typing what it has.
    public static let settleTimeout: TimeInterval = 6
    /// How long an error stays in the pill.
    public static let errorDuration: TimeInterval = 3
}

/// The pill's place: bottom centre of the visible frame, above the Dock.
public enum DictationPillLayout {
    public static let bottomInset: CGFloat = 28

    public static func frame(size: CGSize, in visible: CGRect) -> CGRect {
        var x = visible.midX - size.width / 2
        x = Swift.min(Swift.max(visible.minX, x), Swift.max(visible.minX, visible.maxX - size.width))
        let y = Swift.max(visible.minY, visible.minY + bottomInset)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    /// The panel keeps its bottom edge and centre as its text grows or shrinks.
    public static func resized(_ old: CGRect, to size: CGSize) -> CGRect {
        CGRect(x: old.midX - size.width / 2, y: old.minY, width: size.width, height: size.height)
    }
}

/// Whether an input device's microphone controls say it is muted. The app layer reads the HAL mute
/// property of the default input (main element, else each channel) and hands the values here:
/// muted only when there is at least one control and every one says muted, so a device with no
/// mute control, or with one muted channel of two, is not reported as muted.
public enum DictationInputGate {
    public static func isMuted(controls: [Bool]) -> Bool {
        !controls.isEmpty && controls.allSatisfy { $0 }
    }
}
