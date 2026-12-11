import AppKit
import QuartzCore
import TinkerCore
import TouchBarCore

/// The passive root view for the now-playing widget. It installs no recognizer and never
/// touches an `NSEvent` itself — the single interpreter (`PanContainerView`) classifies the
/// finger and calls these `BarTouchTarget` methods directly, forwarding through closures so
/// `NowPlayingItem` keeps owning the actual play/pause/skip/scrub behavior.
final class NowPlayingTouchView: NSView, BarTouchTarget {
    var singleFingerIntent: SingleFingerIntent { .ownDrag }

    var onTap: (() -> Void)?
    var onSwipe: ((Bool) -> Void)?
    var onScrubBegan: (() -> Void)?
    var onScrubChanged: ((CGFloat, CGFloat) -> Void)?
    var onScrubEnded: (() -> Void)?
    var onScrubCancelled: (() -> Void)?
    /// Called after the field's width changes, so the title can be re-measured against it.
    var onWidthChange: (() -> Void)?
    private var reportedWidth: CGFloat = -1

    // Both hooks: a frame change and a layout pass each report a width they haven't reported yet.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        reportWidthIfChanged()
    }

    override func layout() {
        super.layout()
        reportWidthIfChanged()
    }

    private func reportWidthIfChanged() {
        guard bounds.width != reportedWidth else { return }
        reportedWidth = bounds.width
        onWidthChange?()
    }

    func handleTap() { onTap?() }
    func handleSwipe(forward: Bool) { onSwipe?(forward) }
    func handleHoldBegan() { onScrubBegan?() }
    func handleHoldChanged(x: CGFloat, width: CGFloat) { onScrubChanged?(x, width) }
    func handleHoldEnded() { onScrubEnded?() }
    func handleHoldCancelled() { onScrubCancelled?() }
}

/// The current Spotify/Music track, two lines stacked in `field`: a small "Artist · Album"
/// line on top, the track title bigger below. Gesture control lives on `field`, a passive
/// `BarTouchTarget` with `.ownDrag` — the single interpreter (`PanContainerView`) owns the
/// finger and drives these callbacks, so a swipe here doesn't also drive the whole-bar pan):
///   • tap             → play/pause
///   • horizontal swipe → skip (left = previous, right = next)
///   • hold            → swap both lines for a progress bar showing where you are in the song
///   • hold, then drag → scrub the position
/// Optional prev/next buttons remain for discoverability. Updates come from NowPlayingController
/// (player notifications, plus a 2 s position republish while the shown source plays), only
/// while the bar can be seen: suspended, the widget drops its subscription (so the controller can
/// stop its scripts) and every timer, and picks both up again on resume.
final class NowPlayingItem: NSCustomTouchBarItem, WidgetLifecycle, FlexibleWidthWidget {
    var flexibleView: NSView { field }
    let flexibleWeight: CGFloat

    private let maxLength: Int
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let titleLabel = NSTextField(labelWithString: "—")
    private let progress = ProgressBarView()
    private let scrubTimeLabel = NSTextField(labelWithString: "")
    private let field = NowPlayingTouchView()
    private var token: UUID?
    /// Set by `suspend()` (nobody can see the bar) and cleared by `resume()`; no timer or
    /// subscription runs while it is set.
    private var isSuspended = false
    private var isTornDown = false
    /// The source whose text is currently painted, so `shouldHoldPreviousText` can tell a blank
    /// title mid-episode (hold) from a source swap (always repaint).
    private var shownSource: MediaSource = .none
    /// The title/subtitle/source text currently painted. Labels are rewritten, and the marquee
    /// restarted, only when this changes, not on every publish.
    private var shownText: Marquee.Text?
    private var scrubbing = false
    /// Scrub is RELATIVE and VELOCITY-based: the hold begins at the song's current position, then
    /// each drag sample nudges the cursor by its distance scaled by drag speed (fast flick jumps
    /// far, slow drag fine-tunes). Nothing is seeked during the drag — `scrubFraction` is a local
    /// preview committed once, on release. `scrubLastX`/`scrubLastTime` measure per-sample delta
    /// and speed; `scrubSpeed` is an EMA of that speed to damp jitter.
    private var scrubFraction: CGFloat = 0
    /// The position captured when the scrub began — compared on release so a hold-to-peek with no
    /// real drag doesn't seek (which would rewind to this frozen anchor and re-buffer for nothing).
    private var scrubStartFraction: CGFloat = 0
    private var scrubLastX: CGFloat?
    private var scrubLastTime: CFAbsoluteTime = 0
    private var scrubSpeed: CGFloat = 0
    /// Three-line karaoke carousel (custom-drawn, stateless). The whole lyrics feature is:
    /// set the lines + `position`, keep a 30fps timer advancing it while playing.
    private let carousel = LyricsCarouselView()
    /// Lines fetched for the track key they belong to, so a song change mid-mode can't paint
    /// the previous track's words.
    private var lyricLines: [LyricLine]?
    private var lyricKey: String = ""
    /// 30fps redraw while the carousel is visible and playing (the view itself is stateless).
    private var carouselTimer: Timer?
    /// Double-tap toggles a persistent KARAOKE MODE: the current lyric line replaces the
    /// title/subtitle until you double-tap again (or the track has no lyrics). Tap still
    /// plays/pauses — the first of a double-tap pair is deferred ~0.3s so a real double-tap
    /// never fires play/pause; swipe and hold-scrub work identically in both modes.
    /// Cached (the carousel ticker reads it 30 times a second); re-read from defaults on every
    /// publish, so another bar's toggle still lands within a poll.
    private var lyricsMode: Bool {
        get { lyricsModeCache }
        set {
            lyricsModeCache = newValue
            UserDefaults.standard.set(newValue, forKey: Self.lyricsModeDefaultsKey)
            applyDisplayMode()
        }
    }
    private var lyricsModeCache = UserDefaults.standard.bool(forKey: NowPlayingItem.lyricsModeDefaultsKey)
    private static let lyricsModeDefaultsKey = "MyTouchBar.nowPlayingLyricsMode"
    private static let lyricsExtraDelayDefaultsKey = "MyTouchBar.lyricsExtraDelay"
    /// Date of the previous tap, for the stateless double-tap detection in handleTap().
    private var lastTapDate: Date?

    /// `titleLabel` is sized to its own text (no trailing constraint) and positioned by this
    /// constraint's constant, which we drive by hand from `marquee` (TouchBarCore) — centered
    /// when the text fits the field, cycled scroll → pause → fade when it doesn't. The cycle only
    /// restarts when the text or the field's width changes. `subtitleLabel` is secondary info and
    /// just truncates normally; it never marquees.
    private var titleLeading: NSLayoutConstraint!
    private var fieldWidth: CGFloat = 0
    private var marquee = Marquee()
    /// Exactly the timer the marquee needs right now (see `scheduleMarquee`), and what it's for.
    private var marqueeTimer: Timer?
    private var marqueeWake: Marquee.Wake = .never
    /// Set while the marquee sits parked at its start because nothing plays or the Mac is saving
    /// power; the edge back restarts the cycle (see `scheduleMarquee`).
    private var marqueeParked = false
    /// `Presence.shouldDoVisualWork`, followed while subscribed: Low Power Mode or a serious
    /// thermal state stops the marquee and the lyrics carousel, as it stops the visualizer.
    private var visualWorkOK = true
    private var visualWorkHandle: CancelHandle?

    init(identifier: NSTouchBarItem.Identifier, maxLength: Int, controls: Bool, weight: Double? = nil) {
        self.maxLength = maxLength
        self.flexibleWeight = CGFloat(weight ?? 2)
        super.init(identifier: identifier)

        // Bigger than the original single-line label, not smaller — the two-line split needs
        // real size contrast to read as "small subtitle, big title" rather than just cramped.
        subtitleLabel.font = .systemFont(ofSize: 10)
        subtitleLabel.textColor = .secondaryLabelColor
        // Centered (not left-aligned) — a left-stuck subtitle in a wide flexible field just
        // reads as more blank space on the right, same problem as an uncentered title.
        subtitleLabel.alignment = .center
        subtitleLabel.lineBreakMode = .byTruncatingTail

        titleLabel.font = .systemFont(ofSize: 14, weight: .bold)
        titleLabel.alignment = .left
        titleLabel.lineBreakMode = .byClipping
        progress.isHidden = true

        // Shown only while scrubbing: the live target time (local, no seek) above the progress bar.
        scrubTimeLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        scrubTimeLabel.alignment = .center
        scrubTimeLabel.textColor = .secondaryLabelColor
        scrubTimeLabel.isHidden = true

        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        field.addSubview(subtitleLabel)
        NSLayoutConstraint.activate([
            subtitleLabel.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(equalTo: field.trailingAnchor),
            subtitleLabel.topAnchor.constraint(equalTo: field.topAnchor, constant: 1),
        ])

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        field.addSubview(titleLabel)
        let titleLeading = titleLabel.leadingAnchor.constraint(equalTo: field.leadingAnchor)
        NSLayoutConstraint.activate([
            titleLeading,
            titleLabel.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor),
            titleLabel.bottomAnchor.constraint(equalTo: field.bottomAnchor, constant: -1),
        ])
        self.titleLeading = titleLeading

        progress.translatesAutoresizingMaskIntoConstraints = false
        field.addSubview(progress)
        NSLayoutConstraint.activate([
            progress.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: field.trailingAnchor),
            progress.centerYAnchor.constraint(equalTo: field.centerYAnchor),
        ])

        scrubTimeLabel.translatesAutoresizingMaskIntoConstraints = false
        field.addSubview(scrubTimeLabel)
        NSLayoutConstraint.activate([
            scrubTimeLabel.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            scrubTimeLabel.trailingAnchor.constraint(equalTo: field.trailingAnchor),
            scrubTimeLabel.topAnchor.constraint(equalTo: field.topAnchor, constant: 1),
        ])

        // Karaoke carousel: one custom-drawn view filling the field. Stateless — the owner
        // feeds it `lines` + `position`; draw(_:) derives every row per frame.
        carousel.translatesAutoresizingMaskIntoConstraints = false
        field.addSubview(carousel)
        NSLayoutConstraint.activate([
            carousel.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            carousel.trailingAnchor.constraint(equalTo: field.trailingAnchor),
            carousel.topAnchor.constraint(equalTo: field.topAnchor),
            carousel.bottomAnchor.constraint(equalTo: field.bottomAnchor),
        ])
        carousel.isHidden = true

        // A FLOOR from maxLength (~7pt/char), not a fixed width — this is the only widget in
        // the center group without a required exact width, so BarContainerItem routes any
        // leftover bar width here (low hugging) instead of leaving it as dead space next to
        // the right-hand icons. remeasureMarquee() reads the field's actual resolved width
        // rather than this floor, since it grows past it at runtime.
        fieldWidth = max(80, CGFloat(maxLength) * 7)
        // A PREFERRED minimum, not required — a required `>=` floor here combined with the
        // visualizer's own required floor and BarContainerItem's required 2:1 width-multiplier
        // is unsatisfiable when the bar is narrow (the three can't all hold), which breaks the
        // layout. At .defaultHigh the ratio (required) always wins and the floor yields under
        // pressure instead of conflicting.
        let floor = field.widthAnchor.constraint(greaterThanOrEqualToConstant: fieldWidth)
        floor.priority = .defaultHigh
        floor.isActive = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.wantsLayer = true
        field.layer?.masksToBounds = true   // clip instead of stretching/truncating the title
        progress.heightAnchor.constraint(equalToConstant: 8).isActive = true
        // The first measurement runs before layout, against the `fieldWidth` floor; re-measure
        // once the field has its real width, and whenever it changes. Deferred a turn so the
        // title's constraint isn't changed in the middle of the layout pass that resized it.
        field.onWidthChange = { [weak self] in
            DispatchQueue.main.async { self?.remeasureMarquee() }
        }

        // The song owns one finger (play/pause, skip, scrub, double-tap lyrics) — `.ownDrag`
        // means the whole-bar pan never drives brightness over it. Two/three fingers still
        // change volume / keyboard brightness here (handled upstream by the interpreter, not
        // this view). Tap plays/pauses (deferred ~0.3s so it can't fire inside a double-tap);
        // DOUBLE-TAP toggles lyrics mode; swipe = next/prev; hold = scrub. Lyrics mode is
        // remembered across rebuilds/relaunches (UserDefaults — like the visualizer style).
        field.onTap = { [weak self] in self?.handleTap() }
        field.onSwipe = { forward in
            forward ? NowPlayingController.shared.next() : NowPlayingController.shared.previous()
        }
        field.onScrubBegan = { [weak self] in self?.beginScrub() }
        field.onScrubChanged = { [weak self] x, width in
            guard let self, self.scrubbing, width > 0 else { return }
            let now = CFAbsoluteTimeGetCurrent()
            // Skip the very first sample — establish a baseline x/time so the next one has a delta.
            guard let last = self.scrubLastX else {
                self.scrubLastX = x
                self.scrubLastTime = now
                return
            }
            let dx = x - last
            let dt = max(0.001, now - self.scrubLastTime)
            self.scrubLastX = x
            self.scrubLastTime = now

            // Velocity gain: smooth the drag speed, normalise it, and map onto [0.6× … 4×] of the
            // raw drag so a slow drag fine-tunes and a fast flick jumps across the track.
            let instant = abs(dx) / dt
            self.scrubSpeed = self.scrubSpeed * 0.7 + instant * 0.3
            let normalized = min(1, self.scrubSpeed / 900)
            let gain = 0.6 + 3.4 * normalized
            self.scrubFraction = min(1, max(0, self.scrubFraction + (dx / width) * gain))
            self.progress.fraction = self.scrubFraction
            self.updateScrubTime()
            // No seek here — the single audible seek happens on release, in exitScrub().
        }
        field.onScrubEnded = { [weak self] in self?.exitScrub() }
        // Whole-bar pan stole the touch (e.g. a 2nd finger for volume): drop the scrub, don't seek.
        field.onScrubCancelled = { [weak self] in self?.resetScrubUI() }

        var views: [NSView] = []
        if controls { views.append(NowPlayingItem.mediaButton("skip-back", "⏮", self, #selector(tapPrev))) }
        views.append(field)
        if controls { views.append(NowPlayingItem.mediaButton("skip-forward", "⏭", self, #selector(tapNext))) }

        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.distribution = .fill
        stack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        self.view = stack

        subscribe()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used — this app builds its UI in code")
    }

    // MARK: - Lifecycle

    /// The subscription fires immediately with the latest state, then on every publish, and it
    /// (re)starts the controller's polling.
    private func subscribe() {
        if visualWorkHandle == nil {
            visualWorkHandle = PresenceMonitor.shared.observe(\.shouldDoVisualWork) { [weak self] ok in
                self?.visualWorkChanged(ok)
            }
        }
        guard token == nil else { return }
        token = NowPlayingController.shared.subscribe { [weak self] now in self?.apply(now) }
    }

    /// The last subscriber leaving lets the controller stop polling (and its scripts).
    private func unsubscribe() {
        if let token { NowPlayingController.shared.unsubscribe(token) }
        token = nil
        visualWorkHandle?.cancel()
        visualWorkHandle = nil
    }

    /// Decorative motion follows the power state: the carousel stops and the marquee parks at
    /// once when it turns off, and both pick up again from the latest state when it turns on.
    private func visualWorkChanged(_ ok: Bool) {
        guard ok != visualWorkOK else { return }
        visualWorkOK = ok
        if !ok { stopCarouselTimer() }
        if !scrubbing { applyDisplayMode() } else { scheduleMarquee() }
    }

    func suspend() {
        guard !isSuspended, !isTornDown else { return }
        isSuspended = true
        unsubscribe()
        stopCarouselTimer()
        scheduleMarquee()   // stops it
    }

    func resume() {
        guard isSuspended, !isTornDown else { return }
        isSuspended = false
        marquee.restart(now: CACurrentMediaTime())
        applyMarquee()
        subscribe()   // repaints from the latest state, restarts the carousel if it's playing
        scheduleMarquee()
    }

    func tearDown() {
        isTornDown = true
        unsubscribe()
        stopCarouselTimer()
        scheduleMarquee()   // stops it
    }

    private func apply(_ now: NowPlaying) {
        let newSubtitle = NowPlayingItem.subtitleText(for: now)
        let newTitle = NowPlayingItem.titleText(for: now)
        // A browser video can momentarily report no title — Netflix removes its title overlay
        // from the DOM when the on-screen controls auto-hide mid-episode. Keep the last shown
        // text in that case instead of blinking to "—", so the episode stays put while it's
        // playing. Crucially this holds only WITHIN one source: a blank-titled read from a
        // different source is a swap and must repaint, or the labels keep the old source's
        // track while the art and scrubber move to the new one.
        let hold = shouldHoldPreviousText(
            newTitle: newTitle, newSource: now.source, isPlaying: now.isPlaying,
            sourceSite: now.sourceSite, previousTitle: titleLabel.stringValue,
            previousSource: shownSource)
        if !hold {
            shownSource = now.source
            // Only real text changes repaint and restart the marquee. The controller publishes on
            // every poll (the position moves while playing); restarting on each one snapped long
            // titles back to the start before they ever finished scrolling.
            let text = Marquee.Text(title: newTitle, subtitle: newSubtitle, source: now.source.rawValue)
            if text != shownText {
                shownText = text
                subtitleLabel.stringValue = newSubtitle
                titleLabel.stringValue = newTitle
                remeasureMarquee()
            }
        }
        if !scrubbing { progress.fraction = CGFloat(now.progress) }
        lyricsModeCache = UserDefaults.standard.bool(forKey: Self.lyricsModeDefaultsKey)
        // Lyrics mode repaints every poll tick so the line tracks the playhead; normal
        // mode just keeps title/subtitle in sync (applyDisplayMode also re-fetches when
        // the TRACK changed, which is what makes a new song load its lyrics).
        if !scrubbing { applyDisplayMode() }
    }

    private static func mediaButton(_ icon: String, _ fallback: String, _ target: AnyObject, _ action: Selector) -> NSButton {
        if let image = IconLibrary.image(named: icon) {
            return NSButton(image: image, target: target, action: action)
        }
        return NSButton(title: fallback, target: target, action: action)
    }

    /// The small top line. Music: "Artist · Album". A browser video prefixes its site, so a
    /// YouTube clip reads "YouTube · channel" and a Netflix episode "Netflix · Show · S1:E1"
    /// (sourceSite is empty for the music players, so their line is unchanged). Any empty part is
    /// dropped; empty (not a dash) when stopped — the title line's dash already carries that.
    private static func subtitleText(for now: NowPlaying) -> String {
        guard now.state != .stopped else { return "" }
        return [now.sourceSite, now.artist, now.album].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private static func titleText(for now: NowPlaying) -> String {
        guard now.state != .stopped, !(now.artist.isEmpty && now.title.isEmpty) else { return "—" }
        return now.title.isEmpty ? now.artist : now.title
    }

    /// Double-tap, self-contained: each tap schedules its own play/pause via asyncAfter,
    /// stamped with the tap time. A second tap inside the window stamps `lastTapDate = nil`,
    /// so the first tap's closure sees a mismatch and does nothing — nothing external
    /// (polls, tickers, mode switches) can eat or delay it.
    ///
    /// The window follows the USER'S SYSTEM double-click speed (System Settings → mouse),
    /// capped at 0.45s so a deliberate single-tap pause never feels laggy. A fixed 0.32s
    /// guess was too tight for Touch Bar taps — the second tap regularly landed 300-400ms
    /// after the first, missing the window: the queued pause fired, then the late second tap
    /// queued a resume. Pause-blip, no lyrics.
    private func handleTap() {
        let now = Date()
        if let last = lastTapDate, now.timeIntervalSince(last) < Self.doubleTapWindow {
            // Second tap of a pair: invalidate the queued play/pause, toggle lyrics mode.
            lastTapDate = nil
            lyricsMode.toggle()
            return
        }
        lastTapDate = now
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.doubleTapWindow) { [weak self] in
            guard let self, self.lastTapDate == now else { return }   // superseded by 2nd tap
            self.lastTapDate = nil
            NowPlayingController.shared.playPause()
        }
    }

    /// The user's configured double-click interval, capped so single taps stay responsive.
    private static var doubleTapWindow: TimeInterval {
        min(0.45, max(0.3, NSEvent.doubleClickInterval))
    }

    /// Rebuilds which overlay is visible for the current mode + track state. Called on mode
    /// change, track change, and each poll tick while lyrics mode is on.
    ///
    /// Deliberately does NOT touch the pending-tap state: this runs on every 2 s republish tick,
    /// and cancelling there would eat the first tap of a double-tap most of the time.
    private func applyDisplayMode() {
        // Lyrics are a MUSIC feature: LRCLIB matches songs, not YouTube/Netflix videos.
        // A browser source always shows the plain title (and drops out of lyrics mode so
        // the mode is "off" rather than lurking when you switch back to Spotify).
        if !lyricsMode || NowPlayingController.shared.latest.source != .music || !beginLyricFetch() {
            if lyricsMode, NowPlayingController.shared.latest.source == .browser { lyricsMode = false }
            showTitle()
            return
        }
        paintLyric()
    }

    private func showTitle() {
        carousel.isHidden = true
        stopCarouselTimer()
        subtitleLabel.isHidden = false
        titleLabel.isHidden = false
        scheduleMarquee()
    }

    /// Ensures lines are loaded for the current track. Returns false when there's nothing to
    /// load — unknown track length, missing artist/title — so lyrics mode can't stick onto a
    /// source that will never have words.
    private func beginLyricFetch() -> Bool {
        let now = NowPlayingController.shared.latest
        guard now.duration > 0, !now.artist.isEmpty, !now.title.isEmpty else { return false }
        let key = "\(now.artist)|\(now.title)|\(Int(now.duration))"
        if key != lyricKey {
            lyricKey = key
            lyricLines = nil
            let availability = LyricsService.shared.lyrics(
                artist: now.artist, title: now.title, duration: now.duration) { [weak self] lines in
                // Late completion: only adopt if THIS track is still the one shown.
                guard let self,
                      self.lyricKey == "\(now.artist)|\(now.title)|\(Int(now.duration))" else { return }
                self.lyricLines = lines
                if self.lyricsMode { self.applyDisplayMode() }
            }
            // A track fetched earlier this session answers at once and never calls the completion,
            // so the lines have to be taken from the answer or a replay would show no words.
            if case .loaded(let lines) = availability { lyricLines = lines }
        }
        return true
    }

    /// The whole lyrics feature, post-rebuild: feed the stateless carousel the sheet and the
    /// playhead; it derives every frame. A 30fps timer keeps it moving while playing; paused, the
    /// playhead holds still, so this one paint per poll is all it gets.
    private func paintLyric() {
        guard let lines = lyricLines, !lines.isEmpty else {
            showTitle()
            return
        }
        // Re-read every poll (not every frame), so `defaults write … lyricsExtraDelay` lands live.
        carousel.show(lines: lines,
                      extraDelay: UserDefaults.standard.double(forKey: Self.lyricsExtraDelayDefaultsKey))
        carousel.position = ratchetedPlayhead(now: CFAbsoluteTimeGetCurrent())
        carousel.isHidden = false
        subtitleLabel.isHidden = true
        titleLabel.isHidden = true
        progress.isHidden = true
        scrubTimeLabel.isHidden = true
        scheduleMarquee()   // the title is hidden: no marquee
        startCarouselTimer()
    }

    /// Playhead fed to the carousel, RATCHETED to be monotonic within one track. The raw
    /// estimate can overshoot a lyric boundary (Spotify's reported position leads the audible
    /// vocal + poll timestamps land after sampling), flipping the next line in early — and
    /// then the confirming poll arrives with a raw position still BEFORE that boundary, so
    /// the un-ratcheted view snapped BACK to the previous line ("early, snap, on-time,
    /// early…" per boundary). Backward jitter smaller than `ratchetSlack` is absorbed (hold
    /// until truth catches up); anything larger is a real seek / new track and passes through.
    private var lyricPlayheadRatchet: Double = 0
    private var lyricRatchetKey: String = ""
    private static let ratchetSlack: Double = 3

    private func ratchetedPlayhead(now: CFAbsoluteTime) -> Double {
        let raw = lyricsPlayhead(now: now)
        let latest = NowPlayingController.shared.latest
        let key = "\(latest.artist)|\(latest.title)|\(Int(latest.duration))"
        if key != lyricRatchetKey || scrubbing {
            lyricRatchetKey = key
            lyricPlayheadRatchet = raw
            return raw
        }
        if raw < lyricPlayheadRatchet, lyricPlayheadRatchet - raw < Self.ratchetSlack {
            return lyricPlayheadRatchet
        }
        lyricPlayheadRatchet = raw
        return lyricPlayheadRatchet
    }

    /// Extrapolated playhead in seconds: the RAW poll position plus the wall-clock elapsed
    /// since that poll (elapsed added only while playing). Deliberately does NOT go through
    /// `currentFractionEstimate()` — that estimator ALREADY adds the elapsed time, so routing
    /// its result through here too double-counted: the lyric playhead ran up to 2× speed
    /// between polls and snapped ~1.6s backward every time a fresh poll landed (the "glides,
    /// then snaps" bug). The scrub/progress bars consume the estimator directly (single-
    /// counted), which is why they never showed it.
    private func extrapolatedPosition(now: CFAbsoluteTime) -> Double {
        let latest = NowPlayingController.shared.latest
        guard latest.duration > 0 else { return 0 }
        var position = latest.position
        if latest.isPlaying {
            position += now - NowPlayingController.shared.latestUpdatedAt
        }
        return min(max(position, 0), latest.duration)
    }

    /// Extrapolated playhead for LYRICS: the unbiased clock (see extrapolatedPosition).
    /// Line-timing aesthetics are owned by LyricsCarouselView's tempo-proportional takeover
    /// delay — instrumented on 2026-08-23 the clock crosses LRCLIB stamps within +0.01..0.03s,
    /// so no constant bias is wanted here.
    private func lyricsPlayhead(now: CFAbsoluteTime) -> Double {
        max(0, extrapolatedPosition(now: now))
    }

    /// 30fps only while the song plays, the bar can be seen and the Mac isn't saving power.
    /// Paused, the playhead can't move, so there is nothing to animate; the next publish (a
    /// resume, a seek) restarts it.
    private func startCarouselTimer() {
        guard carouselTimer == nil, !isSuspended, !isTornDown, visualWorkOK,
              NowPlayingController.shared.latest.isPlaying else { return }
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.carouselTick()
        }
        timer.tolerance = 1.0 / 300.0
        RunLoop.main.add(timer, forMode: .common)
        carouselTimer = timer
    }

    private func carouselTick() {
        guard lyricsMode, !scrubbing, visualWorkOK, NowPlayingController.shared.latest.isPlaying else {
            stopCarouselTimer()
            return
        }
        carousel.position = ratchetedPlayhead(now: CFAbsoluteTimeGetCurrent())
    }

    private func stopCarouselTimer() {
        carouselTimer?.invalidate()
        carouselTimer = nil
    }

    private func beginScrub() {
        carousel.isHidden = true
        stopCarouselTimer()
        scrubbing = true
        scheduleMarquee()   // the title is hidden while scrubbing
        // A FRESH position (extrapolated from the last poll + wall-clock), not the ≤2s-stale poll
        // value, so a commit-on-release scrub starts from where the playhead actually is.
        scrubFraction = CGFloat(NowPlayingController.shared.currentFractionEstimate())
        scrubStartFraction = scrubFraction
        scrubLastX = nil
        scrubSpeed = 0
        progress.fraction = scrubFraction
        updateScrubTime()
        progress.isHidden = false
        scrubTimeLabel.isHidden = false
        subtitleLabel.isHidden = true
        titleLabel.isHidden = true
    }

    private func exitScrub() {
        // Commit ONCE, on release — but only if the cursor actually moved. A hold-to-peek with no
        // drag must not seek: that would rewind to the frozen anchor (the track has played on) and
        // re-buffer for nothing. The 0.0005 epsilon ignores sub-frame jitter.
        if scrubbing, abs(scrubFraction - scrubStartFraction) > 0.0005 {
            NowPlayingController.shared.seek(toFraction: Double(scrubFraction))
        }
        resetScrubUI()
    }

    /// Tear down the scrub overlay WITHOUT seeking — used when the whole-bar pan claims the touch
    /// (e.g. a second finger lands to change volume), so an aborted scrub doesn't jump the song.
    private func resetScrubUI() {
        scrubbing = false
        progress.isHidden = true
        scrubTimeLabel.isHidden = true
        // Drop the lyric ratchet: a committed seek moved the playhead arbitrarily (including
        // short backward jumps the ratchet would otherwise "absorb" as jitter).
        lyricRatchetKey = ""
        // Back to whatever the mode says — title normally, lyric line in lyrics mode.
        applyDisplayMode()
    }

    /// Live "M:SS / M:SS" of the scrub target vs track length — computed locally from the known
    /// duration, so it costs nothing (no AppleScript) and can update on every drag sample.
    private func updateScrubTime() {
        let duration = NowPlayingController.shared.latest.duration
        guard duration > 0 else { scrubTimeLabel.stringValue = ""; return }
        scrubTimeLabel.stringValue = "\(NowPlayingItem.mmss(Double(scrubFraction) * duration)) / \(NowPlayingItem.mmss(duration))"
    }

    private static func mmss(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    @objc private func tapPrev() { NowPlayingController.shared.previous() }
    @objc private func tapNext() { NowPlayingController.shared.next() }

    /// Measures the title against the field's actual resolved width (which can be wider than
    /// `fieldWidth`, its floor — see the width constraint above). The marquee restarts only if the
    /// text or a width really changed; the same text re-measured leaves a running scroll alone.
    private func remeasureMarquee() {
        guard let shownText, !isTornDown else { return }
        let containerWidth = field.bounds.width > 0 ? field.bounds.width : fieldWidth
        let textWidth = titleLabel.intrinsicContentSize.width
        if marquee.update(text: shownText, textWidth: Double(textWidth), containerWidth: Double(containerWidth),
                          now: CACurrentMediaTime()) {
            applyMarquee()
        }
        scheduleMarquee()
    }

    private func applyMarquee() {
        titleLeading.constant = CGFloat(marquee.offset)
        titleLabel.alphaValue = CGFloat(marquee.alpha)
    }

    /// Arms exactly the timer the marquee needs now: 30fps while the title moves, a single
    /// wake-up at the end of a pause, and none when the title fits, is hidden (scrub, lyrics),
    /// nobody can see the bar, nothing plays or the Mac is saving power.
    ///
    /// A paused track keeps its title, so without the playback test a long title cycled at 30fps
    /// for as long as the bar showed, with nothing playing. Parking is an edge, both ways: pausing
    /// puts the title back at its start (never frozen mid-scroll or mid-fade), and resuming starts
    /// the cycle afresh rather than letting the stale wake-up replay the time spent paused.
    private func scheduleMarquee() {
        let moving = visualWorkOK && NowPlayingController.shared.latest.isPlaying
        if moving == marqueeParked, marquee.phase != .fits {
            marquee.restart(now: CACurrentMediaTime())
            applyMarquee()
        }
        marqueeParked = !moving
        let idle = isSuspended || isTornDown || scrubbing || titleLabel.isHidden || !moving
        let wake: Marquee.Wake = idle ? .never : marquee.wake
        guard wake != marqueeWake || (wake != .never && marqueeTimer == nil) else { return }
        marqueeWake = wake
        marqueeTimer?.invalidate()
        marqueeTimer = nil
        let timer: Timer
        switch wake {
        case .never:
            return
        case .frames:
            timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                self?.marqueeTick()
            }
            timer.tolerance = 1.0 / 300.0
        case .at(let time):
            // A hair past the phase's end, so the tick never lands just short of it.
            let delay = max(0, time - CACurrentMediaTime()) + 0.01
            timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
                guard let self else { return }
                self.marqueeTimer = nil   // spent; let the tick arm whatever comes next
                self.marqueeTick()
            }
            timer.tolerance = max(0.05, delay * 0.1)
        }
        RunLoop.main.add(timer, forMode: .common)
        marqueeTimer = timer
    }

    private func marqueeTick() {
        marquee.tick(now: CACurrentMediaTime())
        applyMarquee()
        scheduleMarquee()
    }
}

/// A simple horizontal progress bar: a dim track with an accent-coloured fill.
final class ProgressBarView: NSView {
    var fraction: CGFloat = 0 {
        didSet { if fraction != oldValue { needsDisplay = true } }
    }

    override var allowsVibrancy: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let radius = bounds.height / 2
        NSColor.tertiaryLabelColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()

        let fillWidth = max(bounds.height, bounds.width * min(1, max(0, fraction)))
        let fillRect = NSRect(x: 0, y: 0, width: fillWidth, height: bounds.height)
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: fillRect, xRadius: radius, yRadius: radius).fill()
    }
}
