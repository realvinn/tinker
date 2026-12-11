import Foundation
import Testing
@testable import TinkerCore

// A fixed zone with daylight saving (Sydney springs forward 02:00 → 03:00 on 4 Oct 2026), so the
// tests don't depend on where they run.
private let sydney: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Australia/Sydney")!
    return calendar
}()

private func at(_ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0, month: Int = 9) -> Date {
    sydney.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute, second: second))!
}

private func hhmm(_ date: Date) -> String {
    let c = sydney.dateComponents([.hour, .minute], from: date)
    return String(format: "%02d:%02d", c.hour!, c.minute!)
}

private let parsec = KeepAwakeApp(name: "Parsec", bundleID: "tv.parsec.www", pid: 812)
private let noon = at(25, 12, 0)

private func conditions(_ now: Date = noon, battery: Bool = false, appRunning: Bool = true) -> KeepAwakeConditions {
    KeepAwakeConditions(now: now, onBattery: battery, appRunning: appRunning)
}

// MARK: Sessions

@Test func keepAwakeDurationSetsADeadline() {
    let session = KeepAwakeSession(.minutes(60), startedAt: noon, calendar: sydney)
    #expect(session.deadline == noon.addingTimeInterval(3600))
    #expect(session.remaining(at: noon.addingTimeInterval(600)) == 3000)
    #expect(session.remaining(at: noon.addingTimeInterval(4000)) == 0)          // never negative
    // Clamped to 1 minute … 24 hours.
    #expect(KeepAwakeSession(.minutes(0), startedAt: noon).deadline == noon.addingTimeInterval(60))
    #expect(KeepAwakeSession(.minutes(99_999), startedAt: noon).deadline == noon.addingTimeInterval(86_400))
}

@Test func keepAwakeOpenEndedSessionsHaveNoDeadline() {
    #expect(KeepAwakeSession(.indefinitely, startedAt: noon).deadline == nil)
    #expect(KeepAwakeSession(.indefinitely, startedAt: noon).remaining(at: noon) == nil)
    let app = KeepAwakeSession(.whileRunning(parsec), startedAt: noon)
    #expect(app.deadline == nil)
    #expect(app.app == parsec)
    #expect(KeepAwakeSession(.minutes(5), startedAt: noon).app == nil)
}

@Test func keepAwakeUntilIsTheNextTimeTheClockReadsIt() {
    // Later today.
    #expect(KeepAwakeSession(.until(minuteOfDay: 18 * 60), startedAt: noon, calendar: sydney).deadline == at(25, 18, 0))
    // Already past today: tomorrow.
    #expect(KeepAwakeSession(.until(minuteOfDay: 9 * 60), startedAt: noon, calendar: sydney).deadline == at(26, 9, 0))
    // Exactly now is not "after now": a full day away.
    #expect(KeepAwakeSession(.until(minuteOfDay: 12 * 60), startedAt: noon, calendar: sydney).deadline == at(26, 12, 0))
    // A second before is still today.
    #expect(KeepAwakeSession(.until(minuteOfDay: 12 * 60), startedAt: at(25, 11, 59, 59), calendar: sydney).deadline == noon)
    // Out-of-range minutes wrap around the day.
    #expect(KeepAwakeSession(.until(minuteOfDay: 1440 + 18 * 60), startedAt: noon, calendar: sydney).deadline == at(25, 18, 0))
    #expect(KeepAwakeSession(.until(minuteOfDay: -60), startedAt: noon, calendar: sydney).deadline == at(25, 23, 0))
}

@Test func keepAwakeUntilATimeSkippedByDaylightSavingIsTheFirstTimeAfterTheGap() {
    // 02:30 doesn't exist on 4 Oct 2026 in Sydney; the clock jumps from 02:00 to 03:00.
    let deadline = KeepAwakeSession.nextOccurrence(ofMinute: 2 * 60 + 30, after: at(4, 1, 0, month: 10), calendar: sydney)
    #expect(deadline == at(4, 3, 0, month: 10))
    // An hour of wall clock that is really an hour of time: 01:00 → 03:00 is one hour.
    #expect(deadline.timeIntervalSince(at(4, 1, 0, month: 10)) == 3600)
}

// MARK: Policy

@Test func keepAwakeStartHoldsTheChosenScope() {
    var policy = KeepAwakePolicy(options: KeepAwakeOptions(scope: .display))
    #expect(policy.state == .off)
    #expect(policy.start(.indefinitely, conditions(), calendar: sydney) == .started)
    #expect(policy.state == .holding(.display))
    #expect(policy.session?.request == .indefinitely)
    #expect(policy.nextCheck == nil)
    #expect(KeepAwakeScope.display.assertionType == "PreventUserIdleDisplaySleep")
    #expect(KeepAwakeScope.system.assertionType == "PreventUserIdleSystemSleep")
}

@Test func keepAwakeStopEndsTheSessionOnce() {
    var policy = KeepAwakePolicy()
    #expect(policy.stop() == nil)                       // nothing to stop
    policy.start(.minutes(30), conditions())
    #expect(policy.stop() == .stopped)
    #expect(policy.state == .off)
    #expect(policy.session == nil)
    #expect(policy.nextCheck == nil)
    #expect(policy.stop() == nil)
    #expect(policy.update(conditions()) == nil)         // at rest, updates do nothing
}

@Test func keepAwakeTimedSessionExpiresAtItsDeadline() {
    var policy = KeepAwakePolicy()
    policy.start(.minutes(15), conditions())
    #expect(policy.nextCheck == noon.addingTimeInterval(900))
    #expect(policy.update(conditions(noon.addingTimeInterval(899))) == nil)
    #expect(policy.state == .holding(.system))
    #expect(policy.update(conditions(noon.addingTimeInterval(900))) == .ended(.expired))
    #expect(policy.state == .off)
    #expect(policy.session == nil)
    #expect(policy.nextCheck == nil)
}

@Test func keepAwakeAppSessionEndsWhenTheAppQuits() {
    var policy = KeepAwakePolicy()
    #expect(policy.start(.whileRunning(parsec), conditions()) == .started)
    #expect(policy.update(conditions(noon.addingTimeInterval(7200))) == nil)   // no deadline
    #expect(policy.update(conditions(appRunning: false)) == .ended(.appQuit))
    #expect(policy.state == .off)
}

@Test func keepAwakeAppRunningIsIgnoredWithoutAnApp() {
    var policy = KeepAwakePolicy()
    policy.start(.indefinitely, conditions(appRunning: false))
    #expect(policy.state == .holding(.system))
    #expect(policy.update(conditions(appRunning: false)) == nil)
}

@Test func keepAwakeCannotStartWaitingOnAnAppThatAlreadyQuit() {
    var policy = KeepAwakePolicy()
    #expect(policy.start(.whileRunning(parsec), conditions(appRunning: false)) == .ended(.appQuit))
    #expect(policy.state == .off)
    #expect(policy.session == nil)
}

@Test func keepAwakeOnlyOnPowerPausesOnBatteryAndResumes() {
    var policy = KeepAwakePolicy(options: KeepAwakeOptions(onlyOnPower: true))
    policy.start(.minutes(60), conditions())
    #expect(policy.state == .holding(.system))
    #expect(policy.update(conditions(battery: true)) == .paused)
    #expect(policy.state == .paused)
    #expect(policy.update(conditions(battery: true)) == nil)              // no repeat
    #expect(policy.update(conditions(noon.addingTimeInterval(60))) == .resumed)
    #expect(policy.state == .holding(.system))
    #expect(policy.update(conditions()) == nil)
}

@Test func keepAwakeBatteryDoesNothingWithoutOnlyOnPower() {
    var policy = KeepAwakePolicy()
    policy.start(.indefinitely, conditions(battery: true))
    #expect(policy.state == .holding(.system))
    #expect(policy.update(conditions(battery: true)) == nil)
}

@Test func keepAwakeStartOnBatteryStartsPaused() {
    var policy = KeepAwakePolicy(options: KeepAwakeOptions(onlyOnPower: true))
    #expect(policy.start(.indefinitely, conditions(battery: true)) == .started)
    #expect(policy.state == .paused)
    #expect(policy.session != nil)
    #expect(policy.state.hasSession)
}

@Test func keepAwakePausedSessionStillExpiresAndStillEndsWithItsApp() {
    var policy = KeepAwakePolicy(options: KeepAwakeOptions(onlyOnPower: true))
    policy.start(.minutes(30), conditions(battery: true))
    #expect(policy.update(conditions(noon.addingTimeInterval(1800), battery: true)) == .ended(.expired))

    policy.start(.whileRunning(parsec), conditions(battery: true))
    #expect(policy.update(conditions(battery: true, appRunning: false)) == .ended(.appQuit))
}

@Test func keepAwakeStartReplacesTheRunningSession() {
    var policy = KeepAwakePolicy()
    policy.start(.minutes(15), conditions())
    let later = noon.addingTimeInterval(300)
    #expect(policy.start(.minutes(120), conditions(later)) == .started)
    #expect(policy.nextCheck == later.addingTimeInterval(7200))
    #expect(policy.session?.started == later)
}

@Test func keepAwakeOptionsApplyToTheRunningSession() {
    var policy = KeepAwakePolicy()
    policy.start(.indefinitely, conditions(battery: true))
    // A scope change is no event, just another assertion.
    #expect(policy.setOptions(KeepAwakeOptions(scope: .display), conditions(battery: true)) == nil)
    #expect(policy.state == .holding(.display))
    // Turning "only on power" on while on battery pauses; off again resumes.
    #expect(policy.setOptions(KeepAwakeOptions(scope: .display, onlyOnPower: true), conditions(battery: true)) == .paused)
    #expect(policy.setOptions(KeepAwakeOptions(scope: .system), conditions(battery: true)) == .resumed)
    #expect(policy.state == .holding(.system))
    // With no session the options are just remembered.
    policy.stop()
    #expect(policy.setOptions(KeepAwakeOptions(scope: .display), conditions()) == nil)
    #expect(policy.options.scope == .display)
    #expect(policy.state == .off)
}

// MARK: Time zones

private func zone(_ identifier: String) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: identifier)!
    return calendar
}

@Test func keepAwakeOnlyAnUntilSessionRemembersItsZone() {
    #expect(KeepAwakeSession(.until(minuteOfDay: 18 * 60), startedAt: noon, calendar: sydney).timeZone == sydney.timeZone)
    #expect(KeepAwakeSession(.minutes(60), startedAt: noon, calendar: sydney).timeZone == nil)
    #expect(KeepAwakeSession(.indefinitely, startedAt: noon, calendar: sydney).timeZone == nil)
    #expect(KeepAwakeSession(.whileRunning(parsec), startedAt: noon, calendar: sydney).timeZone == nil)
}

@Test func keepAwakeUntilFollowsTheClockIntoANewZone() {
    // "Until 18:00" started at noon in Sydney (UTC+10 in September); the Mac moves to Perth
    // (UTC+8), where it is 10:00. It now ends at 18:00 Perth time, two hours later than before.
    let session = KeepAwakeSession(.until(minuteOfDay: 18 * 60), startedAt: noon, calendar: sydney)
    let perth = zone("Australia/Perth")
    let moved = session.rezoned(to: perth)
    #expect(moved.deadline == at(25, 20, 0))
    #expect(perth.dateComponents([.day, .hour, .minute], from: moved.deadline!) == DateComponents(day: 25, hour: 18, minute: 0))
    #expect(moved.timeZone == perth.timeZone)
    #expect(moved.started == session.started)
    #expect(moved.request == session.request)
    // Moving again, back to Sydney, restores the original deadline.
    #expect(moved.rezoned(to: sydney).deadline == session.deadline)
}

@Test func keepAwakeUntilOnTheSameCalendarDayNotTheNextOccurrence() {
    // "Until 18:00 tomorrow" (started after 18:00) stays on that day in the new zone.
    let session = KeepAwakeSession(.until(minuteOfDay: 18 * 60), startedAt: at(25, 19, 0), calendar: sydney)
    #expect(session.deadline == at(26, 18, 0))
    let moved = session.rezoned(to: zone("Pacific/Auckland"))    // UTC+12 in September
    #expect(moved.deadline == at(26, 16, 0))
}

@Test func keepAwakeRezoneEndsAnUntilSessionWhoseTimeHasComeOnTheNewClock() {
    var policy = KeepAwakePolicy()
    policy.start(.until(minuteOfDay: 18 * 60), conditions(at(25, 17, 0)), calendar: sydney)
    // At 17:30 Sydney the Mac moves to Auckland, where it is already 19:30: 18:00 there has passed.
    #expect(policy.rezone(conditions(at(25, 17, 30)), calendar: zone("Pacific/Auckland")) == .ended(.expired))
    #expect(policy.state == .off)
    #expect(policy.session == nil)
}

@Test func keepAwakeRezoneMovesTheNextCheckAndKeepsHolding() {
    var policy = KeepAwakePolicy()
    policy.start(.until(minuteOfDay: 18 * 60), conditions(), calendar: sydney)
    #expect(policy.rezone(conditions(noon.addingTimeInterval(60)), calendar: zone("Australia/Perth")) == nil)
    #expect(policy.state == .holding(.system))
    #expect(policy.nextCheck == at(25, 20, 0))
}

@Test func keepAwakeRezoneLeavesOtherSessionsAlone() {
    let perth = zone("Australia/Perth")
    for request in [KeepAwakeRequest.minutes(60), .indefinitely, .whileRunning(parsec)] {
        let session = KeepAwakeSession(request, startedAt: noon, calendar: sydney)
        #expect(session.rezoned(to: perth) == session)
    }
    // The same zone changes nothing either.
    let until = KeepAwakeSession(.until(minuteOfDay: 18 * 60), startedAt: noon, calendar: sydney)
    #expect(until.rezoned(to: sydney) == until)
    // No session: nothing to move.
    var policy = KeepAwakePolicy()
    #expect(policy.rezone(conditions(), calendar: perth) == nil)
    #expect(policy.state == .off)
}

@Test func keepAwakeTimerLeewayIsTwoPercentWithinBounds() {
    #expect(KeepAwakePolicy.timerLeeway(forRemaining: 10) == 1)
    #expect(KeepAwakePolicy.timerLeeway(forRemaining: 900) == 18)
    #expect(KeepAwakePolicy.timerLeeway(forRemaining: 3600) == 30)
    #expect(KeepAwakePolicy.timerLeeway(forRemaining: 0) == 1)
}

// MARK: Settings

@Test func keepAwakeChoiceStorageRoundTrips() {
    for choice in KeepAwakeChoice.all {
        #expect(KeepAwakeChoice(storageString: choice.storageString) == choice)
    }
    #expect(KeepAwakeChoice.minutes(60).storageString == "60")
    #expect(KeepAwakeChoice(storageString: "45") == nil)              // not a preset
    #expect(KeepAwakeChoice(storageString: "forever") == nil)
    #expect(KeepAwakeChoice.all.count == 8)
}

@Test func keepAwakeSettingsClampAndBuildRequests() {
    var settings = KeepAwakeSettings(customMinutes: 0, untilMinuteOfDay: 1500)
    #expect(settings.customMinutes == 1)
    #expect(settings.untilMinuteOfDay == 60)
    settings.customMinutes = 5000
    #expect(settings.customMinutes == 1440)
    settings.untilMinuteOfDay = -30
    #expect(settings.untilMinuteOfDay == 1410)
    #expect(settings.request(for: .custom) == .minutes(1440))
    #expect(settings.request(for: .until) == .until(minuteOfDay: 1410))
    #expect(settings.request(for: .minutes(30)) == .minutes(30))
    #expect(settings.shortcutRequest == .indefinitely)
    settings.customMinutes = 60
    #expect(settings.customIsPreset)
}

@Test func keepAwakeSettingsStoreDefaultsAndRoundTrip() {
    let memory = InMemoryStore()
    let store = KeepAwakeSettingsStore(store: memory)
    #expect(store.load() == KeepAwakeSettings())
    #expect(store.load().options == KeepAwakeOptions(scope: .system, onlyOnPower: false))
    #expect(store.load().customMinutes == 90)
    #expect(store.load().untilMinuteOfDay == 18 * 60)

    let saved = KeepAwakeSettings(options: KeepAwakeOptions(scope: .display, onlyOnPower: true),
                                  shortcutChoice: .minutes(120), customMinutes: 45, untilMinuteOfDay: 17 * 60 + 30)
    store.save(saved)
    #expect(store.load() == saved)
    #expect(memory.strings["keep-awake.scope"] == "display")
    #expect(memory.strings["keep-awake.shortcutStarts"] == "120")

    let updated = store.update { $0.options.scope = .system }
    #expect(updated.options.scope == .system)
    #expect(store.load().options.scope == .system)
}

@Test func keepAwakeSettingsStoreIgnoresUnreadableValues() {
    let memory = InMemoryStore()
    memory.strings["keep-awake.scope"] = "everything"
    memory.strings["keep-awake.shortcutStarts"] = "45"
    memory.floats["keep-awake.customMinutes"] = .nan
    memory.floats["keep-awake.untilMinute"] = 99_999
    let settings = KeepAwakeSettingsStore(store: memory).load()
    #expect(settings.options.scope == .system)
    #expect(settings.shortcutChoice == .indefinitely)
    #expect(settings.customMinutes == 90)
    #expect(settings.untilMinuteOfDay == 99_999 % 1440)
}

// MARK: Words

@Test func keepAwakeDurationsReadNaturally() {
    #expect(KeepAwakeText.duration(minutes: 1) == "1 minute")
    #expect(KeepAwakeText.duration(minutes: 15) == "15 minutes")
    #expect(KeepAwakeText.duration(minutes: 60) == "1 hour")
    #expect(KeepAwakeText.duration(minutes: 240) == "4 hours")
    #expect(KeepAwakeText.duration(minutes: 90) == "1 hour 30 minutes")
    #expect(KeepAwakeText.duration(minutes: 61) == "1 hour 1 minute")
}

@Test func keepAwakeTimeLeftRoundsUpToTheMinute() {
    #expect(KeepAwakeText.remaining(3600) == "1 h")
    #expect(KeepAwakeText.remaining(3599) == "1 h")
    #expect(KeepAwakeText.remaining(2821) == "48 min")
    #expect(KeepAwakeText.remaining(3900) == "1 h 5 min")
    #expect(KeepAwakeText.remaining(20) == "1 min")
    #expect(KeepAwakeText.remaining(0) == "1 min")
}

@Test func keepAwakeMenuTitles() {
    let title = { (request: KeepAwakeRequest) in KeepAwakeText.title(request, now: noon, calendar: sydney, time: hhmm) }
    #expect(title(.indefinitely) == "Indefinitely")
    #expect(title(.minutes(30)) == "For 30 minutes")
    #expect(title(.minutes(90)) == "For 1 hour 30 minutes")
    #expect(title(.until(minuteOfDay: 18 * 60)) == "Until 18:00")
    #expect(title(.until(minuteOfDay: 9 * 60)) == "Until 09:00 tomorrow")
    #expect(title(.whileRunning(parsec)) == "While Parsec is running")
}

@Test func keepAwakeStatusLines() {
    let status = { (request: KeepAwakeRequest, state: KeepAwakeState, now: Date) in
        KeepAwakeText.status(KeepAwakeSession(request, startedAt: noon, calendar: sydney), state: state,
                             now: now, calendar: sydney, time: hhmm)
    }
    let later = noon.addingTimeInterval(13 * 60)
    #expect(status(.minutes(60), .holding(.system), later) == "Keeping awake · 47 min left, until 13:00")
    #expect(status(.until(minuteOfDay: 18 * 60), .holding(.system), later) == "Keeping awake until 18:00 · 5 h 47 min left")
    #expect(status(.until(minuteOfDay: 9 * 60), .holding(.display), noon) == "Keeping awake until 09:00 tomorrow · 21 h left")
    #expect(status(.indefinitely, .holding(.system), later) == "Keeping awake until you stop it")
    #expect(status(.whileRunning(parsec), .holding(.system), later) == "Keeping awake while Parsec is running")
    #expect(status(.minutes(60), .paused, later) == "Paused on battery · resumes on power · 47 min left")
    #expect(status(.indefinitely, .paused, later) == "Paused on battery · resumes on power")
    #expect(status(.whileRunning(parsec), .paused, later) == "Paused on battery · resumes on power · ends when Parsec quits")
}

@Test func keepAwakeAssertionName() {
    let hour = KeepAwakeSession(.minutes(60), startedAt: noon, calendar: sydney)
    #expect(KeepAwakeText.assertionName(hour, calendar: sydney, time: hhmm) == "Tinker Keep Awake: for 1 hour, until 13:00")
    let late = KeepAwakeSession(.minutes(120), startedAt: at(25, 23, 30), calendar: sydney)
    #expect(KeepAwakeText.assertionName(late, calendar: sydney, time: hhmm) == "Tinker Keep Awake: for 2 hours, until 01:30 tomorrow")
    let until = KeepAwakeSession(.until(minuteOfDay: 18 * 60), startedAt: noon, calendar: sydney)
    #expect(KeepAwakeText.assertionName(until, calendar: sydney, time: hhmm) == "Tinker Keep Awake: until 18:00")
    let forever = KeepAwakeSession(.indefinitely, startedAt: noon)
    #expect(KeepAwakeText.assertionName(forever, calendar: sydney, time: hhmm) == "Tinker Keep Awake: until you stop it")
    let app = KeepAwakeSession(.whileRunning(parsec), startedAt: noon)
    #expect(KeepAwakeText.assertionName(app, calendar: sydney, time: hhmm) == "Tinker Keep Awake: while Parsec is running")
    // pmset prints a name holding a narrow no-break space (en_AU's "1:00\u{202F}pm") as "".
    let narrow = KeepAwakeText.assertionName(hour, calendar: sydney, time: { _ in "1:00\u{202F}pm" })
    #expect(narrow == "Tinker Keep Awake: for 1 hour, until 1:00 pm")
    let ascii = narrow.unicodeScalars.allSatisfy { $0.isASCII }
    #expect(ascii)
    // IOKit caps a name at 128 characters.
    let long = KeepAwakeApp(name: String(repeating: "x", count: 300), bundleID: nil, pid: 1)
    let name = KeepAwakeText.assertionName(KeepAwakeSession(.whileRunning(long), startedAt: noon), calendar: sydney, time: hhmm)
    #expect(name.count == 128)
    #expect(name.hasSuffix("..."))
}

@Test func keepAwakeHUDForEachEvent() {
    let hud = { (event: KeepAwakeEvent, request: KeepAwakeRequest?, state: KeepAwakeState) in
        KeepAwakeText.hud(for: event, session: request.map { KeepAwakeSession($0, startedAt: noon, calendar: sydney) },
                          state: state, calendar: sydney, time: hhmm)
    }
    #expect(hud(.started, .minutes(60), .holding(.system))
        == .init(symbol: "cup.and.saucer.fill", title: "Keeping Awake", subtitle: "For 1 hour · until 13:00"))
    #expect(hud(.started, .indefinitely, .holding(.display)).subtitle == "Until you stop it")
    #expect(hud(.started, .until(minuteOfDay: 18 * 60), .holding(.system)).subtitle == "Until 18:00")
    #expect(hud(.started, .whileRunning(parsec), .holding(.system)).subtitle == "While Parsec is running")
    #expect(hud(.started, .indefinitely, .paused)
        == .init(symbol: "powerplug", title: "Keep Awake Paused", subtitle: "On battery · starts when you plug in"))
    #expect(hud(.stopped, .indefinitely, .off).title == "Keep Awake Off")
    #expect(hud(.paused, .indefinitely, .paused).subtitle == "On battery · resumes on power")
    #expect(hud(.resumed, .indefinitely, .holding(.system)).subtitle == "Back on power")
    #expect(hud(.ended(.expired), .minutes(15), .off).subtitle == "Time's up · the Mac can sleep again")
    #expect(hud(.ended(.appQuit), .whileRunning(parsec), .off).subtitle == "Parsec quit")
    #expect(hud(.ended(.appQuit), nil, .off).subtitle == "The app quit")
}

@Test func keepAwakeAppMatchesByBundleIDElsePID() {
    #expect(parsec.matches(bundleID: "tv.parsec.www", pid: 1))
    #expect(!parsec.matches(bundleID: "com.other", pid: 812))
    let bare = KeepAwakeApp(name: "tool", bundleID: nil, pid: 42)
    #expect(bare.matches(bundleID: nil, pid: 42))
    #expect(!bare.matches(bundleID: nil, pid: 43))
}

@Test func keepAwakeMenuStatusRow() {
    let row = { (request: KeepAwakeRequest, state: KeepAwakeState) in
        KeepAwakeText.menuStatus(KeepAwakeSession(request, startedAt: noon, calendar: sydney), state: state,
                                 now: noon, calendar: sydney, time: hhmm)
    }
    #expect(row(.minutes(60), .holding(.system)) == "Awake until 13:00 — click to stop")
    #expect(row(.until(minuteOfDay: 9 * 60), .holding(.display)) == "Awake until 09:00 tomorrow — click to stop")
    #expect(row(.indefinitely, .holding(.system)) == "Awake indefinitely — click to stop")
    #expect(row(.whileRunning(parsec), .holding(.system)) == "Awake while Parsec is running — click to stop")
    #expect(row(.minutes(60), .paused) == "Keep Awake paused on battery — click to stop")
}

// MARK: Resuming after a relaunch

/// A session started at noon, written down as the relaunch will find it.
private func saved(_ request: KeepAwakeRequest, startedAt start: Date = noon) -> KeepAwakeSavedSession {
    KeepAwakeSavedSession(KeepAwakeSession(request, startedAt: start, calendar: sydney))
}

private func restored(_ record: KeepAwakeSavedSession, at now: Date, options: KeepAwakeOptions = KeepAwakeOptions(),
                      battery: Bool = false, appRunning: Bool = true,
                      calendar: Calendar = sydney) -> KeepAwakePolicy? {
    var policy = KeepAwakePolicy(options: options)
    return policy.restore(record, conditions(now, battery: battery, appRunning: appRunning), calendar: calendar) ? policy : nil
}

@Test func keepAwakeTimedSessionResumesWithTheTimeThatWasLeft() throws {
    let policy = try #require(restored(saved(.minutes(60)), at: noon.addingTimeInterval(20 * 60)))
    #expect(policy.state == .holding(.system))
    #expect(policy.session?.remaining(at: noon.addingTimeInterval(20 * 60)) == 2400.0)
    #expect(policy.nextCheck == noon.addingTimeInterval(3600))   // the deadline did not move
    #expect(policy.session?.started == noon)
}

@Test func keepAwakeTimedSessionNeverResumesLongerThanItWas() throws {
    // The clock was set back between the runs: "now" is earlier than when the session started.
    let policy = try #require(restored(saved(.minutes(60)), at: noon.addingTimeInterval(-5 * 3600)))
    #expect(policy.session?.deadline == noon.addingTimeInterval(-5 * 3600 + 3600))
    #expect(policy.session?.started == noon.addingTimeInterval(-5 * 3600))
    // Exactly at the deadline it is over.
    #expect(restored(saved(.minutes(60)), at: noon.addingTimeInterval(3600)) == nil)
}

@Test func keepAwakeExpiredSessionIsDroppedSilently() {
    var policy = KeepAwakePolicy()
    let resumed = policy.restore(saved(.minutes(15)), conditions(noon.addingTimeInterval(16 * 60)), calendar: sydney)
    #expect(!resumed)
    #expect(policy.session == nil)
    #expect(policy.state == .off)
    #expect(restored(saved(.until(minuteOfDay: 18 * 60)), at: at(25, 18, 1)) == nil)
}

@Test func keepAwakeUntilResumesOnlyWhileTheTimeIsStillAhead() throws {
    let record = saved(.until(minuteOfDay: 18 * 60))
    let policy = try #require(restored(record, at: at(25, 15, 0)))
    #expect(policy.session?.deadline == at(25, 18, 0))
    #expect(policy.session?.request == .until(minuteOfDay: 18 * 60))
    #expect(restored(record, at: at(25, 18, 0)) == nil)
    // A deadline more than a day away means the clock was set back: not trusted.
    #expect(restored(record, at: at(23, 12, 0)) == nil)
}

@Test func keepAwakeUntilNeverResumesLongerThanItWas() throws {
    // Started at noon until 18:00 (six hours), then the clock was set back three hours: it gets
    // the six hours it had, not nine.
    let policy = try #require(restored(saved(.until(minuteOfDay: 18 * 60)), at: at(25, 9, 0)))
    #expect(policy.session?.deadline == at(25, 15, 0))
}

@Test func keepAwakeUntilFollowsATimeZoneChangeMadeWhileTinkerWasNotRunning() throws {
    var perth = Calendar(identifier: .gregorian)
    perth.timeZone = TimeZone(identifier: "Australia/Perth")!   // UTC+8, behind Sydney's UTC+10 in September
    let record = saved(.until(minuteOfDay: 18 * 60))            // 18:00 Sydney, which is 16:00 in Perth
    // At 15:30 Perth time the session is still going, and its time is now 18:00 on Perth's clock.
    let now = perth.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 15, minute: 30))!
    let policy = try #require(restored(record, at: now, calendar: perth))
    #expect(policy.session?.deadline == perth.date(from: DateComponents(year: 2026, month: 9, day: 25, hour: 18)))
    #expect(policy.session?.timeZone == perth.timeZone)
}

@Test func keepAwakeAppSessionResumesOnlyIfTheAppStillRuns() throws {
    let record = saved(.whileRunning(parsec))
    let policy = try #require(restored(record, at: noon.addingTimeInterval(600), appRunning: true))
    #expect(policy.session?.app?.bundleID == "tv.parsec.www")
    #expect(restored(record, at: noon.addingTimeInterval(600), appRunning: false) == nil)
    // Found again by bundle ID, so a relaunched app with a new pid counts; one known only by pid
    // cannot be found again at all.
    let bare = saved(.whileRunning(KeepAwakeApp(name: "tool", bundleID: nil, pid: 42)))
    #expect(restored(bare, at: noon, appRunning: true) == nil)
}

@Test func keepAwakeIndefiniteSessionResumes() throws {
    let policy = try #require(restored(saved(.indefinitely), at: noon.addingTimeInterval(9 * 3600)))
    #expect(policy.state == .holding(.system))
    #expect(policy.nextCheck == nil)
}

@Test func keepAwakeResumedSessionObeysTheStandingOptions() throws {
    let battery = try #require(restored(saved(.indefinitely), at: noon,
                                        options: KeepAwakeOptions(scope: .display, onlyOnPower: true), battery: true))
    #expect(battery.state == .paused)   // resumed, but waiting for power, as before the quit
    let display = try #require(restored(saved(.indefinitely), at: noon, options: KeepAwakeOptions(scope: .display)))
    #expect(display.state == .holding(.display))
}

@Test func keepAwakeRestoreLeavesARunningSessionAlone() {
    var policy = KeepAwakePolicy()
    policy.start(.indefinitely, conditions())
    let resumed = policy.restore(saved(.minutes(30)), conditions(), calendar: sydney)
    #expect(!resumed)
    #expect(policy.session?.request == .indefinitely)
}

@Test func keepAwakeSavedSessionRoundTripsThroughTheStore() throws {
    let sessions = KeepAwakeSessionStore(store: InMemoryStore())
    #expect(sessions.load() == nil)
    for request: KeepAwakeRequest in [.indefinitely, .minutes(45), .until(minuteOfDay: 1080), .whileRunning(parsec)] {
        let session = KeepAwakeSession(request, startedAt: noon, calendar: sydney)
        sessions.save(session)
        let back = try #require(sessions.load())
        #expect(back.request == request)
        #expect(KeepAwakeSession.restored(from: back, now: noon, calendar: sydney)?.deadline == session.deadline)
    }
    // A stopped session stays stopped: saving nil forgets it.
    sessions.save(nil)
    #expect(sessions.load() == nil)
}

@Test func keepAwakeUnreadableSavedSessionIsIgnored() {
    let backing = InMemoryStore()
    let sessions = KeepAwakeSessionStore(store: backing)
    backing.strings["keep-awake.session"] = "not json"
    #expect(sessions.load() == nil)
    backing.strings["keep-awake.session"] = #"{"kind":"warp","started":0}"#
    let record = sessions.load()
    #expect(record?.request == nil)
    #expect(record.flatMap { KeepAwakeSession.restored(from: $0, now: noon) } == nil)
    // Incomplete: a timed session with no deadline cannot say when it ends.
    var halfway = saved(.minutes(30))
    halfway.deadline = nil
    #expect(restored(halfway, at: noon) == nil)
}
