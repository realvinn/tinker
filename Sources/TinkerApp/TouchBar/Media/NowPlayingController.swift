import AppKit
import os
import TinkerCore
import TouchBarCore

private let nowPlayingLog = Logger(subsystem: "dev.tinker.app", category: "nowplaying")

/// Shows what Spotify / Apple Music AND a browser `<video>` (Netflix, YouTube) are playing, picks
/// whichever is actively playing (a playing browser video takes over from music — see `choose`),
/// and forwards control commands to that source. Reads via AppleScript — MediaRemote's universal
/// now-playing was entitlement-gated at macOS 15.4 and is unavailable to a self-signed app, so the
/// browser is read by JS injection (needs Automation permission + "Allow JavaScript from Apple
/// Events", same as BrowserMedia; absent either, it silently falls back to the music players).
///
/// Event-driven, so nothing runs while nothing plays. Each read launches an osascript (about
/// 66 ms of CPU); the old pair of 2 s pollers launched 1.5 a second around the clock.
/// - **Music:** Spotify and Music post a distributed notification on every play, pause and track
///   change, applied the moment it lands (`applyPlayerEvent`). A script runs only when that can't
///   say everything (Music has no position, Spotify's artwork URL), when an app launches or quits,
///   and every 8–10 s while a track plays, to re-anchor the playhead. With neither app running no
///   script runs at all; NSWorkspace launch/quit keeps that set current.
/// - **Browsers:** read when a browser starts or stops producing audio (`AudioActivityMonitor`),
///   every 3 s while its audio runs (backing off to 30 s when no video is playing), when a browser
///   becomes frontmost (to show a paused video in the front tab), and after a command.
/// - **Between reads** the playhead extrapolates (`PlayheadClock`), and a 2 s display tick
///   republishes while something plays so the progress bar and lyrics keep moving.
/// - **A failed read** (timeout, the shown player erroring) keeps what the bar shows and retries
///   (`NowPlayingCadence.musicRetry`); it never reads as "nothing plays".
/// - **Nobody looking** (screens asleep, locked, another session; `PresenceMonitor`): no timer
///   runs. Notifications still apply; one read catches up when the user is back.
///
/// Every script runs on `ScriptRunner.mediaQueue`, one serial thread; a command cancels the read
/// ahead of it (`ScriptRunner.cancelMediaReads`) rather than wait. Watching starts with the first
/// subscriber and stops 2 s after the last leaves, so a Touch Bar reload (unsubscribe, then
/// subscribe, in one turn) costs no re-read.
///
/// Verified live: reading Spotify returns `paused | SSJ Twiin — Fun and Forget`, and
/// playpause / next / previous control it.
@MainActor
final class NowPlayingController {
    static let shared = NowPlayingController()

    private var observers: [UUID: (NowPlaying) -> Void] = [:]
    private(set) var latest: NowPlaying = .nothing
    /// When `latest.position` was true. Every publish carries the shown source's position forward
    /// to the publish moment (`NowPlaying.advanced`), so this is the publish time, and
    /// `latest.position + (now - latestUpdatedAt) × rate` is the playhead while playing. That
    /// sum is the clock NowPlayingItem's scrubber and lyric carousel run on; the lyrics' own lead
    /// and ratchet sit on top of it.
    private(set) var latestUpdatedAt: CFAbsoluteTime = 0

    /// The last read (or notification) of each source, and when its position was sampled.
    private var lastMusic: NowPlaying = .nothing
    private var musicSampledAt: CFAbsoluteTime = 0
    private var lastBrowser: NowPlaying = .nothing
    private var browserSampledAt: CFAbsoluteTime = 0

    /// Manual source override (set via `cycleSource()`), consumed by `resolveNowPlaying`.
    private var manualSource: MediaSource?
    /// Sources seen playing on the previous resolve, used to detect "newly playing" transitions.
    private var wasPlaying: Set<MediaSource> = []
    /// The source the user last interacted with (started playing, or controlled from the bar).
    /// When two sources play at once this decides the default — the last-interacted one wins,
    /// so hitting play on Netflix while Spotify plays swaps the widget over to Netflix, and it
    /// stays there until you touch the other source. Fed to `chooseNowPlaying` as `preferred`.
    private var lastActiveSource: MediaSource?
    private var pinMode: SourcePinMode = .nudge

    // MARK: Watch state (valid while `demand.isRunning`)

    private let demand = DemandSet<UUID>(stopGrace: 2, scheduler: QueueScheduler(queue: .main))
    /// Bumped on every start and stop; reads and delayed work from an older watch are ignored.
    private var session: UInt64 = 0
    private var workspaceTokens: [NSObjectProtocol] = []
    private var playerObservers: [DistributedObserver] = []
    private var audioWatch: CancelHandle?
    private var presenceWatch: CancelHandle?
    /// `Presence.userPresent`: false while the screens sleep, the session is locked or switched
    /// away. Every timer is off meanwhile (see `nowPlayingPollPlan`).
    private var userPresent = true
    /// Bundle IDs of the watched players and browsers that are running.
    private var runningApps: Set<String> = []
    private var browserAudio: Set<MediaBrowser> = []
    private var musicAudio: Set<MusicPlayerApp> = []
    /// Consecutive browser reads that found nothing playing; slows the browser poll.
    private var browserIdleReads = 0
    private var lastMusicEventAt: CFAbsoluteTime = 0
    /// Music reads that failed in a row; switches the music timer to `musicRetry`.
    private var musicReadFailures = 0
    /// A read contradicting the players' audio has been re-checked once (see `musicReadLanded`);
    /// cleared by an audio edge or a read that shows a track playing.
    private var musicAudioRechecked = false

    private var musicGate = ReadGate()
    private var browserGate = ReadGate()
    /// Browsers asked for since the last browser read started; the next read covers them all.
    private var browserWanted: Set<MediaBrowser> = []
    private var lastBrowserTargets: Set<MediaBrowser> = []

    private var musicResyncTimer: Timer?
    private var browserPollTimer: Timer?
    private var displayTimer: Timer?
    private var activationTimer: Timer?

    private static let watchedBundleIDs = Set(MusicPlayerApp.allCases.map(\.bundleID)
        + MediaBrowser.allCases.map(\.bundleID))

    private init() {
        demand.onStart = { [weak self] in MainActor.assumeIsolated { self?.startWatching() } }
        demand.onStop = { [weak self] in MainActor.assumeIsolated { self?.stopWatching() } }
    }

    func setPinMode(_ mode: SourcePinMode) { pinMode = mode }

    /// Registers a callback and ensures watching is running. Returns a token to
    /// `unsubscribe` with — the bar is rebuilt on every reload, so widgets must remove
    /// their observer or the array grows without bound. Fires once immediately.
    @discardableResult
    func subscribe(_ callback: @escaping (NowPlaying) -> Void) -> UUID {
        let token = UUID()
        observers[token] = callback
        callback(latest)
        demand.set(token, true)
        return token
    }

    /// Watching stops 2 s after the last observer leaves (see the type comment).
    func unsubscribe(_ token: UUID) {
        observers.removeValue(forKey: token)
        demand.set(token, false)
    }

    // MARK: - Watching

    private func startWatching() {
        session &+= 1
        musicGate.reset()
        browserGate.reset()
        browserWanted = []
        browserIdleReads = 0
        musicReadFailures = 0
        musicAudioRechecked = false
        runningApps = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            .intersection(Self.watchedBundleIDs)
        observeWorkspace()
        observePlayers()
        // Called at once with the current value; only the timers depend on it, so the reads
        // below still run when nobody is looking.
        presenceWatch = PresenceMonitor.shared.observe(\.userPresent) { [weak self] present in
            self?.presenceChanged(present)
        }

        // Whatever was cached from an earlier watch may be long gone.
        if !isMusicAppRunning { lastMusic = .nothing }
        if let shown = MediaBrowser(appName: lastBrowser.app), !isRunning(shown) { lastBrowser = .nothing }
        requestMusicRead("start")
        var browsers: Set<MediaBrowser> = []
        if let front = frontmostBrowser() { browsers.insert(front) }
        if let shown = MediaBrowser(appName: lastBrowser.app) { browsers.insert(shown) }
        requestBrowserRead(browsers, reason: "start")
        publishResolved()

        // Last: the first reading can arrive synchronously and act on everything above.
        audioWatch = AudioActivityMonitor.shared.observe { [weak self] activity in
            self?.audioChanged(activity)
        }
        nowPlayingLog.debug("watch start: running=\(self.runningApps.sorted(), privacy: .public)")
    }

    private func stopWatching() {
        session &+= 1
        let center = NSWorkspace.shared.notificationCenter
        for token in workspaceTokens { center.removeObserver(token) }
        workspaceTokens = []
        for observer in playerObservers { observer.cancel() }
        playerObservers = []
        audioWatch?.cancel()
        audioWatch = nil
        presenceWatch?.cancel()
        presenceWatch = nil
        userPresent = true
        for timer in [musicResyncTimer, browserPollTimer, displayTimer, activationTimer] { timer?.invalidate() }
        musicResyncTimer = nil
        browserPollTimer = nil
        displayTimer = nil
        activationTimer = nil
        musicGate.reset()
        browserGate.reset()
        browserAudio = []
        musicAudio = []
        nowPlayingLog.debug("watch stop")
    }

    private func observeWorkspace() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceTokens = [
            center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil,
                               queue: .main) { [weak self] note in
                let id = workspaceBundleID(note)
                MainActor.assumeIsolated { self?.appLaunched(id) }
            },
            center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil,
                               queue: .main) { [weak self] note in
                let id = workspaceBundleID(note)
                MainActor.assumeIsolated { self?.appTerminated(id) }
            },
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil,
                               queue: .main) { [weak self] note in
                let id = workspaceBundleID(note)
                MainActor.assumeIsolated { self?.appActivated(id) }
            },
        ]
    }

    /// `.deliverImmediately` is required: AppKit suspends distributed-notification delivery while
    /// an app is inactive, and Tinker (a menu-bar app) is inactive almost always. With the default
    /// (coalesce), a pause would only be seen the next time Tinker came forward.
    private func observePlayers() {
        playerObservers = [
            DistributedObserver(name: MusicPlayerApp.spotify.notificationName,
                                parse: parseSpotifyPlaybackNotification) { [weak self] event in
                self?.playerNotified(event)
            },
            DistributedObserver(name: MusicPlayerApp.music.notificationName,
                                parse: parseMusicPlayerInfo) { [weak self] event in
                self?.playerNotified(event)
            },
        ]
    }

    private var isMusicAppRunning: Bool {
        MusicPlayerApp.allCases.contains { runningApps.contains($0.bundleID) }
    }

    private func isRunning(_ browser: MediaBrowser) -> Bool {
        runningApps.contains(browser.bundleID)
    }

    private func frontmostBrowser() -> MediaBrowser? {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier.flatMap(MediaBrowser.init(bundleID:))
    }

    private func appLaunched(_ bundleID: String?) {
        guard let bundleID, Self.watchedBundleIDs.contains(bundleID) else { return }
        runningApps.insert(bundleID)
        guard MusicPlayerApp(bundleID: bundleID) != nil else { return }
        musicReadFailures = 0
        // A player that just launched has usually not loaded its track yet; its notification will
        // arrive when it plays. One read a moment later shows a restored, paused track.
        after(2) { $0.requestMusicRead("launch") }
    }

    private func appTerminated(_ bundleID: String?) {
        guard let bundleID, Self.watchedBundleIDs.contains(bundleID) else { return }
        runningApps.remove(bundleID)
        if let player = MusicPlayerApp(bundleID: bundleID) {
            musicReadFailures = 0   // the failing player may be the one that quit
            if lastMusic.app == player.appName || !isMusicAppRunning {
                lastMusic = .nothing
                musicGate.invalidate()
                requestMusicRead("quit")   // the other player may hold a track
                rescheduleMusicResync()
            }
        } else if let browser = MediaBrowser(bundleID: bundleID), lastBrowser.app == browser.appName {
            lastBrowser = .nothing
            browserGate.invalidate()
        }
        publishResolved()
    }

    /// The user left (screens asleep, locked, switched away) or came back. Away, every timer stops
    /// (`pollPlan`). Back, one read of whatever was playing re-anchors it: the playhead has been
    /// extrapolating all along, and the system may have slept with the track paused under it.
    private func presenceChanged(_ present: Bool) {
        guard present != userPresent else { return }
        userPresent = present
        nowPlayingLog.debug("user present: \(present)")
        guard demand.isRunning else { return }
        if present {
            if lastMusic.isPlaying || musicReadFailures > 0 { requestMusicRead("present") }
            var browsers = browserAudio
            if lastBrowser.isPlaying, let shown = MediaBrowser(appName: lastBrowser.app) { browsers.insert(shown) }
            requestBrowserRead(browsers, reason: "present")
            publishResolved()
        }
        rescheduleMusicResync()
        rescheduleBrowserPoll()
        updateDisplayTick()
    }

    /// A browser came to the front: read its front tab once, shortly, so a quick Cmd-Tab past it
    /// costs nothing.
    private func appActivated(_ bundleID: String?) {
        activationTimer?.invalidate()
        activationTimer = nil
        guard let browser = bundleID.flatMap(MediaBrowser.init(bundleID:)) else { return }
        activationTimer = oneShot(after: 0.5) { controller in
            controller.activationTimer = nil
            controller.requestBrowserRead([browser], reason: "front")
        }
    }

    // MARK: - Music

    private func playerNotified(_ event: PlayerEvent) {
        guard demand.isRunning else { return }
        let now = CFAbsoluteTimeGetCurrent()
        lastMusicEventAt = now
        // It posted, so it normally runs (a launch notification can trail its first post). Not for
        // Stopped: that is also posted while quitting, and must not put the app back.
        let bundleID = event.app.bundleID
        if event.state != .stopped, !runningApps.contains(bundleID),
           !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
            runningApps.insert(bundleID)
        }
        let current = lastMusic.advanced(from: musicSampledAt, to: now)
        let outcome = applyPlayerEvent(event, to: current)
        nowPlayingLog.debug("""
            \(event.app.appName, privacy: .public) \(event.state.rawValue, privacy: .public) \
            track=\(event.hasTrack) read=\(outcome.needsRead)
            """)
        // Stopped is also what a player posts as it quits, before NSWorkspace reports the quit, so
        // its read waits until the app is out of `runningApps` and so out of the script (see
        // `NowPlayingCadence.stoppedReadDelay`). That includes the re-read of a read in flight.
        let stopped = event.state == .stopped
        if outcome.music != current {
            lastMusic = outcome.music
            musicSampledAt = now
            musicGate.invalidate(readAgain: !stopped)   // an in-flight read was sampled before this
        }
        if outcome.needsRead {
            if stopped {
                after(NowPlayingCadence.stoppedReadDelay) { $0.requestMusicRead("stopped") }
            } else {
                requestMusicRead("event")
            }
        }
        rescheduleMusicResync()
        publishResolved()
    }

    private func requestMusicRead(_ reason: String) {
        guard demand.isRunning else { return }
        guard isMusicAppRunning else {
            if lastMusic != .nothing {
                lastMusic = .nothing
                publishResolved()
            }
            return
        }
        guard musicGate.request() else { return }
        startMusicRead(reason)
    }

    /// The gate is already in flight for this read.
    private func startMusicRead(_ reason: String) {
        let players = MusicPlayerApp.allCases.filter { runningApps.contains($0.bundleID) }
        // Ties go to the player the bar shows (see `musicReadScript`).
        let shown = lastMusic.state == .stopped ? nil : MusicPlayerApp(appName: lastMusic.app)
        let ticket = ScriptRunner.mediaReadTicket()
        let session = self.session
        nowPlayingLog.debug("music read (\(reason, privacy: .public))")
        ScriptRunner.mediaQueue.async { [weak self] in
            // NSAppleScript compilation/execution allocates; an explicit pool keeps those from
            // accumulating between drains on this queue.
            let started = CFAbsoluteTimeGetCurrent()
            let raw: String? = players.isEmpty ? "stopped" : autoreleasepool {
                NowPlayingController.readMusic(players, shown: shown, ticket: ticket)
            }
            // Stamp with the SAMPLE time — when the player evaluated `player position` — not
            // completion time. The sample lands somewhere INSIDE the read (after subprocess spawn
            // + script dispatch, before the result returns), so the midpoint of [started,
            // completed] minimises the worst-case error; stamping at the start ran extrapolation
            // ~0.1-0.2s ahead, at the end ~0.1s behind. Getting this wrong shows up directly as
            // lyrics flipping early/late, and now persists until the next re-read (8-10 s).
            let sampledAt = started + (CFAbsoluteTimeGetCurrent() - started) / 2
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.musicReadLanded(raw, sampledAt: sampledAt, session: session, ticket: ticket)
                }
            }
        }
    }

    /// `raw` is nil when the read failed; that keeps what the bar shows (the notifications filled
    /// it) and retries, rather than blanking a track that is still playing.
    private func musicReadLanded(_ raw: String?, sampledAt: CFAbsoluteTime, session: UInt64,
                                 ticket: MediaReadTicket) {
        guard session == self.session else { return }
        // A command cut it short, or would have made its result stale anyway: read again.
        if ticket.isCancelled { musicGate.invalidate() }
        let landed = musicGate.land()
        if landed.apply {
            if !isMusicAppRunning {
                lastMusic = .nothing
                musicReadFailures = 0
            } else if let raw {
                lastMusic = parseNowPlaying(raw)
                musicSampledAt = sampledAt
                musicReadFailures = 0
                recheckIfAudioDisagrees()
            } else {
                musicReadFailures += 1
                nowPlayingLog.debug("music read failed (\(self.musicReadFailures) in a row)")
            }
            publishResolved()
        }
        if landed.readAgain {
            startMusicRead("again")
        } else {
            rescheduleMusicResync()
        }
    }

    /// A read that says no track plays while a player's audio runs contradicts itself: Spotify can
    /// report "paused" for a moment at a track change, and without this the bar would stay paused
    /// until the next notification, often the next track. Checked once per contradiction.
    private func recheckIfAudioDisagrees() {
        if lastMusic.isPlaying {
            musicAudioRechecked = false
            return
        }
        guard !musicAudio.isEmpty, !musicAudioRechecked else { return }
        musicAudioRechecked = true
        after(NowPlayingCadence.audioRecheckDelay) { controller in
            guard !controller.lastMusic.isPlaying, !controller.musicAudio.isEmpty else { return }
            controller.requestMusicRead("audio recheck")
        }
    }

    /// One real read 8–10 s after the latest music sample while a track plays, or a retry after a
    /// failed read (`NowPlayingCadence.musicRetry`).
    private func rescheduleMusicResync() {
        musicResyncTimer?.invalidate()
        musicResyncTimer = nil
        guard demand.isRunning, let interval = pollPlan().musicResync else { return }
        musicResyncTimer = oneShot(after: interval) { controller in
            controller.musicResyncTimer = nil
            controller.requestMusicRead("resync")
        }
    }

    // MARK: - Browsers

    private func requestBrowserRead(_ browsers: Set<MediaBrowser>, reason: String) {
        guard demand.isRunning else { return }
        let running = browsers.filter(isRunning)
        guard !running.isEmpty else { return }
        browserWanted.formUnion(running)
        guard browserGate.request() else { return }
        startBrowserRead(reason)
    }

    /// The gate is already in flight for this read.
    private func startBrowserRead(_ reason: String) {
        var wanted = browserWanted.filter(isRunning)
        if wanted.isEmpty { wanted = lastBrowserTargets.filter(isRunning) }
        browserWanted = []
        lastBrowserTargets = wanted
        // Browsers producing audio first: they are where a playing video can be.
        let targets = MediaBrowser.allCases.filter { wanted.contains($0) && browserAudio.contains($0) }
            + MediaBrowser.allCases.filter { wanted.contains($0) && !browserAudio.contains($0) }
        let sweep = browserAudio.intersection(wanted)
        let ticket = ScriptRunner.mediaReadTicket()
        let session = self.session
        browserPollTimer?.invalidate()
        browserPollTimer = nil
        nowPlayingLog.debug("""
            browser read (\(reason, privacy: .public)) \
            \(targets.map(\.appName), privacy: .public) sweep=\(sweep.map(\.appName), privacy: .public)
            """)
        ScriptRunner.mediaQueue.async { [weak self] in
            let started = CFAbsoluteTimeGetCurrent()
            let raw = targets.isEmpty ? nil
                : autoreleasepool { BrowserMedia.readNowPlaying(from: targets, sweep: sweep, ticket: ticket) }
            let sampledAt = started + (CFAbsoluteTimeGetCurrent() - started) / 2
            let readApps = Set(targets.map(\.appName))
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.browserReadLanded(raw, readApps: readApps, sampledAt: sampledAt, session: session,
                                            ticket: ticket)
                }
            }
        }
    }

    private func browserReadLanded(_ raw: String?, readApps: Set<String>, sampledAt: CFAbsoluteTime,
                                   session: UInt64, ticket: MediaReadTicket) {
        guard session == self.session else { return }
        // Cut short by a command: nil here means "not read", not "no video". Read again.
        if ticket.isCancelled { browserGate.invalidate() }
        let landed = browserGate.land()
        if landed.apply {
            let read = raw.map(parseNowPlaying) ?? .nothing
            let merged = mergeBrowserRead(read, into: lastBrowser, readApps: readApps)
            if merged.tookRead {
                lastBrowser = merged.browser
                browserSampledAt = sampledAt
            }
            // Only a video playing WITH its browser's audio keeps the fast poll; a muted one backs
            // off like an empty read (see `nowPlayingPollPlan`).
            let audible = MediaBrowser(appName: lastBrowser.app).map(browserAudio.contains) ?? false
            browserIdleReads = lastBrowser.isPlaying && audible ? 0 : browserIdleReads + 1
            publishResolved()
        }
        if landed.readAgain {
            startBrowserRead("again")
        } else {
            rescheduleBrowserPoll()
        }
    }

    /// While a browser produces audio, read it again after 3 s (longer when nothing plays).
    private func rescheduleBrowserPoll() {
        browserPollTimer?.invalidate()
        browserPollTimer = nil
        guard demand.isRunning, let interval = pollPlan().browserPoll else { return }
        browserPollTimer = oneShot(after: interval) { controller in
            controller.browserPollTimer = nil
            var browsers = controller.browserAudio
            if controller.lastBrowser.isPlaying, let shown = MediaBrowser(appName: controller.lastBrowser.app) {
                browsers.insert(shown)
            }
            controller.requestBrowserRead(browsers, reason: "poll")
        }
    }

    // MARK: - Audio activity

    /// Browser audio starting or stopping is the browser read trigger: a read on each edge (the
    /// stop edge captures the paused state), then the 3 s poll while it runs. Music audio is only a
    /// safety net for a missed notification.
    private func audioChanged(_ activity: AudioActivity) {
        let identities = activity.players.map {
            AudioProcessIdentity(bundleID: $0.bundleID, responsibleBundleID: Self.hostBundleID(of: $0))
        }
        let browsers = browsersPlayingAudio(identities)
        if browsers != browserAudio {
            let changed = browsers.symmetricDifference(browserAudio)
            browserAudio = browsers
            browserIdleReads = 0
            nowPlayingLog.debug("browser audio: \(browsers.map(\.appName).sorted(), privacy: .public)")
            requestBrowserRead(changed, reason: "audio")
        }
        let players = musicAppsPlayingAudio(identities)
        if players != musicAudio {
            musicAudio = players
            musicAudioRechecked = false
            // Normally the notification already said so. Give it a second, then read only if the
            // audio still contradicts what's shown.
            after(1) { controller in
                guard controller.musicAudio.isEmpty == controller.lastMusic.isPlaying else { return }
                controller.requestMusicRead("audio")
            }
        }
    }

    /// The bundle ID of the app hosting a WebKit GPU process (Safari's, or some other WebKit
    /// app's), via the responsibility SPI Activity Monitor uses. nil for anything else, or when the
    /// SPI is missing (then `browsersPlayingAudio` assumes it may be Safari's).
    private static func hostBundleID(of player: AudioPlayer) -> String? {
        guard player.bundleID?.hasPrefix("com.apple.WebKit.") == true, let responsiblePID else { return nil }
        let host = responsiblePID(player.pid)
        guard host > 0, host != player.pid else { return nil }
        return NSRunningApplication(processIdentifier: host)?.bundleIdentifier
    }

    private static let responsiblePID: (@convention(c) (pid_t) -> pid_t)? = {
        // RTLD_DEFAULT
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2),
                                 "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
    }()

    // MARK: - Publishing

    private func pollPlan() -> NowPlayingPollPlan {
        nowPlayingPollPlan(musicAppRunning: isMusicAppRunning, music: lastMusic,
                           browserAudioPlaying: !browserAudio.isEmpty, browser: lastBrowser,
                           browserIdleReads: browserIdleReads, shown: latest,
                           musicReadFailures: musicReadFailures, userPresent: userPresent)
    }

    /// Resolves and publishes the shown source from the cached music/browser reads, each carried
    /// forward to now. Called on the main actor by every read, notification and tick (and after a
    /// manual swap), so `manualSource`/`wasPlaying`/`lastActiveSource` stay single-threaded here.
    private func publishResolved() {
        let now = CFAbsoluteTimeGetCurrent()
        let music = lastMusic.advanced(from: musicSampledAt, to: now)
        let browser = lastBrowser.advanced(from: browserSampledAt, to: now)
        var nowPlayingSet: Set<MediaSource> = []
        if music.state == .playing { nowPlayingSet.insert(.music) }
        if browser.state == .playing { nowPlayingSet.insert(.browser) }
        let newly = nowPlayingSet.subtracting(wasPlaying)
        // A source that just started playing counts as the latest interaction, so it becomes the
        // default even against another source that was already playing.
        if let started = pickLatest(of: newly) { lastActiveSource = started }
        let result = resolveNowPlaying(music: music, browser: browser,
            override: manualSource, newlyPlaying: newly, pinMode: pinMode,
            preferred: lastActiveSource)
        manualSource = result.keepOverride
        wasPlaying = nowPlayingSet
        publish(result.shown, at: now)
    }

    /// Cycles the manual source override to the next available source (music/browser), skipping
    /// stopped sources. Uses the cached reads and publishes immediately, so the swap is felt
    /// instantly with no per-tap AppleScript read. Runs on the main actor.
    func cycleSource() {
        let now = CFAbsoluteTimeGetCurrent()
        let music = lastMusic.advanced(from: musicSampledAt, to: now)
        let browser = lastBrowser.advanced(from: browserSampledAt, to: now)
        var available: Set<MediaSource> = []
        if music.state != .stopped { available.insert(.music) }
        if browser.state != .stopped { available.insert(.browser) }
        let current = latest.source
        guard let next = nextSource(current: current, available: available) else { return }
        manualSource = next
        lastActiveSource = next   // cycling to a source is an explicit interaction
        let result = resolveNowPlaying(music: music, browser: browser,
            override: manualSource, newlyPlaying: [], pinMode: pinMode,
            preferred: lastActiveSource)
        manualSource = result.keepOverride
        publish(result.shown, at: now)
    }

    /// Picks the source to treat as "latest" from a set that started playing on one resolve. A
    /// single start is unambiguous; on the rare simultaneous start, browser wins (matches the
    /// historical browser-over-music bias). Returns nil for an empty set.
    private func pickLatest(of started: Set<MediaSource>) -> MediaSource? {
        if started.contains(.browser) { return .browser }
        if started.contains(.music) { return .music }
        return nil
    }

    /// Single publish path: updates `latest`/`latestUpdatedAt` and notifies observers. `np`'s
    /// position is already carried to `stamp`, so the two always describe one line and a
    /// republish can never move the extrapolated playhead (the old per-poller stamp rules existed
    /// to avoid exactly that). An unchanged snapshot (paused, same track) notifies nobody.
    private func publish(_ np: NowPlaying, at stamp: CFAbsoluteTime) {
        if np != latest {
            latest = np
            latestUpdatedAt = stamp
            for observer in observers.values { observer(np) }
        }
        updateDisplayTick()
    }

    /// While the shown source plays, republish every 2 s so the progress bar and lyrics advance
    /// without a read. Off otherwise, and while nobody is looking.
    private func updateDisplayTick() {
        let wanted = demand.isRunning && pollPlan().displayTick != nil
        if wanted, displayTimer == nil {
            let interval = NowPlayingCadence.displayTick
            let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.publishResolved() }
            }
            timer.tolerance = NowPlayingCadence.tolerance(for: interval)
            RunLoop.main.add(timer, forMode: .common)
            displayTimer = timer
        } else if !wanted, let timer = displayTimer {
            timer.invalidate()
            displayTimer = nil
        }
    }

    /// The shown track's playhead at `now`, in seconds: frozen while paused, advancing at its
    /// rate while playing. Instant (no AppleScript).
    func playheadPosition(at now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) -> Double {
        PlayheadClock(latest, sampledAt: latestUpdatedAt).position(at: now)
    }

    /// The current playback fraction (0…1), extrapolated from the last publish. Instant (no
    /// AppleScript), so scrub-begin can grab an accurate anchor without stuttering.
    func currentFractionEstimate() -> Double {
        guard latest.duration > 0 else { return 0 }
        return min(1, max(0, playheadPosition() / latest.duration))
    }

    // MARK: - Control

    func playPause() {
        lastActiveSource = latest.source
        if latest.source == .browser { browserCommand(.playPause) }
        else { control("playpause") }
    }

    func next() {
        lastActiveSource = latest.source
        if latest.source == .browser { browserCommand(.next) }
        else { control("next track") }
    }

    func previous() {
        lastActiveSource = latest.source
        if latest.source == .browser { browserCommand(.previous) }
        else { control("previous track") }
    }

    /// Seek to a fraction (0…1) of the current track — used by hold-and-drag scrubbing. The bar
    /// moves to the target at once; a read confirms it.
    func seek(toFraction fraction: Double) {
        let f = min(1, max(0, fraction))
        let now = CFAbsoluteTimeGetCurrent()
        if latest.source == .browser {
            let target = MediaBrowser(appName: lastBrowser.app)
            BrowserMedia.seek(toFraction: f, browser: target?.choice ?? .auto)
            if lastBrowser.duration > 0 {
                lastBrowser = lastBrowser.with(state: lastBrowser.state, position: lastBrowser.duration * f)
                browserSampledAt = now
            }
            browserCommandSent(to: target)
            publishResolved()
            return
        }
        let players = playersForCommand()
        ScriptRunner.cancelMediaReads()
        ScriptRunner.mediaQueue.async(qos: .userInitiated) {
            // Same per-player `try` isolation as `control` — a dying/hung player must not
            // abort the script before the other player gets its chance.
            let blocks = players.map { player -> String in
                let duration = player == .spotify
                    ? "(duration of current track) / 1000.0" : "(duration of current track)"
                return """
                try
                  if application "\(player.appName)" is running then
                    tell application "\(player.appName)"
                      if player state is not stopped then
                        set player position to \(duration) * \(f)
                        return "ok"
                      end if
                    end tell
                  end if
                end try
                """
            }
            _ = NowPlayingController.run(blocks.joined(separator: "\n") + "\nreturn \"none\"",
                                         label: "music.seek")
        }
        if lastMusic.duration > 0 {
            lastMusic = lastMusic.with(state: lastMusic.state, position: lastMusic.duration * f)
            musicSampledAt = now
        }
        musicGate.invalidate()
        // A read straight after `set player position` can still see the old position; give the
        // player a moment before confirming.
        after(0.6) { $0.requestMusicRead("seek") }
        rescheduleMusicResync()
        publishResolved()
    }

    private func browserCommand(_ command: MediaCommand) {
        let target = MediaBrowser(appName: lastBrowser.app)
        BrowserMedia.perform(command, browser: target?.choice ?? .auto)
        browserCommandSent(to: target)
    }

    /// Re-read the browser a command went to. Queued behind the command on the media thread, so it
    /// sees the result; a read already in flight predates the command and is dropped.
    private func browserCommandSent(to target: MediaBrowser?) {
        browserGate.invalidate()
        browserIdleReads = 0
        requestBrowserRead(target.map { [$0] } ?? Set(MediaBrowser.allCases), reason: "command")
    }

    /// The running players, the shown one first, so a command goes to what the bar shows (with
    /// Spotify paused and Music playing, play/pause pauses Music) and falls back to the other.
    private func playersForCommand() -> [MusicPlayerApp] {
        let first = MusicPlayerApp(appName: lastMusic.app) ?? .spotify
        let ordered = first == .music ? [MusicPlayerApp.music, .spotify] : [.spotify, .music]
        let running = ordered.filter { runningApps.contains($0.bundleID) }
        return running.isEmpty ? ordered : running
    }

    private func control(_ command: String) {
        let players = playersForCommand()
        let tappedAt = CFAbsoluteTimeGetCurrent()
        ScriptRunner.cancelMediaReads()   // don't wait behind a read (it reads again after)
        ScriptRunner.mediaQueue.async(qos: .userInitiated) {
            // Act on whichever player is running and not stopped, the shown one first. Each player
            // is wrapped in its own `try`: an error from one (target quit mid-session, hung, no
            // track loaded) must not abort the whole script — previously that also silently
            // skipped the other player's fallback. Both branches guard on player state
            // symmetrically (Music's guard was missing, so a stray tap could start playback in a
            // stopped, idle Music app).
            let blocks = players.map { player in
                """
                try
                  if application "\(player.appName)" is running then
                    tell application "\(player.appName)"
                      if player state is not stopped then
                        \(command)
                        return "ok"
                      end if
                    end tell
                  end if
                end try
                """
            }
            _ = NowPlayingController.run(blocks.joined(separator: "\n") + "\nreturn \"none\"",
                                         label: "music.control")
        }
        // The player's notification normally reports the result within milliseconds. If none has
        // arrived a second later, read.
        after(1) { controller in
            guard controller.lastMusicEventAt < tappedAt else { return }
            controller.requestMusicRead("control")
        }
    }

    // MARK: - Timers

    /// A one-shot main-run-loop timer with 25% tolerance that does nothing if the watch stopped or
    /// restarted meanwhile.
    private func oneShot(after delay: TimeInterval,
                         _ body: @escaping @MainActor (NowPlayingController) -> Void) -> Timer {
        let session = self.session
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.session == session, self.demand.isRunning else { return }
                body(self)
            }
        }
        timer.tolerance = NowPlayingCadence.tolerance(for: delay)
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    /// Like `oneShot`, for work nobody needs to cancel.
    private func after(_ delay: TimeInterval, _ body: @escaping @MainActor (NowPlayingController) -> Void) {
        _ = oneShot(after: delay, body)
    }

    // MARK: - AppleScript

    /// Synchronous read for `--diagnose`. Runs on the calling thread. `error` when the read failed.
    nonisolated static func diagnosticRead() -> String {
        run(musicReadScript(MusicPlayerApp.allCases, shown: nil), label: "music.read", timeout: 5)
            ?? musicReadFailed
    }

    /// What the music read script returns when it couldn't tell what plays.
    private nonisolated static let musicReadFailed = "error"

    /// The player to show, as `state␟artist␟title␟artwork␟position␟duration␟album␟site␟rate␟app␟trackID`
    /// (see `musicReadScript`), `stopped` when neither has a track, or nil when the read failed:
    /// osascript timed out or errored, the ticket was cancelled, or the script said `error`.
    private nonisolated static func readMusic(_ players: [MusicPlayerApp], shown: MusicPlayerApp?,
                                              ticket: MediaReadTicket) -> String? {
        guard let raw = run(musicReadScript(players, shown: shown), label: "music.read", timeout: 5,
                            ticket: ticket),
              raw != musicReadFailed else { return nil }
        return raw
    }

    /// Emits `state␟artist␟title␟artwork␟position␟duration␟album␟site␟rate␟app␟trackID` for the
    /// player to show, `stopped`, or `error`. The delimiter is the ASCII Unit Separator so a "|"
    /// (or any printable char) in a title parses intact. Site is always empty for the music
    /// players, rate 1, app says which player it was, and trackID is Spotify's `spotify:track:…`
    /// (empty for Music).
    ///
    /// A playing player wins over a paused one, whichever app it is. Between two playing or two
    /// paused players the `shown` one wins (Spotify when nothing is shown): with Music paused from
    /// the bar and Spotify paused before it, the bar must keep Music, or the next play tap would
    /// start Spotify. Only the given (running) players appear in the script, so a Mac without
    /// Spotify never compiles a `tell application "Spotify"`.
    ///
    /// Each player is isolated in its own `try`: a single failing player (Spotify quitting
    /// mid-session, an app hung on a modal dialog, a just-launched app with no loaded track
    /// erroring on `current track`) used to abort the WHOLE script — the surviving player was
    /// never consulted and the read collapsed to `stopped`. Caught errors are `log`-ged to stderr
    /// (forwarded by ScriptRunner even on a clean exit) so a degraded read stays diagnosable.
    ///
    /// A caught error is also not the same as "nothing plays", which is what the old script
    /// returned for it (so one bad read blanked a playing track). It returns `error` instead when
    /// the shown player couldn't be read and no other one plays (its state is unknown, so a paused
    /// pick of the other player can't replace it), or when any player couldn't be read and none
    /// has a track. That includes Automation for the player being denied (-1743).
    private nonisolated static func musicReadScript(_ players: [MusicPlayerApp],
                                                    shown: MusicPlayerApp?) -> String {
        let order: [MusicPlayerApp] = shown == .music ? [.music, .spotify] : [.spotify, .music]
        let present = order.filter(players.contains)
        func stateVariable(_ player: MusicPlayerApp) -> String {
            player == .spotify ? "spotifyState" : "musicState"
        }
        /// The body of an `on error` for `player`: log, and note what failed.
        func failed(_ player: MusicPlayerApp, _ what: String) -> String {
            let tag = player == .spotify ? "spotify" : "music"
            let shownFailed = player == shown ? "\n  set shownFailed to true" : ""
            return """
            on error errMsg number errNum
              log ("\(tag) \(what) failed " & errNum & ": " & errMsg)
              set anyFailed to true\(shownFailed)
            """
        }

        var script = """
        set d to (ASCII character 31)
        set spotifyState to ""
        set musicState to ""
        set anyFailed to false
        set shownFailed to false

        """
        for player in present {
            script += """
            try
              if application "\(player.appName)" is running then
                tell application "\(player.appName)" to set \(stateVariable(player)) to (player state as text)
              end if
            \(failed(player, "state"))
            end try

            """
        }
        // Playing picks, then a "-" marker, then paused picks.
        script += "set picks to {}\n"
        for player in present {
            script += "if \(stateVariable(player)) is \"playing\" then set end of picks to \"\(player.appName)\"\n"
        }
        script += "set end of picks to \"-\"\n"
        for player in present {
            script += "if \(stateVariable(player)) is \"paused\" then set end of picks to \"\(player.appName)\"\n"
        }
        script += """
        repeat with p in picks
          set pick to (contents of p)
          if pick is "-" and shownFailed then return "\(musicReadFailed)"

        """
        if present.contains(.spotify) {
            script += """
              if pick is "Spotify" then
                try
                  tell application "Spotify"
                    set art to ""
                    try
                      set art to (artwork url of current track)
                    on error errMsg number errNum
                      log ("spotify artwork url failed " & errNum & ": " & errMsg)
                    end try
                    set tid to ""
                    try
                      set tid to (id of current track)
                    on error errMsg number errNum
                      log ("spotify track id failed " & errNum & ": " & errMsg)
                    end try
                    return spotifyState & d & (artist of current track) & d & (name of current track) & d & art & d & (player position as text) & d & ((duration of current track) / 1000.0 as text) & d & (album of current track) & d & "" & d & "1" & d & "Spotify" & d & tid
                  end tell
                \(failed(.spotify, "read"))
                end try
              end if

            """
        }
        if present.contains(.music) {
            script += """
              if pick is "Music" then
                try
                  tell application "Music"
                    return musicState & d & (artist of current track) & d & (name of current track) & d & "" & d & (player position as text) & d & ((duration of current track) as text) & d & (album of current track) & d & "" & d & "1" & d & "Music" & d & ""
                  end tell
                \(failed(.music, "read"))
                end try
              end if

            """
        }
        script += """
        end repeat
        if anyFailed then return "\(musicReadFailed)"
        return "stopped"
        """
        return script
    }

    /// Runs an AppleScript via a separate `osascript` process (see `ScriptRunner.runAppleScript`),
    /// always on `ScriptRunner.mediaQueue`. Out of process because in-process `NSAppleScript`
    /// isn't thread-safe (two compilations racing across queues segfaulted inside Apple's
    /// compiler) and couldn't obtain Automation grants (see TerminalColor); the grants Tinker
    /// holds for Spotify and Chrome were requested through osascript. Commands use the default
    /// `ScriptRunner.mediaCommandTimeout`.
    @discardableResult
    private nonisolated static func run(_ source: String, label: String,
                                        timeout: TimeInterval = ScriptRunner.mediaCommandTimeout,
                                        ticket: MediaReadTicket? = nil) -> String? {
        ScriptRunner.runAppleScript(source, timeout: timeout, label: label, ticket: ticket)
    }
}

/// The bundle ID of the app an NSWorkspace launch/quit/activate notification is about.
private func workspaceBundleID(_ note: Notification) -> String? {
    (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
}

/// A player-notification observer with `.deliverImmediately` (the block-based API only offers the
/// default, coalescing behaviour). The user info is decoded where it arrives; the event is handed
/// to `onEvent` on main (it is registered on main, so normally it arrives there).
private final class DistributedObserver: NSObject {
    private let parse: ([AnyHashable: Any]) -> PlayerEvent?
    private let onEvent: @MainActor (PlayerEvent) -> Void

    init(name: String, parse: @escaping ([AnyHashable: Any]) -> PlayerEvent?,
         onEvent: @escaping @MainActor (PlayerEvent) -> Void) {
        self.parse = parse
        self.onEvent = onEvent
        super.init()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(receive(_:)), name: Notification.Name(name), object: nil,
            suspensionBehavior: .deliverImmediately)
    }

    @objc private func receive(_ note: Notification) {
        guard let event = parse(note.userInfo ?? [:]) else { return }
        let onEvent = self.onEvent
        if Thread.isMainThread {
            MainActor.assumeIsolated { onEvent(event) }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { onEvent(event) } }
        }
    }

    func cancel() {
        DistributedNotificationCenter.default().removeObserver(self)
    }
}
