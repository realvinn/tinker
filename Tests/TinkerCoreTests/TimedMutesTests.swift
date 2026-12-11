import Foundation
import Testing
@testable import TinkerCore

private let spotify = "com.spotify.client"
private let safari = "com.apple.Safari"
private let chrome = "com.google.Chrome"
private let t0 = Date(timeIntervalSince1970: 1_790_000_000)

// MARK: - Expiry

@Test func aDeadlineExpiresAtItsMomentAndNotBefore() {
    var mutes = TimedMutes()
    mutes.set(.at(t0 + 15 * 60), for: spotify)
    #expect(mutes.nextDeadline == t0 + 15 * 60)
    let early = mutes.expire(now: t0 + 15 * 60 - 1)
    #expect(early.isEmpty)
    #expect(mutes.end(for: spotify) != nil)
    let due = mutes.expire(now: t0 + 15 * 60)
    #expect(due == [spotify])
    #expect(mutes.isEmpty)
    #expect(mutes.nextDeadline == nil)
}

@Test func theTimerFollowsTheSoonestDeadline() {
    var mutes = TimedMutes()
    mutes.set(.at(t0 + 3600), for: spotify)
    mutes.set(.at(t0 + 900), for: safari)
    mutes.set(.quits(pid: 42, started: nil), for: chrome)
    #expect(mutes.nextDeadline == t0 + 900)
    let first = mutes.expire(now: t0 + 900)
    #expect(first == [safari])
    #expect(mutes.nextDeadline == t0 + 3600)
    // A deadline long past (the Mac slept through it, or Tinker was off) goes on the next look.
    let late = mutes.expire(now: t0 + 10 * 3600)
    #expect(late == [spotify])
    #expect(mutes.nextDeadline == nil)
    #expect(mutes.end(for: chrome) == .quits(pid: 42, started: nil))
}

@Test func severalDeadlinesDueTogetherAllExpire() {
    var mutes = TimedMutes()
    mutes.set(.at(t0), for: spotify)
    mutes.set(.at(t0 - 5), for: safari)
    let due = mutes.expire(now: t0)
    #expect(due == [safari, spotify])
}

@Test func aNewChoiceReplacesThePendingOne() {
    var mutes = TimedMutes()
    mutes.set(.at(t0 + 900), for: spotify)
    mutes.set(.at(t0 + 3600), for: spotify)
    let early = mutes.expire(now: t0 + 900)
    #expect(early.isEmpty)
    mutes.set(.quits(pid: 7, started: 1), for: spotify)
    #expect(mutes.nextDeadline == nil)
    #expect(mutes.watchedPIDs == [7])
}

@Test func clearingEndsATimedMuteWithoutAnExpiry() {
    // The user unmuted (or muted for good) some other way: nothing may unmute it later.
    var mutes = TimedMutes()
    mutes.set(.at(t0 + 900), for: spotify)
    let wasPending = mutes.clear(spotify)
    #expect(wasPending)
    let stillPending = mutes.clear(spotify)
    #expect(!stillPending)
    let later = mutes.expire(now: t0 + 3600)
    #expect(later.isEmpty)
}

// MARK: - Until it quits

@Test func aProcessExitEndsOnlyTheMutesWaitingForIt() {
    var mutes = TimedMutes()
    mutes.set(.quits(pid: 100, started: 5), for: spotify)
    mutes.set(.quits(pid: 200, started: 6), for: safari)
    mutes.set(.at(t0), for: chrome)
    #expect(mutes.watchedPIDs == [100, 200])
    let unrelated = mutes.processExited(pid: 300)
    #expect(unrelated.isEmpty)
    let ended = mutes.processExited(pid: 100)
    #expect(ended == [spotify])
    #expect(mutes.watchedPIDs == [200])
    #expect(mutes.end(for: chrome) == .at(t0))
}

@Test func atStartAMuteWhoseProcessIsGoneOrReplacedEnds() {
    var mutes = TimedMutes()
    mutes.set(.quits(pid: 100, started: 1000), for: spotify)   // still running
    mutes.set(.quits(pid: 200, started: 2000), for: safari)    // quit while Tinker was off
    mutes.set(.quits(pid: 300, started: 3000), for: chrome)    // pid reused by a newer process
    let running: [Int32: TimeInterval] = [100: 1000.2, 300: 9999]
    let ended = mutes.pruneExited { pid, started in
        guard let actual = running[pid] else { return false }
        return TimedMutes.sameStart(recorded: started, actual: actual)
    }
    #expect(ended == [safari, chrome])   // sorted by key
    #expect(mutes.watchedPIDs == [100])
}

@Test func anUnknownStartTrustsThePid() {
    #expect(TimedMutes.sameStart(recorded: nil, actual: 123))
    #expect(TimedMutes.sameStart(recorded: 123.4, actual: 123.9))
    #expect(!TimedMutes.sameStart(recorded: 123, actual: 125))
}

// MARK: - Saved form

@Test func timedMutesSurviveTheRoundTrip() {
    var mutes = TimedMutes()
    mutes.set(.at(Date(timeIntervalSince1970: 1_790_000_123.25)), for: spotify)
    mutes.set(.quits(pid: 4321, started: 1_789_999_000.5), for: safari)
    mutes.set(.quits(pid: 99, started: nil), for: "systemsoundserverd")
    mutes.set(.at(t0), for: "an app with spaces")
    let stored = mutes.stored
    #expect(stored?.split(separator: "\n").count == 4)
    #expect(TimedMutes(stored: stored) == mutes)
}

@Test func anEmptySetIsSavedAsNothing() {
    var mutes = TimedMutes()
    #expect(mutes.stored == nil)
    mutes.set(.at(t0), for: spotify)
    _ = mutes.expire(now: t0)
    #expect(mutes.stored == nil)
    #expect(TimedMutes(stored: nil).isEmpty)
    #expect(TimedMutes(stored: "").isEmpty)
}

@Test func unreadableLinesAreDropped() {
    let stored = [
        "\(spotify)\tat\t1790000000",
        "\tat\t1790000000",               // no key
        "\(safari)\tat\tsoon",            // no number
        "\(chrome)\tquits\t0\t",          // no pid
        "com.a\tquits\t12\tyesterday",    // bad start
        "com.b\tforever\t1",              // unknown kind
        "com.c",                          // nothing else
        "com.d\tquits\t12\t",             // unknown start: fine
    ].joined(separator: "\n")
    let mutes = TimedMutes(stored: stored)
    #expect(mutes.ends == [spotify: .at(t0), "com.d": .quits(pid: 12, started: nil)])
}

@Test func aKeyTheSavedFormCantHoldIsRefused() {
    var mutes = TimedMutes()
    for key in ["bad\tkey", "bad\nkey", ""] {
        let stored = mutes.set(.at(t0), for: key)
        #expect(!stored)
    }
    #expect(mutes.isEmpty)
}

// MARK: - Choices, leeway, text

@Test func choicesLastFifteenMinutesAnHourOrUntilQuit() {
    #expect(TimedMuteChoice.allCases.map(\.duration) == [900, 3600, nil])
    #expect(TimedMuteChoice.allCases.map(\.title)
            == ["Mute for 15 Minutes", "Mute for 1 Hour", "Mute Until It Quits"])
}

@Test func leewayIsAPercentBetweenHalfASecondAndFive() {
    #expect(TimedMutes.leeway(forRemaining: 0) == 0.5)
    #expect(TimedMutes.leeway(forRemaining: 100) == 1)
    #expect(TimedMutes.leeway(forRemaining: 900) == 5)
    #expect(TimedMutes.leeway(forRemaining: 3600) == 5)
}

@Test func rowTextNamesTheEnd() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let locale = Locale(identifier: "en_US")
    // 1_790_000_000 is 2026-09-21 14:13:20 UTC.
    let now = t0
    let today = TimedMuteEnd.at(t0 + 15 * 60).text(now: now, calendar: calendar, locale: locale)
    #expect(today.hasPrefix("Muted until 2:28"))
    #expect(today.hasSuffix("PM"))
    let tomorrow = TimedMuteEnd.at(t0 + 12 * 3600).text(now: now, calendar: calendar, locale: locale)
    #expect(tomorrow.contains("Sep 22"))
    #expect(TimedMuteEnd.quits(pid: 1, started: nil).text(now: now) == "Muted until it quits")
}
