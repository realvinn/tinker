import Testing
@testable import TinkerCore

// Screen Tools' pure logic: settings persistence, joining recognized text into one string,
// classifying a scanned payload, and formatting a sampled colour. No Vision, no screenshot, no
// AppKit: those live in TinkerApp and are exercised through the UI snapshot harness.

// MARK: Settings

@Test func screenToolsSettingsDefaultToHexKeptLineBreaksNoOpenLinks() {
    let settings = ScreenToolsSettingsStore(store: InMemoryStore()).load()
    #expect(settings.colourFormat == .hex)
    #expect(settings.keepLineBreaks)
    #expect(!settings.openLinksFromQR)
}

@Test func screenToolsSettingsRoundTripThroughTheStore() {
    let backing = InMemoryStore()
    let store = ScreenToolsSettingsStore(store: backing)
    store.save(ScreenToolsSettings(colourFormat: .hsl, keepLineBreaks: false, openLinksFromQR: true))
    let reloaded = ScreenToolsSettingsStore(store: backing).load()
    #expect(reloaded == ScreenToolsSettings(colourFormat: .hsl, keepLineBreaks: false, openLinksFromQR: true))
}

@Test func screenToolsSettingsIgnoresAnUnreadableColourFormat() {
    let backing = InMemoryStore()
    backing.strings[ScreenToolsSettingsStore.colourFormatKey] = "not-a-format"
    #expect(ScreenToolsSettingsStore(store: backing).load().colourFormat == .hex)
}

// MARK: Joining copied text

@Test func joinedTextKeepsLineBreaksWhenAsked() {
    #expect(ScreenToolsText.joinedText(lines: ["First line", "Second line"], keepLineBreaks: true)
            == "First line\nSecond line")
}

@Test func joinedTextRunsIntoOneParagraphWhenNot() {
    #expect(ScreenToolsText.joinedText(lines: ["First line", "Second line"], keepLineBreaks: false)
            == "First line Second line")
}

@Test func joinedTextMergesAHyphenatedBreak() {
    #expect(ScreenToolsText.joinedText(lines: ["This is an exam-", "ple of text"], keepLineBreaks: true)
            == "This is an example of text")
}

@Test func joinedTextMergesAChainOfHyphenatedBreaks() {
    #expect(ScreenToolsText.joinedText(lines: ["over-", "compli-", "cated"], keepLineBreaks: true) == "overcomplicated")
}

@Test func joinedTextKeepsATrailingHyphenWithNothingToJoin() {
    #expect(ScreenToolsText.joinedText(lines: ["Ends in a dash-"], keepLineBreaks: true) == "Ends in a dash-")
}

@Test func joinedTextDoesNotMergeADashAfterADigitOrSpace() {
    #expect(ScreenToolsText.joinedText(lines: ["Room 12-", "A"], keepLineBreaks: true) == "Room 12-\nA")
    #expect(ScreenToolsText.joinedText(lines: ["A long dash -", "continues"], keepLineBreaks: true)
            == "A long dash -\ncontinues")
}

@Test func joinedTextTrimsAndDropsBlankLines() {
    #expect(ScreenToolsText.joinedText(lines: ["  Padded  ", "", "   ", "Line"], keepLineBreaks: true)
            == "Padded\nLine")
}

@Test func joinedTextOfNothingIsEmpty() {
    #expect(ScreenToolsText.joinedText(lines: [], keepLineBreaks: true).isEmpty)
    #expect(ScreenToolsText.joinedText(lines: ["", "  "], keepLineBreaks: false).isEmpty)
}

@Test func previewClipsALongFirstLineWithAnEllipsis() {
    let long = String(repeating: "x", count: 80)
    let preview = ScreenToolsText.preview(of: long, maxLength: 60)
    #expect(preview == String(repeating: "x", count: 60) + "…")
}

@Test func previewMarksMoreTextAfterTheFirstLine() {
    #expect(ScreenToolsText.preview(of: "One\nTwo", maxLength: 60) == "One…")
}

@Test func previewOfShortSingleLineTextIsUnchanged() {
    #expect(ScreenToolsText.preview(of: "Short", maxLength: 60) == "Short")
}

@Test func wordCountCountsRunsOfNonWhitespace() {
    #expect(ScreenToolsText.wordCount("One two three") == 3)
    #expect(ScreenToolsText.wordCount("One two three".appending("  ")) == 3)
    #expect(ScreenToolsText.wordCount("") == 0)
    #expect(ScreenToolsText.wordCount("hyphenated-word here") == 2)
}

// MARK: QR payload classification

@Test func classifiesAnHTTPSAddressAsAURL() {
    guard case .url(let url) = QRPayloadClassifier.classify("https://example.com/page") else {
        Issue.record("expected .url")
        return
    }
    #expect(url.absoluteString == "https://example.com/page")
}

@Test func classifiesAnHTTPAddressAsAURLToo() {
    guard case .url = QRPayloadClassifier.classify("http://example.com") else {
        Issue.record("expected .url")
        return
    }
}

@Test func classifiesANonWebSchemeAsText() {
    #expect(QRPayloadClassifier.classify("mailto:a@b.com") == .text)
    #expect(QRPayloadClassifier.classify("tel:+1234567890") == .text)
}

@Test func classifiesPlainStringsAsText() {
    #expect(QRPayloadClassifier.classify("Just some text") == .text)
}

@Test func classifiesAWiFiPayloadAndReadsItsName() {
    guard case .wifi(let ssid) = QRPayloadClassifier.classify("WIFI:T:WPA;S:MySSID;P:secret;;") else {
        Issue.record("expected .wifi")
        return
    }
    #expect(ssid == "MySSID")
}

@Test func wifiPayloadUnescapesItsNetworkName() {
    guard case .wifi(let ssid) = QRPayloadClassifier.classify(#"WIFI:T:WPA;S:My\;Cafe;P:secret;;"#) else {
        Issue.record("expected .wifi")
        return
    }
    #expect(ssid == "My;Cafe")
}

@Test func wifiPayloadWithNoNameReadsAsNil() {
    guard case .wifi(let ssid) = QRPayloadClassifier.classify("WIFI:T:nopass;;") else {
        Issue.record("expected .wifi")
        return
    }
    #expect(ssid == nil)
}

// MARK: Colour formatting

private let dodgerBlue = RGBColour(red: 30.0 / 255, green: 144.0 / 255, blue: 1.0)

@Test func hexFormatMatchesTheStandardSixDigitForm() {
    #expect(ColourFormatter.string(for: dodgerBlue, format: .hex) == "#1E90FF")
}

@Test func rgbFormatRoundsToWhole255Components() {
    #expect(ColourFormatter.string(for: dodgerBlue, format: .rgb) == "rgb(30, 144, 255)")
}

@Test func hslFormatMatchesTheStandardConversion() {
    #expect(ColourFormatter.string(for: dodgerBlue, format: .hsl) == "hsl(210, 100%, 56%)")
}

@Test func swiftUIFormatUsesThreeDecimalPlacesWithoutTrailingZeros() {
    #expect(ColourFormatter.string(for: dodgerBlue, format: .swiftUI)
            == "Color(red: 0.118, green: 0.565, blue: 1.0)")
}

@Test func colourFormatsHandleBlackWhiteAndGrey() {
    let black = RGBColour(red: 0, green: 0, blue: 0)
    let white = RGBColour(red: 1, green: 1, blue: 1)
    let grey = RGBColour(red: 0.5, green: 0.5, blue: 0.5)
    #expect(ColourFormatter.string(for: black, format: .hex) == "#000000")
    #expect(ColourFormatter.string(for: white, format: .hex) == "#FFFFFF")
    #expect(ColourFormatter.string(for: black, format: .hsl) == "hsl(0, 0%, 0%)")
    #expect(ColourFormatter.string(for: white, format: .hsl) == "hsl(0, 0%, 100%)")
    #expect(ColourFormatter.string(for: grey, format: .hsl) == "hsl(0, 0%, 50%)")
    #expect(ColourFormatter.string(for: white, format: .swiftUI) == "Color(red: 1.0, green: 1.0, blue: 1.0)")
}

@Test func colourValuesOutsideZeroToOneAreClamped() {
    let outOfRange = RGBColour(red: 1.2, green: -0.3, blue: 0.5)
    #expect(ColourFormatter.string(for: outOfRange, format: .rgb) == "rgb(255, 0, 128)")
}
