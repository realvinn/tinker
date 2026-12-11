import CoreGraphics
import Foundation
import Testing
@testable import TinkerCore

// MARK: Transcript assembly

@Test func volatileResultsReplaceEachOther() {
    var transcript = DictationTranscript()
    transcript.apply(text: "Hello", isFinal: false)
    transcript.apply(text: "Hello there", isFinal: false)
    #expect(transcript.live == "Hello there")
    #expect(transcript.committed == "")
    #expect(transcript.volatile == "Hello there")
}

@Test func aFinalResultSettlesTheGuess() {
    var transcript = DictationTranscript()
    transcript.apply(text: "Hello there.", isFinal: false)
    transcript.apply(text: "Hello there.", isFinal: true)
    #expect(transcript.committed == "Hello there.")
    #expect(transcript.volatile == "")
    // The next guess starts after the settled sentence (a leading space, as some recognisers send, is folded away).
    transcript.apply(text: " this is", isFinal: false)
    #expect(transcript.live == "Hello there. This is")   // a sentence start is capitalised
    transcript.apply(text: " This is a test.", isFinal: true)
    #expect(transcript.live == "Hello there. This is a test.")
}

@Test func theRecognisersMeasuredSequenceAssemblesIntoOneSentence() {
    // Shape of a streaming recogniser's run, as first measured on macOS 27.2: volatile growing over
    // the whole range, a final for a prefix, then volatile for the rest and its final.
    var transcript = DictationTranscript()
    let results: [(String, Bool)] = [
        ("Hello", false), ("Hello there", false), ("Hello there.", false),
        ("Hello there.", true),
        (" this", false), (" this is a test", false),
        (" This is a test of the dictation feature.", true),
        (" I", false), (" I would like to buy 3 apples and 2 oranges.", false),
        (" I would like to buy 3 apples and 2 oranges.", true),
    ]
    for (text, isFinal) in results { transcript.apply(text: text, isFinal: isFinal) }
    #expect(transcript.live == "Hello there. This is a test of the dictation feature. I would like to buy 3 apples and 2 oranges.")
    #expect(transcript.volatile.isEmpty)
}

@Test func anEmptyFinalSettlesSilenceAndAnEmptyVolatileClearsTheGuess() {
    var transcript = DictationTranscript()
    transcript.apply(text: "Hello", isFinal: true)
    transcript.apply(text: "wor", isFinal: false)
    transcript.apply(text: "", isFinal: false)
    #expect(transcript.live == "Hello")
    transcript.apply(text: "wor", isFinal: false)
    transcript.apply(text: "  ", isFinal: true)
    #expect(transcript.live == "Hello")
    #expect(transcript.volatile.isEmpty)
    #expect(!transcript.isEmpty)
    #expect(DictationTranscript().isEmpty)
}

// MARK: Joining

@Test func normalisedFoldsWhitespaceAndLineBreaks() {
    #expect(DictationText.normalised("  hello \n\n  world\t") == "hello world")
    #expect(DictationText.normalised("") == "")
    #expect(DictationText.normalised(" \n ") == "")
    #expect(DictationText.forTyping("one\ntwo") == "one two")
    #expect(DictationText.forPasting("  one\ntwo \n") == "one\ntwo")
}

@Test func continuationKeepsItsLeadingSpaceWhenTypedOrPasted() {
    let now = Date()
    let previous = DictationInsertion(lastCharacter: ".", target: 42, date: now)
    let continued = DictationText.continued("next sentence", after: previous, target: 42, now: now)
    #expect(continued == " Next sentence")
    #expect(DictationText.forTyping(continued) == " Next sentence")
    #expect(DictationText.forPasting(continued) == " Next sentence")
    // Padding that is not a lone separator is still trimmed.
    #expect(DictationText.forTyping("  padded") == "padded")
    #expect(DictationText.forTyping(" ") == "")
}

@Test func joinPutsOneSpaceBetweenSegments() {
    #expect(DictationText.join("Hello", "world") == "Hello world")
    #expect(DictationText.join("Hello", "") == "Hello")
    #expect(DictationText.join("", " world ") == "world")
    #expect(DictationText.join("Hello ", " world") == "Hello world")
}

@Test func joinSkipsTheSpaceAroundPunctuation() {
    #expect(DictationText.join("Hello", ", world") == "Hello, world")
    #expect(DictationText.join("Really", "?") == "Really?")
    #expect(DictationText.join("(", "aside") == "(aside")
    #expect(DictationText.join("It rose 5", "%") == "It rose 5%")
    #expect(DictationText.join("path", "/usr") == "path /usr")
    #expect(DictationText.join("usr/", "bin") == "usr/bin")
}

@Test func joinCapitalisesAfterASentenceEndOnly() {
    #expect(DictationText.join("Hello there.", "this is it") == "Hello there. This is it")
    #expect(DictationText.join("Hello there?", "yes") == "Hello there? Yes")
    #expect(DictationText.join("Hello there,", "this is it") == "Hello there, this is it")
    #expect(DictationText.join("Hello there.", "42 apples") == "Hello there. 42 apples")
    #expect(DictationText.join("Done.", "Éclair") == "Done. Éclair")
    #expect(DictationText.join("Done.", "école") == "Done. École")
}

@Test func joinTakesNoSpaceBetweenCharactersOfUnspacedScripts() {
    #expect(DictationText.join("你好", "世界") == "你好世界")
    #expect(DictationText.join("こんにちは。", "元気ですか") == "こんにちは。元気ですか")
    #expect(DictationText.join("สวัสดี", "ครับ") == "สวัสดีครับ")
    // Latin next to Han: the Han side has no spaces, so none is added.
    #expect(DictationText.join("iPhone", "很好") == "iPhone很好")
    // Korean uses spaces.
    #expect(DictationText.join("안녕하세요", "반갑습니다") == "안녕하세요 반갑습니다")
}

// MARK: Continuing an earlier dictation

@Test func aDictationContinuesTheLineOfTheLastOneInTheSameApp() {
    let now = Date(timeIntervalSince1970: 1_000)
    let previous = DictationInsertion(lastCharacter: "d", target: 42, date: now.addingTimeInterval(-10))
    #expect(DictationText.continued("next bit", after: previous, target: 42, now: now) == " next bit")
}

@Test func aContinuationCapitalisesAfterASentenceEnd() {
    let now = Date(timeIntervalSince1970: 1_000)
    let previous = DictationInsertion(lastCharacter: ".", target: 42, date: now.addingTimeInterval(-5))
    #expect(DictationText.continued("and then", after: previous, target: 42, now: now) == " And then")
}

@Test func noContinuationAcrossAppsOrAfterTheWindowOrWithNothingBefore() {
    let now = Date(timeIntervalSince1970: 1_000)
    let previous = DictationInsertion(lastCharacter: "d", target: 42, date: now.addingTimeInterval(-10))
    #expect(DictationText.continued("next", after: previous, target: 43, now: now) == "next")
    let old = DictationInsertion(lastCharacter: "d", target: 42,
                                 date: now.addingTimeInterval(-DictationLimits.continuationWindow - 1))
    #expect(DictationText.continued("next", after: old, target: 42, now: now) == "next")
    #expect(DictationText.continued("next", after: nil, target: 42, now: now) == "next")
    // A clock that went backwards is not "recent".
    let future = DictationInsertion(lastCharacter: "d", target: 42, date: now.addingTimeInterval(60))
    #expect(DictationText.continued("next", after: future, target: 42, now: now) == "next")
}

@Test func noSpaceAfterAnOpenBracketOrBeforeClosingPunctuationInAContinuation() {
    let now = Date(timeIntervalSince1970: 1_000)
    let open = DictationInsertion(lastCharacter: "(", target: 1, date: now)
    #expect(DictationText.continued("aside", after: open, target: 1, now: now) == "aside")
    let word = DictationInsertion(lastCharacter: "d", target: 1, date: now)
    #expect(DictationText.continued(". Then", after: word, target: 1, now: now) == ". Then")
}

@Test func anInsertionRemembersOnlyTheLastCharacter() {
    let date = Date()
    let insertion = DictationInsertion(inserted: "Hello there.", target: 7, date: date)
    #expect(insertion == DictationInsertion(lastCharacter: ".", target: 7, date: date))
    #expect(DictationInsertion(inserted: "", target: 7, date: date) == nil)
}

// MARK: Tail

@Test func tailKeepsTheNewestWordsAndMarksTheCut() {
    #expect(DictationText.tail("short text", maxCharacters: 50) == "short text")
    let text = "one two three four five six seven"
    let tail = DictationText.tail(text, maxCharacters: 15)
    #expect(tail.hasPrefix("…"))
    #expect(tail.hasSuffix("seven"))
    // Never starts mid-word.
    #expect(tail == "…five six seven" || tail == "…six seven")
    #expect(DictationText.tail(text, maxCharacters: 0) == text)
}

@Test func tailOfOneLongWordKeepsTheWord() {
    let tail = DictationText.tail("supercalifragilisticexpialidocious", maxCharacters: 10)
    #expect(tail.hasPrefix("…"))
    #expect(tail.hasSuffix("docious"))
}

// MARK: Chunking

@Test func chunksJoinBackToTheText() {
    let text = "The quick brown fox jumps over the lazy dog, then naps for a while."
    let chunks = DictationText.chunks(of: text)
    #expect(chunks.joined() == text)
    #expect(chunks.allSatisfy { $0.utf16.count <= DictationText.maxUnitsPerKeyEvent })
    #expect(chunks.count == (text.utf16.count + 19) / 20)
}

@Test func chunksNeverSplitAnEmojiOrACombiningSequence() {
    let text = String(repeating: "a", count: 19) + "👍🏽" + String(repeating: "é", count: 5) + "e\u{0301}"
    let chunks = DictationText.chunks(of: text)
    #expect(chunks.joined() == text)
    #expect(chunks.allSatisfy { $0.utf16.count <= 20 })
    // The skin-toned thumb (4 units) didn't fit after 19 letters, so it starts the next chunk whole.
    #expect(chunks[0] == String(repeating: "a", count: 19))
    #expect(chunks[1].hasPrefix("👍🏽"))
}

@Test func chunksOfEmptyAndTinyText() {
    #expect(DictationText.chunks(of: "").isEmpty)
    #expect(DictationText.chunks(of: "a") == ["a"])
    #expect(DictationText.chunks(of: "abcd", maxUnits: 2) == ["ab", "cd"])
}

@Test func aCharacterLongerThanTheLimitIsCutBetweenItsScalarsRatherThanLost() {
    // A family emoji: 4 people joined by ZWJ, 11 UTF-16 units, one Character.
    let family = "👨‍👩‍👧‍👦"
    #expect(family.count == 1)
    let chunks = DictationText.chunks(of: "x" + family, maxUnits: 4)
    #expect(chunks.joined() == "x" + family)
    #expect(chunks.allSatisfy { $0.utf16.count <= 4 })
}

@Test func theLimitHasAFloorOfTwoUnitsSoASurrogatePairFits() {
    let chunks = DictationText.chunks(of: "😀😀", maxUnits: 0)
    #expect(chunks == ["😀", "😀"])
}

// MARK: Layout and gate

@Test func thePillSitsAtTheBottomCentreOfTheVisibleFrame() {
    let visible = CGRect(x: 0, y: 80, width: 1440, height: 800)
    let frame = DictationPillLayout.frame(size: CGSize(width: 380, height: 60), in: visible)
    #expect(frame.midX == 720)
    #expect(frame.minY == 80 + DictationPillLayout.bottomInset)
    #expect(frame.size == CGSize(width: 380, height: 60))
}

@Test func thePillStaysInsideANarrowFrameAndKeepsItsBottomWhenItGrows() {
    let narrow = CGRect(x: 100, y: 0, width: 300, height: 400)
    let frame = DictationPillLayout.frame(size: CGSize(width: 380, height: 60), in: narrow)
    #expect(frame.minX == 100)
    let old = CGRect(x: 500, y: 40, width: 380, height: 60)
    let grown = DictationPillLayout.resized(old, to: CGSize(width: 380, height: 100))
    #expect(grown.minY == 40)
    #expect(grown.midX == old.midX)
    #expect(grown.height == 100)
}

@Test func aMicrophoneIsMutedOnlyWhenEveryControlSaysSo() {
    #expect(DictationInputGate.isMuted(controls: [true]))
    #expect(DictationInputGate.isMuted(controls: [true, true, true]))
    #expect(!DictationInputGate.isMuted(controls: [true, false]))
    #expect(!DictationInputGate.isMuted(controls: [false]))
    #expect(!DictationInputGate.isMuted(controls: []))   // no mute control: not reported as muted
}

// MARK: Settings

@Test func settingsDefaultToTypingAndNoServer() {
    let store = InMemoryStore()
    let loaded = DictationSettingsStore(store: store).load()
    #expect(!loaded.pasteInstead)
    #expect(loaded.serverAddress.isEmpty)
    #expect(loaded == DictationSettings())
}

@Test func settingsRoundTripUnderTheToysKeys() {
    let store = InMemoryStore()
    let settings = DictationSettingsStore(store: store)
    settings.save(DictationSettings(pasteInstead: true, serverAddress: "wss://server.example/stream"))
    #expect(store.bools["dictation.pasteInstead"] == true)
    #expect(store.strings["dictation.serverAddress"] == "wss://server.example/stream")
    #expect(settings.load() == DictationSettings(pasteInstead: true, serverAddress: "wss://server.example/stream"))
    // An emptied address removes the saved one rather than saving an empty string.
    settings.save(DictationSettings(pasteInstead: true, serverAddress: ""))
    #expect(store.strings["dictation.serverAddress"] == nil)
    #expect(settings.load() == DictationSettings(pasteInstead: true))
}

/// Earlier versions saved a language and an engine choice for the recognition that ran on this Mac.
/// Those keys are never read, and never removed either: whatever is left in the defaults stays put.
@Test func theKeysOfTheRemovedOnDeviceChoicesAreNeitherReadNorTouched() {
    let store = InMemoryStore()
    store.strings["dictation.language"] = "fr-FR"
    store.strings["dictation.engine"] = "on-device"
    let settings = DictationSettingsStore(store: store)
    #expect(settings.load() == DictationSettings())
    settings.save(DictationSettings(pasteInstead: true, serverAddress: "wss://server.example/stream"))
    #expect(store.strings["dictation.language"] == "fr-FR")
    #expect(store.strings["dictation.engine"] == "on-device")
    #expect(settings.load() == DictationSettings(pasteInstead: true, serverAddress: "wss://server.example/stream"))
}

@Test func recommendedShortcutsAreBothDeclaredAndDistinctAndUsableAsGlobalHotkeys() {
    let presets = DictationShortcuts.recommended
    #expect(presets.map(\.shortcutId) == ["toggle", "hold"])
    #expect(Set(presets.map(\.key)).count == 2)
    #expect(presets.allSatisfy { $0.key.isUsableAsGlobalHotkey })
    #expect(presets[0].key.displayString == "⌃⌥⌘D")
    #expect(presets[1].key.displayString == "⌃⌥⌘Space")
}

@MainActor @Test func theRecommendedKeysBindThroughTheManagerAndReportAConflict() {
    let manager = ToyManager(store: InMemoryStore())
    manager.register(SpyDictation.self) { SpyDictation() }
    let toggle = ShortcutRef(toyId: "dictation", shortcutId: DictationShortcuts.toggle)
    let hold = ShortcutRef(toyId: "dictation", shortcutId: DictationShortcuts.hold)
    #expect(manager.binding(for: toggle) == nil)   // unbound by default: a new toy claims no key
    #expect(manager.binding(for: hold) == nil)
    for preset in DictationShortcuts.recommended {
        #expect(manager.setBinding(preset.key, for: ShortcutRef(toyId: "dictation", shortcutId: preset.shortcutId)) == nil)
    }
    #expect(manager.binding(for: toggle) == DictationShortcuts.recommended[0].key)
    #expect(manager.binding(for: hold) == DictationShortcuts.recommended[1].key)
    // The same key for the other shortcut is refused, naming who has it.
    let key = DictationShortcuts.recommended[0].key
    #expect(manager.setBinding(key, for: hold) == .taken(key, by: toggle))
    #expect(manager.binding(for: hold) == DictationShortcuts.recommended[1].key)   // unchanged
}

@MainActor @Test func releasesReachTheToyThatIsOn() {
    let manager = ToyManager(store: InMemoryStore())
    manager.register(SpyDictation.self) { SpyDictation() }
    manager.bootstrap(firstRun: ToyPreset(name: "", enabledIDs: ["dictation"]))
    let router = HotkeyRouter(manager: manager)
    router.route(globalId: "dictation/hold")
    router.routeRelease(globalId: "dictation/hold")
    router.routeRelease(globalId: "nobody/hold")
    router.routeRelease(globalId: "garbage")
    let toy = manager.toy(SpyDictation.self)
    #expect(toy?.handledShortcuts == ["hold"])
    #expect(toy?.handledReleases == ["hold"])
}

@MainActor @Test func aToyThatIsOffHearsNoRelease() {
    let manager = ToyManager(store: InMemoryStore())
    let toy = SpyDictation()
    manager.register(SpyDictation.self) { toy }
    manager.bootstrap()
    HotkeyRouter(manager: manager).routeRelease(globalId: "dictation/hold")
    #expect(toy.handledReleases.isEmpty)
}

/// The two Dictation shortcuts, both unbound, as the toy declares them.
final class SpyDictation: SpyToy {
    override class var descriptor: ToyDescriptor {
        .spy("dictation", shortcuts: [ToyShortcutSpec(id: "toggle", title: "Start/stop dictating"),
                                      ToyShortcutSpec(id: "hold", title: "Hold to dictate")])
    }
}
