import Testing
@testable import TinkerCore

// `#expect` can't wrap a mutating call, so each call's result is bound first.

@Test func buildTokensFirstRequestStartsABuild() {
    var tokens = BuildTokens<String>()
    let token = tokens.request("spotify")
    #expect(token != nil)
    #expect(tokens.isBusy("spotify"))
    let began = tokens.begin(token!)
    let followUp = tokens.finish(token!)
    #expect(began)
    #expect(followUp == nil)
    #expect(!tokens.isBusy("spotify"))
}

@Test func buildTokensADragAbsorbsIntoTheQueuedBuild() {
    // Sixty slider events before the queued build starts: still one build, and no follow-up,
    // because the queued build reads the settings when it runs.
    var tokens = BuildTokens<String>()
    let token = tokens.request("spotify")!
    var extra = 0
    for _ in 0..<60 where tokens.request("spotify") != nil { extra += 1 }
    #expect(extra == 0)
    let began = tokens.begin(token)
    let followUp = tokens.finish(token)
    #expect(began)
    #expect(followUp == nil)
}

@Test func buildTokensARequestDuringABuildBooksExactlyOneFollowUp() {
    var tokens = BuildTokens<String>()
    let first = tokens.request("spotify")!
    _ = tokens.begin(first)
    var extra = 0
    for _ in 0..<5 where tokens.request("spotify") != nil { extra += 1 }
    #expect(extra == 0)
    let followUp = tokens.finish(first)
    #expect(followUp != nil)
    #expect(followUp != first)
    let absorbed = tokens.request("spotify")           // the follow-up is queued: absorbed
    #expect(absorbed == nil)
    let began = tokens.begin(followUp!)
    let last = tokens.finish(followUp!)
    #expect(began)
    #expect(last == nil)
    #expect(!tokens.isBusy("spotify"))
}

@Test func buildTokensKeysAreIndependent() {
    var tokens = BuildTokens<String>()
    let a = tokens.request("a")!
    let b = tokens.request("b")
    #expect(b != nil)
    _ = tokens.begin(a)
    let followUp = tokens.finish(a)
    #expect(followUp == nil)
    #expect(tokens.isBusy("b"))
    #expect(!tokens.isBusy("a"))
}

@Test func buildTokensResetMakesEveryOutstandingTokenStale() {
    var tokens = BuildTokens<String>()
    let queued = tokens.request("queued")!
    let running = tokens.request("running")!
    _ = tokens.begin(running)
    _ = tokens.request("running")                     // books a follow-up...
    tokens.reset()                                     // ...that the reset drops
    #expect(!tokens.isCurrent(queued))
    let beganStale = tokens.begin(queued)
    let staleFollowUp = tokens.finish(running)
    #expect(!beganStale)
    #expect(staleFollowUp == nil)
    #expect(!tokens.isBusy("running"))
    // A fresh request after the reset gets a token the stale one can't be mistaken for.
    let fresh = tokens.request("running")!
    #expect(fresh != running)
    #expect(!tokens.isCurrent(running))
    #expect(tokens.isCurrent(fresh))
}

@Test func buildTokensAStaleFinishCannotEndTheNewBuild() {
    var tokens = BuildTokens<String>()
    let old = tokens.request("k")!
    _ = tokens.begin(old)
    tokens.reset()
    let new = tokens.request("k")!
    _ = tokens.begin(new)
    let late = tokens.finish(old)                      // late completion of the pre-reset build
    #expect(late == nil)
    #expect(tokens.isCurrent(new))                     // did not end the current one
    let done = tokens.finish(new)
    #expect(done == nil)
    #expect(!tokens.isBusy("k"))
}

@Test func buildTokensBeginTwiceIsRefused() {
    var tokens = BuildTokens<String>()
    let token = tokens.request("k")!
    let first = tokens.begin(token)
    let second = tokens.begin(token)
    #expect(first)
    #expect(!second)
}
