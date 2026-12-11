import Foundation

// MARK: - What a session holds and how it ends

/// Which idle sleep Keep Awake holds off. Each maps to one IOKit power assertion, so a session
/// holds exactly one.
public enum KeepAwakeScope: String, CaseIterable, Sendable {
    /// The Mac stays awake; the display may still dim and turn off.
    case system
    /// The display stays on as well. Holding off display sleep also holds off idle system sleep,
    /// so this one assertion covers both.
    case display

    /// The assertion type to create: the value of `kIOPMAssertPreventUserIdleSystemSleep` or
    /// `kIOPMAssertPreventUserIdleDisplaySleep`, and what `pmset -g assertions` prints.
    public var assertionType: String {
        switch self {
        case .system: return "PreventUserIdleSystemSleep"
        case .display: return "PreventUserIdleDisplaySleep"
        }
    }
}

/// An app a session lasts as long as. Instances are matched by bundle ID, so a second copy of the
/// app keeps the session going; an app without one (rare for a regular app) is matched by pid.
public struct KeepAwakeApp: Hashable, Sendable {
    public let name: String
    public let bundleID: String?
    public let pid: Int32

    public init(name: String, bundleID: String?, pid: Int32) {
        self.name = name; self.bundleID = bundleID; self.pid = pid
    }

    /// Whether a running app is this one: the same bundle ID, or the same pid when it has none.
    public func matches(bundleID other: String?, pid otherPID: Int32) -> Bool {
        if let bundleID { return bundleID == other }
        return pid == otherPID
    }
}

/// What the user started, which decides how the session ends on its own.
public enum KeepAwakeRequest: Hashable, Sendable {
    /// Until stopped.
    case indefinitely
    /// For this many minutes (clamped to `KeepAwakeSettings.minutesRange`).
    case minutes(Int)
    /// Until the next time the wall clock reads this minute of the day (0 is midnight, 1080 is
    /// 18:00): later today, or tomorrow if that time has passed. Resolved when the session starts
    /// to a moment on the clock, which ends it even if the clock is set meanwhile; a time-zone
    /// change moves it to that time on the new zone's clock.
    case until(minuteOfDay: Int)
    /// Until the app quits.
    case whileRunning(KeepAwakeApp)
}

/// One keep-awake session, from start to its end. The deadline is a moment on the clock, fixed
/// when it starts: a timed session keeps counting down while it is paused on battery, and ends
/// when the clock reaches it even if the clock was set meanwhile. Only a time-zone change moves
/// it, and only an `until` one (`rezoned(to:)`).
public struct KeepAwakeSession: Hashable, Sendable {
    public let request: KeepAwakeRequest
    public let started: Date
    /// When a timed session ends on its own; nil for one that ends by a stop or an app quitting.
    public let deadline: Date?
    /// The zone whose clock an `until` deadline was read on: the calendar's when the session
    /// started, or when it was last rezoned. Nil for the other kinds, which have no time of day.
    public let timeZone: TimeZone?

    public init(_ request: KeepAwakeRequest, startedAt now: Date, calendar: Calendar = .current) {
        self.request = request
        started = now
        switch request {
        case .indefinitely, .whileRunning:
            deadline = nil
            timeZone = nil
        case .minutes(let minutes):
            deadline = now.addingTimeInterval(TimeInterval(KeepAwakeSettings.clampMinutes(minutes)) * 60)
            timeZone = nil
        case .until(let minuteOfDay):
            deadline = Self.nextOccurrence(ofMinute: minuteOfDay, after: now, calendar: calendar)
            timeZone = calendar.timeZone
        }
    }

    private init(request: KeepAwakeRequest, started: Date, deadline: Date?, timeZone: TimeZone?) {
        self.request = request
        self.started = started
        self.deadline = deadline
        self.timeZone = timeZone
    }

    /// The session after the Mac moves to `calendar`'s time zone. "Until 18:00" follows the clock
    /// the user reads: the deadline becomes 18:00 on the same calendar day in the new zone, which
    /// may be later, or already past (the session then ends when next asked). Not "the next 18:00",
    /// which would keep a Mac whose clock already reads 19:30 awake for another day. Every other
    /// session is returned as it is: a duration is a length of time, not a time of day.
    public func rezoned(to calendar: Calendar) -> KeepAwakeSession {
        guard case .until = request, let timeZone, let old = deadline, calendar.timeZone != timeZone else {
            return self
        }
        var before = calendar
        before.timeZone = timeZone
        let wallClock = before.dateComponents([.era, .year, .month, .day, .hour, .minute], from: old)
        return KeepAwakeSession(request: request, started: started,
                                deadline: calendar.date(from: wallClock) ?? old, timeZone: calendar.timeZone)
    }

    /// The session a saved record describes, as of `now`, or nil when it cannot be trusted to
    /// resume. A restored session is never longer than the original: a deadline stays the moment
    /// it was (a timed one resumes with what is left), and is clamped to the request's own length,
    /// so a clock set back between the two runs cannot stretch it. Whether it is already over is
    /// left to `KeepAwakePolicy.evaluate`.
    ///
    /// - `indefinitely`: resumes as it was.
    /// - `minutes`: needs its deadline; resumes with the time left.
    /// - `until`: needs its deadline, which must be no more than a day (plus a daylight-saving
    ///   hour) away, since the clock cannot honestly have been that far back; follows a time-zone
    ///   change made while Tinker was not running, as a running session would.
    /// - `whileRunning`: needs a bundle ID to find the app again; a pid means nothing after a
    ///   relaunch (it may now be another process).
    public static func restored(from saved: KeepAwakeSavedSession, now: Date,
                                calendar: Calendar = .current) -> KeepAwakeSession? {
        guard let request = saved.request else { return nil }
        let started = min(saved.started, now)   // a start in the future is a clock that was set back
        switch request {
        case .indefinitely:
            return KeepAwakeSession(request: request, started: started, deadline: nil, timeZone: nil)
        case .whileRunning(let app):
            guard app.bundleID != nil else { return nil }
            return KeepAwakeSession(request: request, started: started, deadline: nil, timeZone: nil)
        case .minutes(let minutes):
            guard let deadline = saved.deadline else { return nil }
            let longest = TimeInterval(KeepAwakeSettings.clampMinutes(minutes)) * 60
            return KeepAwakeSession(request: request, started: started,
                                    deadline: min(deadline, now.addingTimeInterval(longest)), timeZone: nil)
        case .until:
            guard let end = saved.deadline, end.timeIntervalSince(now) <= 25 * 3600 else { return nil }
            // Never longer than the session was: its own length (start to deadline) is the most it
            // can have left, so a clock set back by a few hours cannot give an "until" session
            // those hours back (the 25-hour check above only catches a big step). Before the
            // time-zone follow below, which deliberately moves the deadline to the new clock.
            let length = max(0, end.timeIntervalSince(saved.started))
            let deadline = min(end, now.addingTimeInterval(length))
            let zone = saved.timeZoneID.flatMap(TimeZone.init(identifier:)) ?? calendar.timeZone
            return KeepAwakeSession(request: request, started: started, deadline: deadline, timeZone: zone)
                .rezoned(to: calendar)
        }
    }

    /// The app the session waits on, if it was started as `whileRunning`.
    public var app: KeepAwakeApp? {
        if case .whileRunning(let app) = request { return app }
        return nil
    }

    /// Seconds left, never negative; nil for a session with no deadline.
    public func remaining(at now: Date) -> TimeInterval? {
        deadline.map { max(0, $0.timeIntervalSince(now)) }
    }

    /// The first moment strictly after `now` when the clock reads `minuteOfDay` (taken modulo a
    /// day). A time skipped by a daylight-saving jump resolves to the first time after the gap.
    public static func nextOccurrence(ofMinute minuteOfDay: Int, after now: Date, calendar: Calendar) -> Date {
        let minute = ((minuteOfDay % 1440) + 1440) % 1440
        let components = DateComponents(hour: minute / 60, minute: minute % 60, second: 0)
        return calendar.nextDate(after: now, matching: components, matchingPolicy: .nextTime)
            ?? now.addingTimeInterval(24 * 3600)
    }
}

// MARK: - The state machine

/// What the world looks like when the policy is asked. The app reads it fresh each time.
public struct KeepAwakeConditions: Equatable, Sendable {
    public var now: Date
    /// Running on battery (or a UPS) rather than an adapter or wall power.
    public var onBattery: Bool
    /// Whether the session's app still runs. Ignored unless the session waits on an app.
    public var appRunning: Bool

    public init(now: Date, onBattery: Bool = false, appRunning: Bool = true) {
        self.now = now; self.onBattery = onBattery; self.appRunning = appRunning
    }
}

/// The user's standing choices, which apply to whatever session is running.
public struct KeepAwakeOptions: Equatable, Sendable {
    public var scope: KeepAwakeScope
    /// Hold only on wall power: on battery the session pauses (no assertion) and picks up again
    /// when the adapter is plugged back in.
    public var onlyOnPower: Bool

    public init(scope: KeepAwakeScope = .system, onlyOnPower: Bool = false) {
        self.scope = scope; self.onlyOnPower = onlyOnPower
    }
}

public enum KeepAwakeState: Equatable, Sendable {
    /// No session; nothing is held.
    case off
    /// A session holding this scope's assertion.
    case holding(KeepAwakeScope)
    /// A session waiting for wall power; nothing is held meanwhile.
    case paused

    /// True while a session exists, held or paused.
    public var hasSession: Bool { self != .off }
}

/// Why a session ended by itself.
public enum KeepAwakeEnd: Equatable, Sendable {
    case expired
    case appQuit
}

/// What a change did, for feedback. A scope change while holding is no event: the session goes
/// on, just under the other assertion.
public enum KeepAwakeEvent: Equatable, Sendable {
    case started
    case stopped
    case paused
    case resumed
    case ended(KeepAwakeEnd)
}

/// Keep Awake's decisions, free of IOKit and timers: given the session, the options and the
/// current conditions, whether to hold an assertion and which one. The app layer holds an
/// assertion exactly while `state` is `.holding`, re-asks with fresh conditions whenever one could
/// have changed (the deadline passing, the app quitting, the power source switching, a wake), and
/// arms one timer for `nextCheck`.
///
/// Every mutating call returns the event it caused, if any. A session that ends (expired, app
/// gone) is dropped at once, so `state` is `.off` whenever `session` is nil.
public struct KeepAwakePolicy: Equatable, Sendable {
    public private(set) var session: KeepAwakeSession?
    public private(set) var options: KeepAwakeOptions
    public private(set) var state: KeepAwakeState = .off

    public init(options: KeepAwakeOptions = KeepAwakeOptions()) {
        self.options = options
    }

    /// When the policy must be asked again even if nothing else changes: the running session's
    /// deadline. Nil at rest and for sessions with no deadline.
    public var nextCheck: Date? { session?.deadline }

    /// Starts `request`, replacing any running session. Returns `.started`, or `.ended` when it
    /// cannot even begin (its app has already quit, or its time has already passed).
    @discardableResult
    public mutating func start(_ request: KeepAwakeRequest, _ conditions: KeepAwakeConditions,
                               calendar: Calendar = .current) -> KeepAwakeEvent? {
        let session = KeepAwakeSession(request, startedAt: conditions.now, calendar: calendar)
        let (next, end) = Self.evaluate(session, options: options, conditions: conditions)
        if let end {
            self.session = nil
            state = .off
            return .ended(end)
        }
        self.session = session
        state = next
        return .started
    }

    /// Picks a session saved by an earlier run back up, if it is still valid (see
    /// `KeepAwakeSession.restored`). Returns whether it resumed. One that has run out, whose app is
    /// gone, or that cannot be trusted is dropped without an event: nobody asked for it this
    /// time, so there is nothing to announce. Does nothing while a session is already running.
    @discardableResult
    public mutating func restore(_ saved: KeepAwakeSavedSession, _ conditions: KeepAwakeConditions,
                                 calendar: Calendar = .current) -> Bool {
        guard session == nil,
              let restored = KeepAwakeSession.restored(from: saved, now: conditions.now, calendar: calendar) else {
            return false
        }
        let (next, end) = Self.evaluate(restored, options: options, conditions: conditions)
        guard end == nil else { return false }
        session = restored
        state = next
        return true
    }

    /// Ends the session at the user's request. Nil if there was none.
    @discardableResult
    public mutating func stop() -> KeepAwakeEvent? {
        guard session != nil else { return nil }
        session = nil
        state = .off
        return .stopped
    }

    /// Re-decides with fresh conditions: ends an expired or orphaned session, and pauses or
    /// resumes on a power change.
    @discardableResult
    public mutating func update(_ conditions: KeepAwakeConditions) -> KeepAwakeEvent? {
        guard let session else { return nil }
        let (next, end) = Self.evaluate(session, options: options, conditions: conditions)
        if let end {
            self.session = nil
            state = .off
            return .ended(end)
        }
        let previous = state
        state = next
        switch (previous, next) {
        case (.holding, .paused): return .paused
        case (.paused, .holding): return .resumed
        default: return nil
        }
    }

    /// Moves the running session to a new time zone (`KeepAwakeSession.rezoned(to:)`) and
    /// re-decides: an `until` session whose time has already come on the new clock ends here.
    @discardableResult
    public mutating func rezone(_ conditions: KeepAwakeConditions, calendar: Calendar) -> KeepAwakeEvent? {
        guard let session else { return nil }
        self.session = session.rezoned(to: calendar)
        return update(conditions)
    }

    /// Applies new options to the running session (a scope change swaps the assertion; turning
    /// "only on power" off resumes a paused session).
    @discardableResult
    public mutating func setOptions(_ options: KeepAwakeOptions, _ conditions: KeepAwakeConditions) -> KeepAwakeEvent? {
        self.options = options
        return update(conditions)
    }

    /// The state `session` calls for, or why it is over. Order matters: an expired session ends
    /// even while paused, and an app that quit ends it even on battery.
    public static func evaluate(_ session: KeepAwakeSession, options: KeepAwakeOptions,
                                conditions: KeepAwakeConditions) -> (KeepAwakeState, KeepAwakeEnd?) {
        if let deadline = session.deadline, conditions.now >= deadline { return (.off, .expired) }
        if session.app != nil, !conditions.appRunning { return (.off, .appQuit) }
        if options.onlyOnPower, conditions.onBattery { return (.paused, nil) }
        return (.holding(options.scope), nil)
    }

    /// Leeway for the one deadline timer: 2% of the time left, between 1 and 30 seconds. The
    /// assertion carries its own exact timeout (released by powerd), so the timer only has to
    /// catch the state up, and a generous leeway lets it share a wakeup.
    public static func timerLeeway(forRemaining remaining: TimeInterval) -> TimeInterval {
        min(max(remaining * 0.02, 1), 30)
    }
}

// MARK: - Keeping a session across a relaunch

/// A running session as it is written down, so a relaunch can pick it up again. Plain values only
/// (no `Calendar`, no `TimeZone`), and decoded defensively: a record from some other version, or
/// one edited by hand, comes back as nil from `request` and the session is simply not restored.
/// The options (which assertion, only on power) are not part of it: they are standing choices
/// kept in `KeepAwakeSettingsStore` and apply to whatever session runs.
public struct KeepAwakeSavedSession: Codable, Equatable, Sendable {
    /// "indefinitely", "minutes", "until" or "app".
    public var kind: String
    public var minutes: Int?
    public var minuteOfDay: Int?
    public var appName: String?
    public var bundleID: String?
    public var appPID: Int32?
    /// Seconds since the reference date, as `Date` encodes them.
    public var started: Date
    public var deadline: Date?
    public var timeZoneID: String?

    public init(_ session: KeepAwakeSession) {
        started = session.started
        deadline = session.deadline
        timeZoneID = session.timeZone?.identifier
        switch session.request {
        case .indefinitely: kind = "indefinitely"
        case .minutes(let minutes): kind = "minutes"; self.minutes = minutes
        case .until(let minuteOfDay): kind = "until"; self.minuteOfDay = minuteOfDay
        case .whileRunning(let app):
            kind = "app"; appName = app.name; bundleID = app.bundleID; appPID = app.pid
        }
    }

    /// The request this record holds, nil if it is incomplete or of a kind this version doesn't know.
    public var request: KeepAwakeRequest? {
        switch kind {
        case "indefinitely": return .indefinitely
        case "minutes": return minutes.map { .minutes($0) }
        case "until": return minuteOfDay.map { .until(minuteOfDay: $0) }
        case "app":
            guard let appName else { return nil }
            return .whileRunning(KeepAwakeApp(name: appName, bundleID: bundleID, pid: appPID ?? 0))
        default: return nil
        }
    }
}

/// Keeps the running session in the `KeyValueStore` (one JSON string at `keep-awake.session`), so
/// Tinker quitting or crashing mid-session does not end it. Written when a session starts or
/// changes, cleared when it ends for any reason (stop, expiry, the app quitting) or the toy is
/// switched off; deliberately left alone when Tinker merely quits, which is the case it exists for.
public final class KeepAwakeSessionStore {
    private let store: KeyValueStore
    public init(store: KeyValueStore) { self.store = store }

    static let sessionKey = "keep-awake.session"

    /// The saved session, nil if none or if the stored text isn't one.
    public func load() -> KeepAwakeSavedSession? {
        guard let text = store.string(forKey: Self.sessionKey), let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(KeepAwakeSavedSession.self, from: data)
    }

    /// Saves `session`, or forgets the saved one when nil.
    public func save(_ session: KeepAwakeSession?) {
        guard let session,
              let data = try? JSONEncoder().encode(KeepAwakeSavedSession(session)),
              let text = String(data: data, encoding: .utf8) else {
            store.setString(nil, forKey: Self.sessionKey)
            return
        }
        store.setString(text, forKey: Self.sessionKey)
    }
}

// MARK: - Settings

/// What the shortcut (and Settings' start button) begins. The menu offers every choice at once.
public enum KeepAwakeChoice: Hashable, Sendable {
    case indefinitely
    /// One of `KeepAwakeSettings.presetMinutes`.
    case minutes(Int)
    /// `KeepAwakeSettings.customMinutes`.
    case custom
    /// `KeepAwakeSettings.untilMinuteOfDay`.
    case until

    /// "indefinitely", "custom", "until", or a preset's minutes ("60").
    public var storageString: String {
        switch self {
        case .indefinitely: return "indefinitely"
        case .minutes(let minutes): return String(minutes)
        case .custom: return "custom"
        case .until: return "until"
        }
    }

    /// Nil for anything else, including minutes that aren't a preset.
    public init?(storageString: String) {
        switch storageString {
        case "indefinitely": self = .indefinitely
        case "custom": self = .custom
        case "until": self = .until
        default:
            guard let minutes = Int(storageString), KeepAwakeSettings.presetMinutes.contains(minutes) else { return nil }
            self = .minutes(minutes)
        }
    }

    /// Every choice, in menu order.
    public static let all: [KeepAwakeChoice] =
        [.indefinitely] + KeepAwakeSettings.presetMinutes.map { .minutes($0) } + [.custom, .until]
}

public struct KeepAwakeSettings: Equatable, Sendable {
    public static let presetMinutes = [15, 30, 60, 120, 240]
    /// A custom duration runs from 1 minute to 24 hours. Longer is "indefinitely".
    public static let minutesRange = 1...(24 * 60)

    public var options: KeepAwakeOptions
    public var shortcutChoice: KeepAwakeChoice
    public var customMinutes: Int {
        didSet { customMinutes = Self.clampMinutes(customMinutes) }
    }
    /// 0..<1440; 1080 is 18:00.
    public var untilMinuteOfDay: Int {
        didSet { untilMinuteOfDay = Self.wrapMinuteOfDay(untilMinuteOfDay) }
    }

    public init(options: KeepAwakeOptions = KeepAwakeOptions(), shortcutChoice: KeepAwakeChoice = .indefinitely,
                customMinutes: Int = 90, untilMinuteOfDay: Int = 18 * 60) {
        self.options = options
        self.shortcutChoice = shortcutChoice
        self.customMinutes = Self.clampMinutes(customMinutes)
        self.untilMinuteOfDay = Self.wrapMinuteOfDay(untilMinuteOfDay)
    }

    public static func clampMinutes(_ minutes: Int) -> Int {
        min(max(minutes, minutesRange.lowerBound), minutesRange.upperBound)
    }

    public static func wrapMinuteOfDay(_ minute: Int) -> Int { ((minute % 1440) + 1440) % 1440 }

    /// The request a choice starts with these settings.
    public func request(for choice: KeepAwakeChoice) -> KeepAwakeRequest {
        switch choice {
        case .indefinitely: return .indefinitely
        case .minutes(let minutes): return .minutes(minutes)
        case .custom: return .minutes(customMinutes)
        case .until: return .until(minuteOfDay: untilMinuteOfDay)
        }
    }

    /// What the shortcut starts.
    public var shortcutRequest: KeepAwakeRequest { request(for: shortcutChoice) }

    /// True when the custom duration is also a preset, so the menu lists it only once.
    public var customIsPreset: Bool { Self.presetMinutes.contains(customMinutes) }
}

/// Persists `KeepAwakeSettings` through the `KeyValueStore` seam, under `keep-awake.*`. A missing
/// or unreadable value falls back to its default, and numbers are clamped on the way in and out.
public final class KeepAwakeSettingsStore {
    private let store: KeyValueStore
    public init(store: KeyValueStore) { self.store = store }

    static let scopeKey = "keep-awake.scope"
    static let onlyOnPowerKey = "keep-awake.onlyOnPower"
    static let shortcutKey = "keep-awake.shortcutStarts"
    static let customMinutesKey = "keep-awake.customMinutes"
    static let untilKey = "keep-awake.untilMinute"

    public func load() -> KeepAwakeSettings {
        let defaults = KeepAwakeSettings()
        let options = KeepAwakeOptions(
            scope: store.string(forKey: Self.scopeKey).flatMap(KeepAwakeScope.init(rawValue:)) ?? defaults.options.scope,
            onlyOnPower: store.bool(forKey: Self.onlyOnPowerKey) ?? defaults.options.onlyOnPower)
        return KeepAwakeSettings(
            options: options,
            shortcutChoice: store.string(forKey: Self.shortcutKey).flatMap(KeepAwakeChoice.init(storageString:))
                ?? defaults.shortcutChoice,
            customMinutes: store.float(forKey: Self.customMinutesKey).flatMap(Self.int) ?? defaults.customMinutes,
            untilMinuteOfDay: store.float(forKey: Self.untilKey).flatMap(Self.int) ?? defaults.untilMinuteOfDay)
    }

    public func save(_ settings: KeepAwakeSettings) {
        store.setString(settings.options.scope.rawValue, forKey: Self.scopeKey)
        store.setBool(settings.options.onlyOnPower, forKey: Self.onlyOnPowerKey)
        store.setString(settings.shortcutChoice.storageString, forKey: Self.shortcutKey)
        store.setFloat(Float(settings.customMinutes), forKey: Self.customMinutesKey)
        store.setFloat(Float(settings.untilMinuteOfDay), forKey: Self.untilKey)
    }

    /// Loads, applies `change`, saves, and returns the result.
    @discardableResult
    public func update(_ change: (inout KeepAwakeSettings) -> Void) -> KeepAwakeSettings {
        var settings = load()
        change(&settings)
        save(settings)
        return settings
    }

    /// A stored number as a whole number, or nil for NaN and infinities (hand-edited defaults).
    private static func int(_ value: Float) -> Int? {
        value.isFinite ? Int(value.rounded()) : nil
    }
}

// MARK: - Words

/// Every string Keep Awake shows, so the tests pin them. Clock times come from a `time` closure
/// (the app passes a short-time formatter in the user's locale), and "tomorrow" is added here when
/// a time falls on a later day than `now`.
public enum KeepAwakeText {
    /// What a HUD shows for an event.
    public struct HUD: Equatable, Sendable {
        public let symbol: String
        public let title: String
        public let subtitle: String
    }

    /// "1 minute", "15 minutes", "1 hour", "2 hours", "1 hour 30 minutes".
    public static func duration(minutes: Int) -> String {
        let hours = minutes / 60, rest = minutes % 60
        func unit(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
        switch (hours, rest) {
        case (0, _): return unit(rest, "minute")
        case (_, 0): return unit(hours, "hour")
        default: return "\(unit(hours, "hour")) \(unit(rest, "minute"))"
        }
    }

    /// Time left, compact and rounded up to the minute: "47 min", "1 h", "1 h 5 min". Under a
    /// minute is "1 min", since the minute has not yet run out.
    public static func remaining(_ seconds: TimeInterval) -> String {
        // The same wording as every other duration (System Monitor's battery time): "47 min", "1 h 5 min".
        SystemFormat.duration(minutes: max(1, Int((seconds / 60).rounded(.up))))
    }

    /// `time(date)`, plus " tomorrow" when `date` is on a later day than `now`.
    public static func clock(_ date: Date, now: Date, calendar: Calendar, time: (Date) -> String) -> String {
        calendar.isDate(date, inSameDayAs: now) ? time(date) : "\(time(date)) tomorrow"
    }

    /// A request as the menu offers it: "Indefinitely", "For 1 hour", "Until 18:00" (or "Until
    /// 18:00 tomorrow" once that time has passed today), "While Parsec is running".
    public static func title(_ request: KeepAwakeRequest, now: Date, calendar: Calendar,
                             time: (Date) -> String) -> String {
        switch request {
        case .indefinitely:
            return "Indefinitely"
        case .minutes(let minutes):
            return "For \(duration(minutes: KeepAwakeSettings.clampMinutes(minutes)))"
        case .until(let minuteOfDay):
            let date = KeepAwakeSession.nextOccurrence(ofMinute: minuteOfDay, after: now, calendar: calendar)
            return "Until \(clock(date, now: now, calendar: calendar, time: time))"
        case .whileRunning(let app):
            return "While \(app.name) is running"
        }
    }

    /// One line for the menu's header and Settings, with the time left as of `now`.
    public static func status(_ session: KeepAwakeSession, state: KeepAwakeState, now: Date,
                              calendar: Calendar, time: (Date) -> String) -> String {
        let left = session.remaining(at: now).map(remaining)
        if state == .paused {
            var line = "Paused on battery · resumes on power"
            if let left { line += " · \(left) left" }
            if let app = session.app { line += " · ends when \(app.name) quits" }
            return line
        }
        switch session.request {
        case .indefinitely:
            return "Keeping awake until you stop it"
        case .whileRunning(let app):
            return "Keeping awake while \(app.name) is running"
        case .minutes:
            guard let deadline = session.deadline, let left else { return "Keeping awake" }
            return "Keeping awake · \(left) left, until \(clock(deadline, now: now, calendar: calendar, time: time))"
        case .until:
            guard let deadline = session.deadline, let left else { return "Keeping awake" }
            return "Keeping awake until \(clock(deadline, now: now, calendar: calendar, time: time)) · \(left) left"
        }
    }

    /// The status area's row at the top of the Tinker menu: what is running and how to end it.
    /// "Awake until 15:40 — click to stop", "Awake while Parsec is running — click to stop".
    public static func menuStatus(_ session: KeepAwakeSession, state: KeepAwakeState, now: Date,
                                  calendar: Calendar, time: (Date) -> String) -> String {
        let stop = " — click to stop"
        if state == .paused { return "Keep Awake paused on battery" + stop }
        switch session.request {
        case .indefinitely:
            return "Awake indefinitely" + stop
        case .whileRunning(let app):
            return "Awake while \(app.name) is running" + stop
        case .minutes, .until:
            guard let deadline = session.deadline else { return "Awake indefinitely" + stop }
            return "Awake until \(clock(deadline, now: now, calendar: calendar, time: time))" + stop
        }
    }

    /// The assertion's name, as `pmset -g assertions` shows it. IOKit caps names at 128
    /// characters, so a long app name is cut (with "...": pmset prints only 8-bit text well).
    /// Unicode spaces become plain ones: many locales put a narrow no-break space before
    /// "am"/"pm", and pmset then prints the whole name as "" (measured on 27.0; powerd itself
    /// keeps it intact).
    public static func assertionName(_ session: KeepAwakeSession, calendar: Calendar,
                                     time: (Date) -> String) -> String {
        var name = "Tinker Keep Awake: "
        if case .minutes(let minutes) = session.request {
            name += "for \(duration(minutes: KeepAwakeSettings.clampMinutes(minutes))), "
        }
        name += ending(session, calendar: calendar, time: time)
        name = String(String.UnicodeScalarView(name.unicodeScalars.map {
            $0.properties.isWhitespace ? " " : $0
        }))
        return name.count <= 128 ? name : String(name.prefix(125)) + "..."
    }

    /// Feedback for an event. `session` is the one the event is about: the new one for `.started`,
    /// `.paused` and `.resumed`, the one that just ended for `.stopped` and `.ended`.
    public static func hud(for event: KeepAwakeEvent, session: KeepAwakeSession?, state: KeepAwakeState,
                           calendar: Calendar, time: (Date) -> String) -> HUD {
        switch event {
        case .started:
            if state == .paused {
                return HUD(symbol: "powerplug", title: "Keep Awake Paused", subtitle: "On battery · starts when you plug in")
            }
            return HUD(symbol: "cup.and.saucer.fill", title: "Keeping Awake",
                       subtitle: session.map { startedSubtitle($0, calendar: calendar, time: time) } ?? "")
        case .stopped:
            return HUD(symbol: "moon.zzz", title: "Keep Awake Off", subtitle: "The Mac can sleep again")
        case .paused:
            return HUD(symbol: "powerplug", title: "Keep Awake Paused", subtitle: "On battery · resumes on power")
        case .resumed:
            return HUD(symbol: "cup.and.saucer.fill", title: "Keeping Awake", subtitle: "Back on power")
        case .ended(.expired):
            return HUD(symbol: "moon.zzz", title: "Keep Awake Ended", subtitle: "Time's up · the Mac can sleep again")
        case .ended(.appQuit):
            return HUD(symbol: "moon.zzz", title: "Keep Awake Ended",
                       subtitle: session?.app.map { "\($0.name) quit" } ?? "The app quit")
        }
    }

    /// "until 15:42", "until you stop it", "while Parsec is running".
    private static func ending(_ session: KeepAwakeSession, calendar: Calendar, time: (Date) -> String) -> String {
        switch session.request {
        case .indefinitely:
            return "until you stop it"
        case .whileRunning(let app):
            return "while \(app.name) is running"
        case .minutes, .until:
            guard let deadline = session.deadline else { return "until you stop it" }
            return "until \(clock(deadline, now: session.started, calendar: calendar, time: time))"
        }
    }

    /// "For 1 hour · until 15:42", "Until 18:00", "Until you stop it", "While Parsec is running".
    private static func startedSubtitle(_ session: KeepAwakeSession, calendar: Calendar,
                                        time: (Date) -> String) -> String {
        let end = ending(session, calendar: calendar, time: time)
        let capitalized = end.prefix(1).uppercased() + end.dropFirst()
        if case .minutes(let minutes) = session.request {
            return "For \(duration(minutes: KeepAwakeSettings.clampMinutes(minutes))) · \(end)"
        }
        return capitalized
    }
}
