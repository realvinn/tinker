import AppKit
import Carbon.HIToolbox
import SwiftUI
import TinkerCore

/// Per-app audio toy: per-app volume, mute and output routing for every app that plays sound, and
/// shortcuts that raise, lower or mute the app in front (with a HUD). The mixer, the list of apps
/// with their controls, is the Mixer page of the Tinker panel (`PanelMixerSource`, below); the toy
/// has no menu-bar item of its own.
///
/// The mixer costs nothing while closed: its SwiftUI view exists only while the panel's Mixer page
/// shows, device levels are followed by listeners registered on open and removed on close, snapshots
/// publish only when the rows really changed, and the one timer (a row kept for having played
/// recently running out) runs only while it is open. Timed mutes hold a wall-clock timer and exit
/// watches only while one is pending (`TimedMuteKeeper`).
final class PerAppAudioToy: NSObject, Toy, ToyViewProviding {
    /// Default keys: ⌃⌥⌘↑ and ⌃⌥⌘↓ for the front app's volume, ⌃⌥⌘0 for its mute. None is a macOS
    /// shortcut (the only ⌃⌥⌘ digit there is 8, Invert Colors) or a common window manager's (they
    /// take ⌃⌥ arrows, and ⌃⌥⌘← → to move a window between displays); ⌃⌥⌘M is Sound Devices'
    /// microphone mute and ⌃⌥⌘O its output switch. The timed mute has none: the memorable ⌃⌥⌘
    /// letters collide with apps or VoiceOver (VO-⌘-letter), and the row menu offers it too.
    static let descriptor = ToyDescriptor(
        metadata: ToyMetadata(id: "per-app-audio", name: "Per-App Audio", symbol: "speaker.wave.2",
                              summary: "Per-app volume, mute, and output routing."),
        restCost: .audio,   // taps re-render every app the user has adjusted
        // Informational only: never gate `activate()` on it (see `PermissionGate`). The first tap
        // start is what asks, and a denial is explained by the mixer's notice row, so the toy has
        // to run either way.
        permissionRequirements: [.audioCapture],
        shortcuts: [
            ToyShortcutSpec(id: AppAudioShortcut.volumeUp.rawValue, title: "Raise the front app's volume",
                            defaultKey: KeyCombo(keyCode: UInt16(kVK_UpArrow), modifiers: [.control, .option, .command])),
            ToyShortcutSpec(id: AppAudioShortcut.volumeDown.rawValue, title: "Lower the front app's volume",
                            defaultKey: KeyCombo(keyCode: UInt16(kVK_DownArrow), modifiers: [.control, .option, .command])),
            ToyShortcutSpec(id: AppAudioShortcut.toggleMute.rawValue, title: "Mute or unmute the front app",
                            defaultKey: KeyCombo(keyCode: UInt16(kVK_ANSI_0), modifiers: [.control, .option, .command])),
            ToyShortcutSpec(id: AppAudioShortcut.timedMute.rawValue,
                            title: "Mute the front app for 15 minutes, or unmute it"),
        ])
    var isEnabled = false

    /// How long device levels read back from the HAL are ignored after a slider move.
    private static let levelHold: TimeInterval = 1

    private let engine = ProcessTapEngine()
    private let state = AudioMixerState()
    private let model = AudioMixerModel(store: DefaultsStore())
    /// True while the panel's Mixer page shows the rows. The engine follows every app, and the
    /// device levels and expiry timers run, only then.
    private var mixerOpen = false
    /// Uptime of the last device-slider move, so the watcher's read-backs leave the value alone
    /// while the user is still dragging it.
    private var lastUserWriteAt: TimeInterval = 0
    /// Hardware volume writes, coalesced onto a worker so a drag can't stall the mixer.
    private let deviceWriter = DeviceVolumeWriter()
    /// Follows device levels and the device list while the mixer is open.
    private let deviceWatcher = DeviceVolumeWatcher()
    /// Devices currently carrying one of our software gains. A device that drops
    /// out of this set has lost its slider, so its taps must be told to stop
    /// attenuating — otherwise the audio stays turned down with no way back.
    private var softwareGainUIDs: Set<String> = []
    private let scheduler = QueueScheduler(queue: .main)
    /// The next recent row's expiry, booked only while the mixer is open, and when it is due.
    private var expiryWork: ScheduledWork?
    private var expiryDue: TimeInterval?
    /// "Mute for 15 Minutes / 1 Hour / Until It Quits", saved across relaunches.
    private let timedMutes = TimedMuteKeeper(store: DefaultsStore())
    /// The app the shortcuts act on.
    private let frontApp = FrontAudioAppFinder()

    func activate() {
        // Engine reads persisted settings when creating taps; UI reflects live levels.
        engine.settingsFor = { [model] bundleID in model.settings(for: bundleID) }
        engine.deviceGainFor = { [weak self] uid in self?.softwareGain(for: uid) ?? 1 }
        state.settingsFor = { [model] key in model.settings(for: key) }
        // Rows ask only on main (engine snapshots arrive there), for apps the engine doesn't name.
        state.nameFor = { key in MainActor.assumeIsolated { AppDirectory.shared.name(key: key) } }
        state.setPrefs(model.prefs(showHidden: false))
        engine.onSnapshot = { [weak self] snapshot in
            guard let self else { return }
            // A pure comparison when nothing changed: no publish, so no layout, open or closed.
            // The route picker's devices come from here too: the engine follows the device list.
            let changed = self.state.update(snapshot, now: self.scheduler.now)
            guard self.mixerOpen else { return }
            if changed { self.deviceWatcher.update(routes: self.state.routes) }
            self.bookExpiry()
        }
        engine.onTapStart = { [weak self] report in
            // Most starts change nothing (they succeed, as the last one did): skip the TCC lookup.
            guard PermissionsManager.recordAudioTapStart(report) else { return }
            DispatchQueue.main.async { self?.refreshCaptureNotice() }
        }
        state.onChange = { [weak self] change in
            guard let self else { return }
            // Persist first: the engine re-reads the saved settings. A slider move on a muted app
            // carries the unmute with it, or the engine would keep re-applying the saved mute.
            self.model.apply(change)
            // Muted or unmuted by hand: a pending timed mute no longer says when to unmute.
            if change.changesMute { self.timedMutes.clear(change.key) }
            if change.affectsEngine { self.engine.applySettings(bundleID: change.key) }
            // This route (or skip-list change) may have added or emptied a device row.
            if change.reroutes, self.mixerOpen { self.deviceWatcher.update(routes: self.state.routes) }
            // Never Control: an open Settings page lists the skip list too.
            if change.changesBypass {
                NotificationCenter.default.post(name: AudioSkipListSection.mixerChanged, object: nil)
            }
            self.bookExpiry()
            ToyWidgetSignal.post(Self.descriptor.id)   // the Touch Bar's front-app level
        }
        state.onDeviceVolume = { [weak self] change in
            guard let self else { return }
            // Claim the value: read-backs must not land over a live drag.
            self.lastUserWriteAt = ProcessInfo.processInfo.systemUptime
            self.deviceWatcher.holdLevels(for: Self.levelHold)
            if change.isHardware {
                // Off the main thread, latest value wins: the write is a slow
                // blocking round trip and the drag issues one per pointer event.
                self.deviceWriter.write(change.volume, uid: change.uid, unmute: change.unmute)
            } else {
                self.model.setDeviceGain(change.volume, for: change.uid)
                self.engine.applyDeviceGain(uid: change.uid)
            }
        }
        state.onOpenCaptureSettings = { PermissionsManager.openSettings(for: .audioCapture) }
        state.onTimedMute = { [weak self] key, choice in self?.mute(key, for: choice) }
        deviceWatcher.onSnapshot = { [weak self] snapshot in self?.applyDevices(snapshot) }
        timedMutes.onChange = { [weak self] ends in self?.state.setTimedMutes(ends) }
        timedMutes.onExpire = { [weak self] keys in keys.forEach { self?.endTimedMute($0) } }
        // Before the engine: a mute that ran out while Tinker was off is lifted before any tap
        // is built for it.
        timedMutes.start()
        frontApp.start()
        refreshCaptureNotice()   // so the first open already knows
        engine.start()   // first tap start triggers the System Audio Recording prompt
    }

    /// The software gain audio bound for `uid` should carry. The persisted value
    /// counts only while that device would still earn a row of its own; unity
    /// otherwise, because a gain the mixer shows no slider for is an attenuation
    /// the user can neither see nor undo (and it survives relaunch).
    ///
    /// Derived from the live HAL state rather than the published rows, so it is
    /// right even when asked before the first device snapshot — the engine
    /// seeds a tap's gain during `engine.start()`.
    private func softwareGain(for uid: String) -> Float {
        let hasHardware = OutputDeviceVolume.deviceID(forUID: uid)
            .map { OutputDeviceVolume.hasSettableVolume($0) } ?? false
        guard AudioRouting.carriesSoftwareGain(uid: uid,
                                               defaultUID: caDefaultOutputDeviceUID(),
                                               connected: caOutputDevices().map { $0.uid },
                                               hasHardwareVolume: hasHardware)
        else { return 1 }
        return model.deviceGain(for: uid)
    }

    /// Rebuild the DEVICES section and the route picker from a watcher snapshot: which
    /// routed-away devices earn a row (Spec 9 §3) and, for each, where its level actually lives —
    /// the hardware control if the device has a settable one, otherwise our own software gain.
    private func applyDevices(_ snapshot: DeviceVolumeWatcher.Snapshot) {
        guard mixerOpen else { return }
        // A device that quantises the scalar we just wrote reads back a slightly
        // different value; adopting it mid-drag snaps the bar under the user's
        // finger. Hold the levels for a second after a move — the list still updates,
        // and the watcher re-reads once the hold is over.
        let holding = ProcessInfo.processInfo.systemUptime - lastUserWriteAt < Self.levelHold
        let rows = MixerRows.deviceRows(sliderUIDs: snapshot.sliderUIDs,
                                        names: snapshot.names,
                                        hardware: snapshot.levels,
                                        softwareGain: { [model] in model.deviceGain(for: $0) },
                                        held: holding ? state.devices : [])
        // A gain and its slider have to come and go together. When a device stops
        // earning a software row — unplugged, made the system default, or found to
        // have a real volume control — the taps still folding its gain into their
        // render have to be told, or the app plays attenuated with nothing left in
        // the mixer to raise it. The reverse edge restores the gain just as quietly.
        let softwareNow = Set(rows.filter { !$0.isHardware }.map { $0.uid })
        for uid in softwareGainUIDs.symmetricDifference(softwareNow) { engine.applyDeviceGain(uid: uid) }
        softwareGainUIDs = softwareNow
        state.setDevices(rows)
    }

    /// Re-asks TCC off the main thread (about 4 ms a lookup, measured on 27.0) and publishes the
    /// notice only if it changed; the mixer shows the last answer in the meantime.
    private func refreshCaptureNotice() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let notice = AudioCaptureNotice.notice(for: PermissionsManager.lookUpAudioCaptureState())
            DispatchQueue.main.async { self?.state.setCaptureNotice(notice) }
        }
    }

    /// Settings' skip list changed these keys: the engine re-reads their settings, and the mixer
    /// its lists.
    fileprivate func skipListChanged(_ keys: [String]) {
        for key in keys { engine.applySettings(bundleID: key) }
        state.setPrefs(model.prefs(showHidden: false))
        if mixerOpen { deviceWatcher.update(routes: state.routes) }
    }

    /// Books a resync for when the next row kept for having played recently runs out. Only while
    /// the mixer is open: closed, nothing shows, and the next open's first snapshot prunes.
    private func bookExpiry() {
        let due = mixerOpen ? state.nextExpiry : nil
        // Snapshots come about 15 times a second while the meters run: most change nothing here.
        guard due != expiryDue else { return }
        cancelExpiry()
        guard let due else { return }
        expiryDue = due
        expiryWork = scheduler.schedule(after: max(0, due - scheduler.now)) { [weak self] in
            guard let self else { return }
            self.expiryWork = nil
            self.expiryDue = nil
            if self.state.resync(now: self.scheduler.now) { self.deviceWatcher.update(routes: self.state.routes) }
            self.bookExpiry()
        }
    }

    private func cancelExpiry() {
        expiryWork?.cancel()
        expiryWork = nil
        expiryDue = nil
    }

    func deactivate() {
        timedMutes.stop()   // pending ones stay saved; the next activate picks them up
        frontApp.stop()
        engine.stop()
        softwareGainUIDs.removeAll()   // no taps left to hold a gain; re-derived on activate
        // The panel's Mixer page can still be open when the toy is switched off: it has nothing
        // left to show, so drop what it holds now (`endPanelMixer` tolerates the second end).
        stopShowingMixer()
    }

    // MARK: - Shortcuts and timed mutes

    /// Hotkeys arrive on main (`CarbonHotkeyCenter`).
    func handleShortcut(id: String) {
        guard let shortcut = AppAudioShortcut(rawValue: id) else { return }
        MainActor.assumeIsolated { adjustFrontApp(shortcut) }
    }

    // MARK: Touch Bar widget

    /// The front app and what is saved for it, for the Touch Bar's front-app volume widget. Read
    /// from the same finder and model the shortcuts use; nothing is polled or cached here.
    struct FrontAppReading: Equatable {
        let key: String
        let name: String
        let volume: Float
        let muted: Bool
        /// On the skip list: not controlled, so the widget shows no level.
        let bypassed: Bool
    }

    @MainActor
    func frontAppReading() -> FrontAppReading? {
        guard let app = frontApp.current() else { return nil }
        let settings = model.settings(for: app.key)
        return FrontAppReading(key: app.key, name: state.row(key: app.key)?.name ?? app.name,
                               volume: settings.clampedVolume, muted: settings.muted,
                               bypassed: settings.bypassed)
    }

    /// The widget's tap: the mute shortcut's own path (save, tell the engine, HUD).
    @MainActor
    func toggleFrontAppMuteFromTouchBar() {
        adjustFrontApp(.toggleMute)
    }

    /// The widget's hold-and-slide: sets `key`'s volume (0 to 200%), unmuting it when the slide
    /// raises a muted app. `key` is pinned by the caller at the start of the hold, so a slide that
    /// outlives a change of front app keeps driving the app it began on. Saved and applied exactly
    /// as the shortcuts do; the HUD is the slide's own, so none is shown here.
    @MainActor
    func setAppVolumeFromTouchBar(key: String, volume: Float, unmute: Bool) {
        let before = model.settings(for: key)
        guard !before.bypassed else { return }
        let clamped = min(AppAudioSettings.volumeRange.upperBound,
                          max(AppAudioSettings.volumeRange.lowerBound, volume))
        if clamped != before.volume { model.setVolume(clamped, for: key) }
        if unmute, before.muted {
            model.setMuted(false, for: key)
            timedMutes.clear(key)   // a hand unmute ends any timed mute, as in the mixer
        }
        engine.applySettings(bundleID: key)
        state.reload(key: key)
        ToyWidgetSignal.post(Self.descriptor.id)
    }

    /// Raises, lowers or mutes the front app, playing or not, and shows the result. The same path
    /// as a mixer edit made elsewhere: save, tell the engine, refresh an open row.
    @MainActor
    private func adjustFrontApp(_ shortcut: AppAudioShortcut) {
        guard let app = frontApp.current() else {
            let hud = AppAudioHUD.noApp
            GlassHUD.shared.show(symbol: hud.symbol, title: hud.title, subtitle: hud.subtitle)
            return
        }
        let before = model.settings(for: app.key)
        let after = shortcut.apply(to: before)
        var timedEnd: TimedMuteEnd?
        if after != before {
            if after.volume != before.volume { model.setVolume(after.volume, for: app.key) }
            if after.muted != before.muted {
                model.setMuted(after.muted, for: app.key)
                // A mute or unmute ends any timed mute; the timed-mute key's mute starts its own.
                if after.muted, let choice = shortcut.timedChoice,
                   let end = TimedMuteKeeper.end(for: choice, pid: nil) {
                    timedMutes.mute(app.key, until: end)
                    timedEnd = end
                } else {
                    timedMutes.clear(app.key)
                }
            }
            engine.applySettings(bundleID: app.key)
            state.reload(key: app.key)
        }
        // The mixer's name when it has a row (it names daemons and helpers better).
        let hud = AppAudioHUD(name: state.row(key: app.key)?.name ?? app.name, settings: after,
                              mutedUntil: timedEnd?.text(now: Date()))
        GlassHUD.shared.show(symbol: hud.symbol, title: hud.title, subtitle: hud.subtitle,
                             level: hud.level, maxLevel: AppAudioHUD.maxLevel)
        ToyWidgetSignal.post(Self.descriptor.id)
    }

    /// The row menu's "Mute for …". "Until it quits" needs the app's running process: without one
    /// (it quit since the menu opened) nothing changes, rather than a mute with no end.
    private func mute(_ key: String, for choice: TimedMuteChoice) {
        guard let row = state.row(key: key), !row.isBypassed else { return }
        let pid = choice.duration == nil ? state.runningPID(for: key) : nil
        guard let end = TimedMuteKeeper.end(for: choice, pid: pid) else {
            NSSound.beep()
            return
        }
        // Mutes through the row, which persists and applies it (and clears any earlier timer);
        // an app muted already just gets its timer.
        state.setMuted(true, key: key)
        timedMutes.mute(key, until: end)
    }

    /// A timed mute ran out: unmute, unless something already did.
    private func endTimedMute(_ key: String) {
        guard model.settings(for: key).muted else { return }
        model.setMuted(false, for: key)
        engine.applySettings(bundleID: key)
        state.reload(key: key)
        ToyWidgetSignal.post(Self.descriptor.id)
    }

    // MARK: - Showing the mixer

    /// Everything that runs only while the mixer can be seen, begun when the panel's Mixer page
    /// turns up. Idempotent.
    private func startShowingMixer() {
        let alreadyShowing = mixerOpen
        mixerOpen = true
        engine.setMixerVisible(true)   // follow every app while the mixer can be seen
        // Rows that ran out while it was closed go now; the rest get their timer back.
        state.resync(now: scheduler.now)
        bookExpiry()
        refreshCaptureNotice()
        // Device levels move behind our back (Control Centre, an AirPods stem),
        // so follow them while the user can see them — and only then.
        if alreadyShowing {
            deviceWatcher.update(routes: state.routes)
        } else {
            deviceWatcher.start(routes: state.routes)
        }
    }

    /// Ends what `startShowingMixer` began. Idempotent: the panel closing and the toy being
    /// switched off may both end it.
    private func stopShowingMixer() {
        mixerOpen = false
        cancelExpiry()
        engine.setMixerVisible(false)   // back to following only controlled apps, after a grace
        deviceWatcher.stop()
    }

    func makeSettingsView() -> AnyView {
        // Sections only: the pane's header already names the permission.
        AnyView(Group {
            PerAppAudioToy.mixerSection
            AudioSkipListSection(model: model) { [weak self] keys in self?.skipListChanged(keys) }
        })
    }

    fileprivate static var mixerSection: some View {
        Section {
            // One row (a VStack), not one per sentence: three short facts read together rather
            // than as separate list rows.
            VStack(alignment: .leading, spacing: 8) {
                Text("Press Mixer on the Sound card in the Tinker panel to open the mixer: per-app volume "
                     + "up to 200%, mute, and output routing.")
                Text("An app's … button mutes it for a while, pins it, hides it, resets it, or stops "
                     + "Tinker controlling it.")
                    .foregroundStyle(.secondary)
                Text("The shortcuts below raise, lower or mute the app in front, 10% a press, even before "
                     + "it plays. Routing an app elsewhere adds a Devices section for turning that device up.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Mixer")
        }
    }
}

// MARK: ToyStoredSettingsProviding

extension PerAppAudioToy: ToyStoredSettingsProviding {
    /// The skip list lives in defaults, so it stays editable while the toy is off; the engine reads
    /// it when it starts.
    static func makeStoredSettingsView() -> AnyView {
        AnyView(Group {
            mixerSection
            AudioSkipListSection(model: AudioMixerModel(store: DefaultsStore())) { _ in }
        })
    }
}

// MARK: - Tinker panel

/// The Mixer page of the Tinker panel is where the mixer lives: every app's row, from this toy's
/// state, while the page is turned to. The panel is already on screen, so the page has nothing to
/// anchor to, no status-item session to begin and no activation to arrange.
extension PerAppAudioToy: PanelMixerSource {
    func beginPanelMixer() -> AudioMixerState {
        startShowingMixer()
        return state
    }

    func endPanelMixer() {
        stopShowingMixer()
    }
}
