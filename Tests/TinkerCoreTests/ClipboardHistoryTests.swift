import Foundation
import Testing
@testable import TinkerCore

// Clipboard History's pure logic: the list (insert, de-duplicate, pin, trim, search), the capture
// decision (privacy types, ignore list, caps), change tracking, access states, the picker's keys
// and placement, settings persistence and the files on disk (modes included). No pasteboard.

private let t0 = Date(timeIntervalSince1970: 1_700_000_000)
private func at(_ seconds: Double) -> Date { t0.addingTimeInterval(seconds) }

private func text(_ s: String, _ seconds: Double = 0, rtf: String? = nil, app: String? = nil) -> ClipboardItem {
    .text(s, rtfFile: rtf, at: at(seconds), bundleID: app?.lowercased(), app: app)
}

private func picture(_ digest: String, _ seconds: Double = 0) -> ClipboardItem {
    .image(ClipboardImage(file: "\(digest).png", thumbnail: "\(digest).thumb.png", width: 1200, height: 800,
                          byteCount: 2_500_000, digest: digest), at: at(seconds))
}

private func texts(_ items: [ClipboardItem]) -> [String] { items.map { $0.text ?? $0.title() } }

// MARK: Insert and de-duplicate

@Test func insertPutsTheNewestFirst() {
    var history = ClipboardHistory()
    history.insert(text("one", 1))
    history.insert(text("two", 2))
    #expect(texts(history.items) == ["two", "one"])
}

@Test func recopyingMovesTheItemUpInsteadOfAddingIt() {
    var history = ClipboardHistory()
    let first = history.insert(text("one", 1))
    history.insert(text("two", 2))
    let again = history.insert(text("one", 3))
    #expect(texts(history.items) == ["one", "two"])
    #expect(again.wasDuplicate)
    #expect(again.id == first.id)
    #expect(history.items[0].copiedAt == at(3))
}

@Test func aDuplicateKeepsItsPinAndTakesTheNewSource() {
    var history = ClipboardHistory()
    let id = history.insert(text("one", 1, app: "Notes")).id
    history.togglePin(id: id)
    history.insert(text("one", 2, app: "Safari"))
    #expect(history.items[0].pinned)
    #expect(history.items[0].sourceName == "Safari")
}

@Test func textThatDiffersByWhitespaceIsAnotherItem() {
    var history = ClipboardHistory()
    history.insert(text("one"))
    history.insert(text("one "))
    #expect(history.count == 2)
}

@Test func aTextAndAFileWithTheSamePathStayApart() {
    var history = ClipboardHistory()
    history.insert(text("/tmp/a.txt", 1))
    history.insert(.files(["/tmp/a.txt"], at: at(2)))
    #expect(history.count == 2)
}

@Test func sameContentAgreesWithIdentityWithoutBuildingIt() {
    // A picture without a digest compares by id, as `identity` does.
    let noDigestA = ClipboardItem(kind: .image, image: nil, copiedAt: at(0))
    let noDigestB = ClipboardItem(kind: .image, image: nil, copiedAt: at(0))
    let items: [ClipboardItem] = [
        text("a"), text("a", 5, app: "Notes"), text("b"), text(""), text("/tmp/a.txt"),
        .files(["/tmp/a.txt"], at: at(0)), .files(["/tmp/a.txt", "/tmp/b.txt"], at: at(0)),
        .files(["/tmp/b.txt", "/tmp/a.txt"], at: at(0)),
        picture("abc"), picture("abc", 3), picture("def"), noDigestA, noDigestB,
        text("e\u{301}"), text("\u{e9}"),   // canonically equivalent: the same text to String ==
    ]
    for first in items {
        for second in items {
            #expect(first.isSameContent(as: second) == (first.identity == second.identity))
        }
    }
    #expect(noDigestA.isSameContent(as: noDigestA))
    #expect(!noDigestA.isSameContent(as: noDigestB))
}

@Test func theSamePictureIsOneItemAndItsNewFilesAreDiscarded() {
    var history = ClipboardHistory()
    history.insert(picture("abc", 1))
    var again = picture("abc", 2)
    again.image?.file = "second.png"
    again.image?.thumbnail = "second.thumb.png"
    let result = history.insert(again)
    #expect(history.count == 1)
    #expect(result.wasDuplicate)
    #expect(Set(result.discardedFiles) == ["second.png", "second.thumb.png"])
    #expect(history.items[0].image?.file == "abc.png")
}

@Test func theSameFilesInAnotherOrderAreAnotherItem() {
    var history = ClipboardHistory()
    history.insert(.files(["/a", "/b"], at: at(1)))
    history.insert(.files(["/b", "/a"], at: at(2)))
    #expect(history.count == 2)
}

@Test func aRecopyReplacesTheRichFormAndDiscardsTheOldOne() {
    var history = ClipboardHistory()
    history.insert(text("styled", 1, rtf: "old.rtf"))
    let result = history.insert(text("styled", 2, rtf: "new.rtf"))
    #expect(history.items[0].rtfFile == "new.rtf")
    #expect(result.discardedFiles == ["old.rtf"])
}

@Test func aPlainRecopyDropsAStaleRichForm() {
    var history = ClipboardHistory()
    history.insert(text("styled", 1, rtf: "old.rtf"))
    let result = history.insert(text("styled", 2))
    #expect(history.items[0].rtfFile == nil)
    #expect(result.discardedFiles == ["old.rtf"])
}

// MARK: Trim and limit

@Test func theLimitDropsTheOldestUnpinnedItem() {
    var history = ClipboardHistory(limit: 10)
    for i in 1...11 { history.insert(text("t\(i)", Double(i))) }
    #expect(history.count == 10)
    #expect(history.items.first?.text == "t11")
    #expect(history.items.last?.text == "t2")
}

@Test func trimmingReturnsTheEvictedItemsBlobFiles() {
    var history = ClipboardHistory(limit: 10)
    history.insert(picture("old", 0))
    var discarded: [String] = []
    for i in 1...10 { discarded += history.insert(text("t\(i)", Double(i))).discardedFiles }
    #expect(Set(discarded) == ["old.png", "old.thumb.png"])
}

// MARK: The byte budget

private func big(_ label: String, _ bytes: Int, _ seconds: Double, pinned: Bool = false) -> ClipboardItem {
    var item = text(label + String(repeating: "x", count: bytes - label.utf8.count), seconds)
    item.pinned = pinned
    return item
}

@Test func theByteBudgetDropsTheOldestUnpinnedItemsFirst() {
    var history = ClipboardHistory(byteBudget: 300)
    history.insert(big("a", 100, 1))
    history.insert(big("b", 100, 2))
    history.insert(big("c", 100, 3))
    #expect(history.count == 3)
    history.insert(big("d", 100, 4))
    #expect(history.items.map { String($0.text?.first ?? "?") } == ["d", "c", "b"])
}

@Test func theByteBudgetNeverDropsAPinnedItem() {
    var history = ClipboardHistory(byteBudget: 250)
    history.insert(big("a", 100, 1, pinned: true))
    history.insert(big("b", 100, 2))
    history.insert(big("c", 100, 3))
    // 300 bytes held, 250 allowed: the oldest unpinned one goes, the older pinned one stays.
    #expect(history.items.map { String($0.text?.first ?? "?") } == ["c", "a"])
}

@Test func anOversizeNewestItemStaysAloneAndTakesTheOthersWithIt() {
    var history = ClipboardHistory(byteBudget: 300)
    history.insert(big("a", 100, 1))
    history.insert(big("b", 100, 2))
    history.insert(big("c", 1000, 3))
    #expect(history.items.map { String($0.text?.first ?? "?") } == ["c"])
    // And a pinned oversize item is not dropped by a later copy.
    var kept = ClipboardHistory(byteBudget: 300)
    kept.insert(big("p", 1000, 1, pinned: true))
    kept.insert(big("q", 100, 2))
    #expect(kept.items.map { String($0.text?.first ?? "?") } == ["q", "p"])
}

@Test func theByteBudgetReturnsTheDroppedItemsBlobFiles() {
    var history = ClipboardHistory(byteBudget: 150)
    history.insert(big("a", 100, 1, pinned: false))
    var rich = big("b", 100, 2)
    rich.rtfFile = "b.rtf"
    let first = history.insert(rich)
    #expect(first.discardedFiles.isEmpty)
    var older = ClipboardHistory(byteBudget: 150)
    var oldRich = big("a", 100, 1)
    oldRich.rtfFile = "a.rtf"
    older.insert(oldRich)
    let result = older.insert(big("b", 100, 2))
    #expect(result.discardedFiles == ["a.rtf"])
}

@Test func filePathsCountTowardsTheBudgetAndPicturesDoNot() {
    var history = ClipboardHistory(byteBudget: 40)
    history.insert(picture("a", 1))
    history.insert(picture("b", 2))
    history.insert(.files([String(repeating: "p", count: 30)], at: at(3)))
    #expect(history.count == 3)
    history.insert(.files([String(repeating: "q", count: 30)], at: at(4)))
    // The older paths went; the two pictures stayed, since dropping them frees nothing.
    #expect(history.count == 3)
    #expect(history.items.first?.paths.first?.first == "q")
    #expect(history.items.suffix(2).allSatisfy { $0.kind == .image })
}

@Test func pinnedItemsSurviveTrimmingAndDontCountAgainstTheLimit() {
    var history = ClipboardHistory(limit: 10)
    let pinned = history.insert(text("keep me", 0)).id
    history.togglePin(id: pinned)
    for i in 1...25 { history.insert(text("t\(i)", Double(i))) }
    #expect(history.items.contains { $0.text == "keep me" })
    #expect(history.items.filter { !$0.pinned }.count == 10)
    #expect(history.count == 11)
}

@Test func loweringTheLimitTrimsAtOnce() {
    var history = ClipboardHistory(limit: 50)
    for i in 1...30 { history.insert(text("t\(i)", Double(i))) }
    history.setLimit(10)
    #expect(history.count == 10)
    #expect(history.items.first?.text == "t30")
}

@Test func theLimitIsClampedToItsRange() {
    #expect(ClipboardHistory(limit: 0).limit == ClipboardHistory.limitRange.lowerBound)
    #expect(ClipboardHistory(limit: 100_000).limit == ClipboardHistory.limitRange.upperBound)
    #expect(ClipboardHistory().limit == 100)
}

@Test func unpinningCanTrimBackToTheLimit() {
    var history = ClipboardHistory(limit: 10)
    let id = history.insert(text("pinned", 0)).id
    history.togglePin(id: id)
    for i in 1...10 { history.insert(text("t\(i)", Double(i))) }
    #expect(history.count == 11)
    history.togglePin(id: id)   // the oldest, and now unpinned: over the limit by one
    #expect(history.count == 10)
    #expect(!history.items.contains { $0.text == "pinned" })
}

// MARK: Pin, remove, clear

@Test func togglePinReportsTheNewState() {
    var history = ClipboardHistory()
    let id = history.insert(text("a")).id
    let on = history.togglePin(id: id)?.pinned
    let off = history.togglePin(id: id)?.pinned
    let unknown = history.togglePin(id: UUID())
    #expect(on == true)
    #expect(off == false)
    #expect(unknown == nil)
}

@Test func orderedFloatsPinnedItemsAboveTheRest() {
    var history = ClipboardHistory()
    let a = history.insert(text("a", 1)).id
    history.insert(text("b", 2))
    history.insert(text("c", 3))
    history.togglePin(id: a)
    #expect(texts(history.ordered) == ["a", "c", "b"])
    // The menu's recency list ignores pins.
    #expect(texts(history.recent(2)) == ["c", "b"])
}

@Test func removeDeletesOneItemAndReturnsItsFiles() {
    var history = ClipboardHistory()
    let id = history.insert(picture("p", 1)).id
    history.insert(text("t", 2))
    let removed = history.remove(id: id)
    #expect(Set(removed ?? []) == ["p.png", "p.thumb.png"])
    #expect(history.count == 1)
    let again = history.remove(id: id)
    #expect(again == nil)
}

@Test func removeAllTakesPinnedItemsToo() {
    var history = ClipboardHistory()
    let id = history.insert(text("a")).id
    history.togglePin(id: id)
    history.insert(picture("p"))
    let files = history.removeAll()
    #expect(history.isEmpty)
    #expect(Set(files) == ["p.png", "p.thumb.png"])
}

@Test func removeUnpinnedKeepsThePinned() {
    var history = ClipboardHistory()
    let id = history.insert(text("a", 1)).id
    history.insert(text("b", 2))
    history.togglePin(id: id)
    history.removeUnpinned()
    #expect(texts(history.items) == ["a"])
}

@Test func touchMovesAnItemToTheTopWithTheNewDate() {
    var history = ClipboardHistory()
    let a = history.insert(text("a", 1)).id
    history.insert(text("b", 2))
    let moved = history.touch(id: a, at: at(9))
    #expect(moved)
    #expect(texts(history.items) == ["a", "b"])
    #expect(history.items[0].copiedAt == at(9))
    let missing = history.touch(id: UUID(), at: at(10))
    #expect(!missing)
}

// MARK: Search

@Test func searchMatchesEveryWordInAnyOrderIgnoringCaseAndAccents() {
    var history = ClipboardHistory()
    history.insert(text("Café Menu for Friday", 1))
    history.insert(text("Friday standup notes", 2))
    history.insert(text("something else", 3))
    #expect(texts(history.search("friday")).count == 2)
    #expect(texts(history.search("CAFE friday")) == ["Café Menu for Friday"])
    #expect(history.search("friday zebra").isEmpty)
}

// MARK: The picker's search index

private func searchHistory() -> ClipboardHistory {
    var history = ClipboardHistory()
    history.insert(text("Résumé draft for the café", 1, app: "Pages"))
    history.insert(text("grocery list: ÉCLAIRS, milk", 2, app: "Notes"))
    history.insert(text("e\u{301}tude in decomposed form", 3))
    history.insert(.files(["/Users/me/Documents/Taxes 2025.pdf"], at: at(4), app: "Finder"))
    history.insert(picture("abc", 5))
    history.insert(text("naïve Bayes and a haystack of ünïcode", 6, app: "Safari"))
    history.insert(text("", 7))
    let pinned = history.insert(text("pinned: password hint", 0)).id
    history.togglePin(id: pinned)
    return history
}

@Test func theSearchIndexAnswersLikeHistorySearch() {
    let history = searchHistory()
    let index = ClipboardSearchIndex()
    let queries = ["", "  ", "resume", "RÉSUMÉ cafe", "eclairs milk", "etude", "\u{e9}tude", "taxes pdf",
                   "image 1200x800", "finder", "safari naive", "uni", "pinned", "zzz", "milk zzz", "the"]
    for query in queries {
        #expect(index.search(query, in: history).map(\.id) == history.search(query).map(\.id), "query \(query)")
    }
    // Asked again, from the cache: the same.
    for query in queries {
        #expect(index.search(query, in: history).map(\.id) == history.search(query).map(\.id), "again \(query)")
    }
}

@Test func theSearchIndexFollowsTheHistoryItIsAskedAbout() {
    var history = searchHistory()
    let index = ClipboardSearchIndex()
    #expect(index.search("pages", in: history).count == 1)
    // The same text copied again from another app: the new source is searchable, the old is not.
    history.insert(text("Résumé draft for the café", 10, app: "Mail"))
    #expect(index.search("pages", in: history).isEmpty)
    #expect(index.search("mail", in: history).count == 1)
    // A removed item is gone from the results; a pin moves its row.
    let milk = history.search("milk")[0]
    history.remove(id: milk.id)
    #expect(index.search("milk", in: history).isEmpty)
    let draft = index.search("draft", in: history)[0]
    #expect(history.togglePin(id: draft.id)?.pinned == true)
    #expect(index.search("", in: history).first?.id == history.ordered.first?.id)
    #expect(index.search("draft", in: history).first?.pinned == true)
    index.reset()
    #expect(index.search("draft", in: history).count == 1)
}

@Test func aBlankSearchReturnsEverythingInPickerOrder() {
    var history = ClipboardHistory()
    history.insert(text("a", 1))
    history.insert(text("b", 2))
    #expect(texts(history.search("   ")) == ["b", "a"])
}

@Test func searchLooksInFileNamesImageSizesAndSourceApps() {
    var history = ClipboardHistory()
    history.insert(.files(["/Users/me/Documents/Report Q3.pdf"], at: at(1)))
    history.insert(picture("p", 2))
    history.insert(text("plain", 3, app: "Xcode"))
    #expect(history.search("report").count == 1)
    #expect(history.search("1200x800").count == 1)
    #expect(history.search("image").count == 1)
    #expect(history.search("xcode").count == 1)
}

// MARK: Titles

@Test func aTitleIsOneTruncatedLine() {
    let item = text("  first line\n\n   second\tline  ")
    #expect(item.title() == "first line second line")
    let long = text(String(repeating: "abcdefghij", count: 10))
    #expect(long.title(limit: 20).count == 20)
    #expect(long.title(limit: 20).hasSuffix("…"))
}

@Test func filesAndImagesAreLabelledInTheMenu() {
    #expect(ClipboardItem.files(["/a/b/report.pdf"], at: t0).menuTitle() == "File: report.pdf")
    #expect(ClipboardItem.files(["/a/x.txt", "/a/y.txt", "/a/z.txt"], at: t0).menuTitle() == "3 files: x.txt and 2 more")
    #expect(picture("p").menuTitle() == "Image 1200 × 800")
}

@Test func plainTextIsTheTextTheFilePathsOrNothing() {
    #expect(text("hi").plainText == "hi")
    #expect(ClipboardItem.files(["/a", "/b"], at: t0).plainText == "/a\n/b")
    #expect(picture("p").plainText == nil)
}

@Test func detailDescribesEachKind() {
    #expect(text("hello").detail == "5 characters")
    #expect(text("h").detail == "1 character")
    #expect(picture("p").detail == "1200 × 800, 2.4 MB")
    #expect(ClipboardItem.files(["/a", "/b"], at: t0).detail == "2 files")
}

// MARK: Persistence format

@Test func theCodecRoundTripsEveryKind() throws {
    var items = [text("hello", 1, rtf: "x.rtf", app: "Notes"), .files(["/a", "/b"], at: at(2)), picture("p", 3)]
    items[0].pinned = true
    let data = try #require(ClipboardHistoryCodec.encode(items))
    #expect(ClipboardHistoryCodec.decode(data) == items)
}

@Test func theCodecDropsOnlyTheUnreadableItem() throws {
    let good = try #require(ClipboardHistoryCodec.encode([text("keep", 1)]))
    var json = try #require(JSONSerialization.jsonObject(with: good) as? [String: Any])
    var items = try #require(json["items"] as? [[String: Any]])
    items.append(["kind": "hologram"])   // an unknown kind from a later version
    json["items"] = items
    let data = try JSONSerialization.data(withJSONObject: json)
    let decoded = try #require(ClipboardHistoryCodec.decode(data))
    #expect(texts(decoded) == ["keep"])
}

@Test func theCodecRefusesGarbageAndANewerVersion() throws {
    #expect(ClipboardHistoryCodec.decode(Data("not json".utf8)) == nil)
    let future = #"{"version": 99, "items": []}"#
    #expect(ClipboardHistoryCodec.decode(Data(future.utf8)) == nil)
}

// MARK: Capture decision

private let plainRules = ClipboardCapture.Rules()

@Test func privacyMarkersSkipTheCopy() {
    for (type, skip) in [(ClipboardPrivacy.concealedType, ClipboardCapture.Skip.concealed),
                         (ClipboardPrivacy.transientType, .transient),
                         (ClipboardPrivacy.autoGeneratedType, .autoGenerated)] {
        let plan = ClipboardCapture.plan(types: ["public.utf8-plain-text", type], sourceBundleID: nil, rules: plainRules)
        #expect(plan == .skip(skip))
    }
}

@Test func anIgnoredSourceAppSkipsTheCopyWhateverTheCase() {
    let rules = ClipboardCapture.Rules(ignoredApps: ["com.1password.1password"])
    #expect(ClipboardCapture.plan(types: ["public.utf8-plain-text"], sourceBundleID: "com.1Password.1password", rules: rules)
            == .skip(.ignoredApp("com.1password.1password")))
    #expect(ClipboardCapture.plan(types: ["public.utf8-plain-text"], sourceBundleID: "com.apple.Notes", rules: rules)
            == .text(wantsRich: false))
}

@Test func filesBeatTextAndTextBeatsAnImage() {
    #expect(ClipboardCapture.plan(types: ["public.utf8-plain-text", "public.file-url"], sourceBundleID: nil, rules: plainRules) == .files)
    #expect(ClipboardCapture.plan(types: ["public.png", "public.utf8-plain-text", "public.rtf"], sourceBundleID: nil, rules: plainRules)
            == .text(wantsRich: true))
    #expect(ClipboardCapture.plan(types: ["public.tiff", "public.png"], sourceBundleID: nil, rules: plainRules) == .image(type: "public.png"))
    #expect(ClipboardCapture.plan(types: ["public.tiff"], sourceBundleID: nil, rules: plainRules) == .image(type: "public.tiff"))
}

@Test func switchedOffKindsAreSkippedNotRecordedAsText() {
    let rules = ClipboardCapture.Rules(rememberImages: false, rememberFiles: false)
    // A Finder copy also offers the file's name as text; with files off it must not leak in that way.
    #expect(ClipboardCapture.plan(types: ["public.file-url", "public.utf8-plain-text"], sourceBundleID: nil, rules: rules) == .skip(.filesOff))
    #expect(ClipboardCapture.plan(types: ["public.png"], sourceBundleID: nil, rules: rules) == .skip(.imagesOff))
}

@Test func anUnknownTypeIsUnsupported() {
    #expect(ClipboardCapture.plan(types: ["com.example.custom"], sourceBundleID: nil, rules: plainRules) == .skip(.unsupported))
    #expect(ClipboardCapture.plan(types: [], sourceBundleID: nil, rules: plainRules) == .skip(.unsupported))
}

@Test func blankAndHugeTextIsNotRecorded() {
    #expect(ClipboardCapture.acceptableText("  \n\t ") == nil)
    #expect(ClipboardCapture.acceptableText(nil) == nil)
    #expect(ClipboardCapture.acceptableText(String(repeating: "x", count: ClipboardCapture.maxTextBytes + 1)) == nil)
    #expect(ClipboardCapture.acceptableText(" hi ") == " hi ")
}

// MARK: Change tracking and polling

@Test func theTrackerSeesAChangeOnceAndOwnWritesNotAtAll() {
    var tracker = ClipboardChangeTracker(current: 5)
    let seen5 = tracker.observe(5)
    #expect(!seen5)
    let seen6 = tracker.observe(6)
    #expect(seen6)
    let seenAgain = tracker.observe(6)
    #expect(!seenAgain)
    // Tinker writes: the count goes 6 → 7, and that bump is swallowed.
    tracker.noteOwnWrite(changeCount: 7)
    let seen7 = tracker.observe(7)
    #expect(!seen7)
    // The next real copy is seen.
    let seen8 = tracker.observe(8)
    #expect(seen8)
}

/// What the toy does around a paste that borrows the pasteboard (Paste as Plain Text, Dictation's
/// paste): one last look before the borrow, then the borrowed text and the restore are both
/// Tinker's own writes. The counts are what NSPasteboard would report.
@Test func aBorrowedPasteboardRecordsTheCopyBeforeItAndNeitherOfItsOwnWrites() {
    var tracker = ClipboardChangeTracker(current: 10)
    // The user copies (11) and pastes as plain text before the next one-second look.
    let copyJustBefore = tracker.observe(11)   // the look made just before the borrow
    #expect(copyJustBefore, "the copy made a moment ago is recorded, not lost under the borrow")
    // Tinker puts its text on the pasteboard (clear + write: 13) …
    tracker.noteOwnWrite(changeCount: 13)
    let borrowedTextSeen = tracker.observe(13)
    #expect(!borrowedTextSeen)
    // … and half a second later writes the original contents back (15). The restore carries no
    // transient mark, so only this keeps it from being recorded as a fresh copy.
    tracker.noteOwnWrite(changeCount: 15)
    let restoreSeen = tracker.observe(15)
    #expect(!restoreSeen)
    let nextRealCopy = tracker.observe(16)
    #expect(nextRealCopy)
}

@Test func theBorrowedTextItselfIsSkippedByItsTransientMark() {
    // What `TransientPaste` writes: plain text plus the nspasteboard.org transient mark. A look
    // that lands between the write and the notification still records nothing.
    let plan = ClipboardCapture.plan(types: ["public.utf8-plain-text", ClipboardPrivacy.transientType],
                                     sourceBundleID: "com.apple.Notes", rules: plainRules)
    #expect(plan == .skip(.transient))
}

@Test func resyncForgetsWhatChangedMeanwhile() {
    var tracker = ClipboardChangeTracker(current: 1)
    tracker.resync(40)
    let seen40 = tracker.observe(40)
    #expect(!seen40)
}

@Test func pollingStopsWhilePausedOrAbsent() {
    #expect(ClipboardPolling.shouldPoll(paused: false, userPresent: true))
    #expect(!ClipboardPolling.shouldPoll(paused: true, userPresent: true))
    #expect(!ClipboardPolling.shouldPoll(paused: false, userPresent: false))
    #expect(ClipboardPolling.tolerance >= ClipboardPolling.interval / 2)
}

// MARK: Pasteboard access

@Test func onlyAStandingAllowLetsTinkerRead() {
    #expect(ClipboardAccessState.resolve(behavior: 2, readsWithoutAsking: false) == .allowed)
    #expect(ClipboardAccessState.resolve(behavior: 1, readsWithoutAsking: false) == .ask)
    #expect(ClipboardAccessState.resolve(behavior: 3, readsWithoutAsking: true) == .denied)
    #expect(ClipboardAccessState.resolve(behavior: 0, readsWithoutAsking: false) == .notAsked)
    #expect(ClipboardAccessState.resolve(behavior: 0, readsWithoutAsking: true) == .allowed)
    #expect(!ClipboardAccessState.ask.canRead)
    #expect(!ClipboardAccessState.notAsked.canRead)
}

@Test func theProbeFindsOutWhetherMacOSAsks() {
    // Still "default" after a read: no alert was shown. Moved to "ask" (1): one was.
    #expect(ClipboardAccessState.readsWithoutAsking(afterProbeBehavior: 0))
    #expect(!ClipboardAccessState.readsWithoutAsking(afterProbeBehavior: 1))
}

@Test func everyBlockedStateExplainsWhereToFixIt() {
    #expect(ClipboardAccessState.allowed.explanation == nil)
    for state in [ClipboardAccessState.notAsked, .ask, .denied] {
        #expect(state.explanation?.contains("Paste from Other Apps") == true)
    }
}

// MARK: Picker keys

private func key(_ code: UInt16, _ mods: KeyCombo.Modifiers = []) -> ClipboardPickerCommand? {
    ClipboardPickerKeys.command(keyCode: code, modifiers: mods)
}

@Test func arrowsReturnAndEscapeDriveThePicker() {
    #expect(key(126) == .moveUp)
    #expect(key(125) == .moveDown)
    #expect(key(36) == .paste)
    #expect(key(76) == .paste)
    #expect(key(36, [.option]) == .pastePlain)
    #expect(key(53) == .close)
    #expect(key(35, [.control]) == .moveUp)
    #expect(key(45, [.control]) == .moveDown)
}

@Test func commandNumbersQuickPasteTheFirstNine() {
    let codes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
    for (index, code) in codes.enumerated() { #expect(key(code, [.command]) == .quickPaste(index)) }
    #expect(key(29, [.command]) == nil)   // 0 isn't a row
    #expect(key(18) == nil)               // a bare 1 is typing
}

@Test func pinAndDeleteAreCommandKeys() {
    #expect(key(35, [.command]) == .togglePin)
    #expect(key(51, [.command]) == .delete)
    #expect(key(51) == nil)               // a bare Delete edits the search text
}

@Test func otherKeysAndModifiersBelongToTheSearchField() {
    #expect(key(0) == nil)                // A
    #expect(key(126, [.command]) == nil)  // ⌘↑ is the field's
    #expect(key(53, [.command]) == nil)
    #expect(key(36, [.command, .option]) == nil)
}

@Test func theSelectionStopsAtTheEnds() {
    #expect(ClipboardPickerKeys.moved(nil, by: 1, count: 3) == 0)
    #expect(ClipboardPickerKeys.moved(0, by: -1, count: 3) == 0)
    #expect(ClipboardPickerKeys.moved(2, by: 1, count: 3) == 2)
    #expect(ClipboardPickerKeys.moved(1, by: 1, count: 3) == 2)
    #expect(ClipboardPickerKeys.moved(0, by: 1, count: 0) == nil)
}

// MARK: Picker placement

@Test func thePanelOpensJustBelowThePointer() {
    let visible = CGRect(x: 0, y: 0, width: 1440, height: 875)
    let frame = ClipboardPickerLayout.frame(size: CGSize(width: 400, height: 300), pointer: CGPoint(x: 700, y: 500), in: visible)
    #expect(frame.minX == 676)
    #expect(frame.maxY == 512)
}

@Test func thePanelStaysInsideTheVisibleFrameWhateverTheCorner() {
    let visible = CGRect(x: 100, y: 50, width: 1000, height: 700)
    let size = CGSize(width: 400, height: 300)
    for pointer in [CGPoint(x: 100, y: 50), CGPoint(x: 1100, y: 750), CGPoint(x: 100, y: 750), CGPoint(x: 1100, y: 50)] {
        let frame = ClipboardPickerLayout.frame(size: size, pointer: pointer, in: visible)
        #expect(frame.minX >= visible.minX + ClipboardPickerLayout.margin)
        #expect(frame.maxX <= visible.maxX - ClipboardPickerLayout.margin)
        #expect(frame.minY >= visible.minY + ClipboardPickerLayout.margin)
        #expect(frame.maxY <= visible.maxY - ClipboardPickerLayout.margin)
    }
}

@Test func aPanelTallerThanTheScreenKeepsItsTop() {
    let visible = CGRect(x: 0, y: 0, width: 800, height: 400)
    let frame = ClipboardPickerLayout.frame(size: CGSize(width: 300, height: 600), pointer: CGPoint(x: 400, y: 200), in: visible)
    #expect(frame.maxY == visible.maxY - ClipboardPickerLayout.margin)
}

// MARK: Settings

@Test func settingsDefaultToTheSafeChoices() {
    let s = ClipboardSettingsStore(store: InMemoryStore()).load()
    #expect(s.historyLimit == 100)
    #expect(!s.keepAfterRestart)
    #expect(!s.clearOnQuit)
    #expect(s.rememberImages && s.rememberFiles)
    #expect(s.ignoredApps.contains("com.1password.1password"))
    #expect(!s.readsWithoutAsking)
}

@Test func clipboardSettingsRoundTripThroughTheStore() {
    let backing = InMemoryStore()
    let saved = ClipboardSettings(historyLimit: 250, keepAfterRestart: true, clearOnQuit: true, rememberImages: false,
                                  rememberFiles: false, ignoredApps: ["com.Example.App", "org.other"], readsWithoutAsking: true)
    ClipboardSettingsStore(store: backing).save(saved)
    let loaded = ClipboardSettingsStore(store: backing).load()
    #expect(loaded == saved)
    #expect(loaded.ignoredApps == ["com.example.app", "org.other"])
}

@Test func anEmptiedIgnoreListStaysEmptyButAMissingOneGetsTheDefaults() {
    let backing = InMemoryStore()
    ClipboardSettingsStore(store: backing).save(ClipboardSettings(ignoredApps: []))
    #expect(ClipboardSettingsStore(store: backing).load().ignoredApps.isEmpty)
    #expect(ClipboardSettingsStore(store: InMemoryStore()).load().ignoredApps == ClipboardPrivacy.defaultIgnoredApps)
}

@Test func settingsClampAnAbsurdLimit() {
    let backing = InMemoryStore()
    backing.floats["clipboard-history.limit"] = 99_999
    #expect(ClipboardSettingsStore(store: backing).load().historyLimit == 500)
}

@Test func settingsHandTheCaptureRulesTheirIgnoreSet() {
    let rules = ClipboardSettings(rememberImages: false, ignoredApps: ["A.B"]).rules
    #expect(rules.ignoredApps == ["a.b"])
    #expect(!rules.rememberImages)
}

@Test func theRecommendedShortcutIsUsableAsAGlobalHotkey() {
    #expect(ClipboardShortcuts.recommendedShow.isUsableAsGlobalHotkey)
    #expect(ClipboardShortcuts.recommendedShow.displayString == "⌃⌘V")
    #expect(ClipboardShortcuts.recommended.map(\.shortcutId) == [ClipboardShortcuts.showID])
}

@Test func theClearPromptCountsWhatItRemoves() {
    #expect(ClipboardText.clearPrompt(count: 1, pinned: 0).message.contains("1 item "))
    #expect(ClipboardText.clearPrompt(count: 5, pinned: 2).message.contains("2 pinned items are included"))
}

@Test func theMenuStatusRowShowsOnlyWhileNothingIsRecorded() {
    #expect(ClipboardText.menuStatus(access: .allowed, paused: false) == nil)
    #expect(ClipboardText.menuStatus(access: .allowed, paused: true) == .paused)
    for blocked in [ClipboardAccessState.notAsked, .ask, .denied] {
        #expect(ClipboardText.menuStatus(access: blocked, paused: false) == .blocked)
        // Blocked wins: resuming would record nothing either.
        #expect(ClipboardText.menuStatus(access: blocked, paused: true) == .blocked)
    }
    #expect(ClipboardText.MenuStatus.paused.title == "Clipboard history paused — click to resume")
    #expect(ClipboardText.MenuStatus.blocked.title.hasSuffix("— click to fix"))
}

@Test func theMenusEmptyLineSaysWhyThereIsNothing() {
    #expect(ClipboardText.emptyMenu(access: .allowed, paused: false) == "Nothing Copied Yet")
    #expect(ClipboardText.emptyMenu(access: .allowed, paused: true) == "Recording Is Paused")
    #expect(ClipboardText.emptyMenu(access: .denied, paused: false) == "Nothing Recorded")
    #expect(ClipboardText.emptyMenu(access: .notAsked, paused: true) == "Nothing Recorded")
}

// The picker's own ⌘ keys and the search field's editing keys never overlap: the panel offers a
// key to the picker first, so an overlap would take ⌘V or ⌘A away from the field.
@Test func thePickersCommandKeysLeaveTheEditingKeysToTheSearchField() {
    // kVK_ANSI_Z, X, C, V, A.
    for code: UInt16 in [6, 7, 8, 9, 0] {
        #expect(key(code, [.command]) == nil)
        #expect(key(code, [.command, .shift]) == nil)
    }
}

// MARK: Disk

private func temporaryStore() throws -> (ClipboardDiskStore, URL) {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tinker-clip-\(UUID().uuidString)")
    return (ClipboardDiskStore(root: dir.appendingPathComponent("Clipboard")), dir)
}

private func mode(_ url: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

@Test func theStoreWritesPrivateFilesInAPrivateFolder() throws {
    let (store, dir) = try temporaryStore()
    defer { try? FileManager.default.removeItem(at: dir) }
    try store.writeBlob(Data("png".utf8), name: "a.png")
    try store.saveHistory([text("hi", 1)])
    #expect(try mode(store.root) == 0o700)
    #expect(try mode(store.blobsURL) == 0o700)
    #expect(try mode(store.historyURL) == 0o600)
    #expect(try mode(store.blobURL("a.png")) == 0o600)
}

@Test func theStoreTightensAFolderThatAlreadyExistedOpen() throws {
    let (store, dir) = try temporaryStore()
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o755])
    try store.prepare()
    #expect(try mode(store.root) == 0o700)
}

@Test func theStoreSavesAndLoadsAndDropsAnItemWhosePictureIsGone() throws {
    let (store, dir) = try temporaryStore()
    defer { try? FileManager.default.removeItem(at: dir) }
    let kept = picture("kept", 1)
    let lost = picture("lost", 2)
    let styled = text("styled", 3, rtf: "gone.rtf")
    try store.writeBlob(Data("x".utf8), name: kept.image!.file)
    try store.saveHistory([kept, lost, styled])
    let loaded = store.loadHistory()
    #expect(loaded.count == 2)
    #expect(loaded.first?.image?.digest == "kept")
    #expect(loaded.last?.text == "styled")
    #expect(loaded.last?.rtfFile == nil)   // the formatting is gone, the text isn't
}

@Test func theStoreReadsNothingFromAMissingOrBrokenFile() throws {
    let (store, dir) = try temporaryStore()
    defer { try? FileManager.default.removeItem(at: dir) }
    #expect(store.loadHistory().isEmpty)
    try store.prepare()
    try Data("{{{".utf8).write(to: store.historyURL)
    #expect(store.loadHistory().isEmpty)
}

@Test func deletingAndPruningBlobsLeavesOnlyWhatIsReferenced() throws {
    let (store, dir) = try temporaryStore()
    defer { try? FileManager.default.removeItem(at: dir) }
    let kept = picture("kept", 1)
    for name in [kept.image!.file, kept.image!.thumbnail, "orphan.png", "gone.png"] {
        try store.writeBlob(Data("x".utf8), name: name)
    }
    store.deleteBlobs(["gone.png"])
    store.pruneOrphans(keeping: [kept])
    let left = Set((try? FileManager.default.contentsOfDirectory(atPath: store.blobsURL.path)) ?? [])
    #expect(left == [kept.image!.file, kept.image!.thumbnail])
}

@Test func aBlobNameCannotEscapeTheBlobFolder() throws {
    let (store, dir) = try temporaryStore()
    defer { try? FileManager.default.removeItem(at: dir) }
    try store.writeBlob(Data("x".utf8), name: "../../escape.png")
    #expect(FileManager.default.fileExists(atPath: store.blobURL("escape.png").path))
    #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("escape.png").path))
}

@Test func wipeRemovesEverything() throws {
    let (store, dir) = try temporaryStore()
    defer { try? FileManager.default.removeItem(at: dir) }
    try store.writeBlob(Data("x".utf8), name: "a.png")
    try store.saveHistory([text("hi")])
    store.wipe()
    #expect(!FileManager.default.fileExists(atPath: store.root.path))
}

// MARK: Big text stays cheap

@Test func aHugeTextsTitleReadsOnlyItsStart() {
    let big = "  first line\n\n" + String(repeating: "word ", count: 200_000)
    let title = text(big).title(limit: 20)
    #expect(title == "first line word wor…")
}

@Test func aTitleCollapsesWhitespaceRunsAndTrimsTheEnds() {
    #expect(text("\n\t a   b \n c  ").title() == "a b c")
    #expect(text(" \n\t ").title() == "Blank text")
}

@Test func aTitleJustUnderTheLimitIsNotCut() {
    #expect(text("12345678").title(limit: 8) == "12345678")
    #expect(text("123456789").title(limit: 8) == "1234567…")
}

@Test func aHugeTextsDetailGivesItsSizeNotACharacterCount() {
    #expect(text("héllo").detail == "5 characters")
    #expect(text(String(repeating: "a", count: 2_000_000)).detail == "1.9 MB")
}

@Test func searchLooksOnlyInTheFirstPartOfAHugeText() {
    var history = ClipboardHistory()
    let big = String(repeating: "x ", count: ClipboardItem.searchableTextLimit) + "needle"
    history.insert(text(big, 1))
    history.insert(text("a needle here", 2))
    #expect(history.search("needle").count == 1)
    #expect(history.search("x").count == 1)
}
