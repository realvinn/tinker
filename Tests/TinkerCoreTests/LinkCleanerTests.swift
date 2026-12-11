import Testing
@testable import TinkerCore

@Test func nonURLsAreUntouched() {
    let cases = ["not a url", "utm_source=abc&foo=bar", "hello? are you there & yes"]
    for text in cases {
        let result = LinkCleaner.clean(text)
        #expect(result.text == text)
        #expect(result.removedCount == 0)
    }
}

@Test func noQueryURLsAreUntouched() {
    let result = LinkCleaner.clean("https://example.com/page")
    #expect(result.text == "https://example.com/page")
    #expect(result.removedCount == 0)
}

@Test func alreadyCleanURLIsUntouched() {
    let result = LinkCleaner.clean("https://example.com/page?id=42&sort=asc")
    #expect(result.text == "https://example.com/page?id=42&sort=asc")
    #expect(result.removedCount == 0)
}

@Test func singleUTMParameterIsStripped() {
    let result = LinkCleaner.clean("https://example.com/page?utm_source=newsletter")
    #expect(result.text == "https://example.com/page")
    #expect(result.removedCount == 1)
}

@Test func everyUTMStarPrefixIsStripped() {
    let url = "https://example.com/?utm_source=a&utm_medium=b&utm_campaign=c&utm_term=d&utm_content=e"
    let result = LinkCleaner.clean(url)
    #expect(result.text == "https://example.com/")
    #expect(result.removedCount == 5)
}

@Test func namedTrackersAreEachStripped() {
    let names = ["fbclid", "gclid", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "igshid",
                 "mc_cid", "mc_eid", "_hsenc", "_hsmi", "mkt_tok", "ref_src"]
    for name in names {
        let result = LinkCleaner.clean("https://example.com/page?\(name)=xyz&keep=1")
        #expect(result.text == "https://example.com/page?keep=1", "\(name) should be stripped")
        #expect(result.removedCount == 1, "\(name) should count as removed")
    }
}

@Test func parameterOrderIsKeptAmongSurvivors() {
    let url = "https://example.com/?a=1&utm_source=x&b=2&fbclid=y&c=3"
    let result = LinkCleaner.clean(url)
    #expect(result.text == "https://example.com/?a=1&b=2&c=3")
    #expect(result.removedCount == 2)
}

@Test func encodedValuesOnSurvivingParametersAreUnchanged() {
    let url = "https://example.com/?keep=%20hello%20world%20&utm_source=x"
    let result = LinkCleaner.clean(url)
    #expect(result.text == "https://example.com/?keep=%20hello%20world%20")
    #expect(result.removedCount == 1)
}

@Test func fragmentSurvivesQueryCleaning() {
    let url = "https://example.com/page?utm_source=x&keep=1#section-two"
    let result = LinkCleaner.clean(url)
    #expect(result.text == "https://example.com/page?keep=1#section-two")
    #expect(result.removedCount == 1)
}

@Test func fragmentSurvivesEvenWhenEveryParameterIsStripped() {
    let url = "https://example.com/page?utm_source=x#top"
    let result = LinkCleaner.clean(url)
    #expect(result.text == "https://example.com/page#top")
    #expect(result.removedCount == 1)
}

@Test func siIsStrippedOnlyOnTrackedHosts() {
    for host in ["youtube.com", "www.youtube.com", "music.youtube.com", "youtu.be", "open.spotify.com"] {
        let result = LinkCleaner.clean("https://\(host)/watch?v=abc&si=xyz")
        #expect(result.text == "https://\(host)/watch?v=abc", "si should be stripped on \(host)")
        #expect(result.removedCount == 1)
    }
    let elsewhere = LinkCleaner.clean("https://example.com/page?si=xyz")
    #expect(elsewhere.text == "https://example.com/page?si=xyz")
    #expect(elsewhere.removedCount == 0)
}

@Test func googleRedirectIsUnwrapped() {
    let url = "https://www.google.com/url?sa=t&source=web&rct=j&url=https%3A%2F%2Fexample.com&q=https%3A%2F%2Fexample.com%2Fpage%3Futm_source%3Dnewsletter"
    // "q" is the parameter Quick Actions reads: everything else on the wrapper is discarded.
    let result = LinkCleaner.clean(url)
    #expect(result.text == "https://example.com/page")
    #expect(result.removedCount == 2)   // the unwrap, plus the utm_source on the destination
}

@Test func googleRedirectWithAlreadyCleanDestinationCountsOnlyTheUnwrap() {
    let url = "https://google.com/url?q=https%3A%2F%2Fexample.com%2Fpage"
    let result = LinkCleaner.clean(url)
    #expect(result.text == "https://example.com/page")
    #expect(result.removedCount == 1)
}

@Test func nonGoogleURLPathIsNotTreatedAsARedirect() {
    let result = LinkCleaner.clean("https://google.com/search?q=cats&utm_source=x")
    #expect(result.text == "https://google.com/search?q=cats")
    #expect(result.removedCount == 1)
}

@Test func caseInsensitiveSchemeStillCounts() {
    let result = LinkCleaner.clean("HTTPS://example.com/?utm_source=x&keep=1")
    #expect(result.text == "HTTPS://example.com/?keep=1")
    #expect(result.removedCount == 1)
}

@Test func nonHTTPSchemesAreLeftAlone() {
    let text = "mailto:someone@example.com?utm_source=x"
    let result = LinkCleaner.clean(text)
    #expect(result.text == text)
    #expect(result.removedCount == 0)
}
