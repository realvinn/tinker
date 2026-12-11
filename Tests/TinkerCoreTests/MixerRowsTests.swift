import Foundation
import Testing
@testable import TinkerCore

private let spotify = "com.spotify.client"
private let safari = "com.apple.Safari"
private let chrome = "com.google.Chrome"

private func group(_ key: String, _ name: String, pid: Int32 = 10, playing: Bool = true,
                   tap: AudioTapStatus? = nil, peak: Float = 0) -> AudioAppGroup {
    AudioAppGroup(key: key, name: name, ownerPID: pid, pids: [pid], isPlaying: playing, tap: tap, peak: peak)
}

extension MixerRows {
    /// A sync the way the mixer does it: settings and lists from `model`, names by key.
    @discardableResult
    fileprivate mutating func sync(_ groups: [AudioAppGroup], at now: TimeInterval = 0, _ model: AudioMixerModel,
                                   showHidden: Bool = false) -> Bool {
        sync(groups: groups, now: now, prefs: model.prefs(showHidden: showHidden),
             settings: { model.settings(for: $0) }, name: { "name of \($0)" })
    }
}

private func synced(_ groups: [AudioAppGroup], _ model: AudioMixerModel = AudioMixerModel(store: InMemoryStore()),
                    at now: TimeInterval = 0) -> MixerRows {
    var rows = MixerRows()
    rows.sync(groups, at: now, model)
    return rows
}

// MARK: - The slider-unmute bug (plan 1a.6)

@Test func sliderOnAMutedAppUnmutesTheRowAndTheModel() {
    let model = AudioMixerModel(store: InMemoryStore())
    model.setVolume(0.8, for: spotify)
    model.setMuted(true, for: spotify)
    var rows = synced([group(spotify, "Spotify")], model)
    #expect(rows.row(key: spotify)?.muted == true)

    let change = rows.setVolume(0.5, key: spotify)
    #expect(change == MixerChange(key: spotify, edits: [.volume(0.5), .muted(false)]))
    #expect(rows.row(key: spotify)?.muted == false)
    #expect(rows.row(key: spotify)?.volume == 0.5)

    // The caller persists the change; the engine then reads an unmuted setting and stops
    // re-applying the mute.
    if let change { model.apply(change) }
    #expect(model.settings(for: spotify) == AppAudioSettings(volume: 0.5, muted: false))
}

@Test func sliderToZeroKeepsAMutedAppMuted() {
    let model = AudioMixerModel(store: InMemoryStore())
    model.setVolume(0.8, for: spotify)
    model.setMuted(true, for: spotify)
    var rows = synced([group(spotify, "Spotify")], model)
    #expect(rows.setVolume(0, key: spotify)?.edits == [.volume(0)])
    #expect(rows.row(key: spotify)?.muted == true)
}

@Test func clickingAMutedBarAtItsOwnLevelStillUnmutes() {
    // A muted bar reads as empty, so a click anywhere on it is a request for sound, even where the
    // saved level already is.
    let model = AudioMixerModel(store: InMemoryStore())
    model.setVolume(0.5, for: spotify)
    model.setMuted(true, for: spotify)
    var rows = synced([group(spotify, "Spotify")], model)
    #expect(rows.setVolume(0.5, key: spotify)?.edits == [.muted(false)])
}

@Test func repeatedSliderValueIsNotAnEdit() {
    var rows = synced([group(spotify, "Spotify")])
    #expect(rows.setVolume(0.3, key: spotify) != nil)
    let before = rows
    #expect(rows.setVolume(0.3, key: spotify) == nil)
    #expect(rows == before)
}

@Test func theSliderReachesTheBoostAndStopsAtTwice() {
    let model = AudioMixerModel(store: InMemoryStore())
    var rows = synced([group(spotify, "Spotify")], model)
    let change = rows.setVolume(1.5, key: spotify)
    #expect(change?.edits == [.volume(1.5)])
    if let change { model.apply(change) }
    #expect(model.settings(for: spotify).volume == 1.5)
    #expect(rows.setVolume(3, key: spotify)?.edits == [.volume(2)])
    #expect(rows.setVolume(-1, key: spotify)?.edits == [.volume(0)])
}

@Test func unknownKeyIsIgnored() {
    var rows = synced([group(spotify, "Spotify")])
    #expect(rows.setVolume(0.3, key: "nobody") == nil)
    #expect(rows.toggleMute(key: "nobody") == nil)
    #expect(rows.setRoute("x", key: "nobody") == nil)
    #expect(rows.setPinned(true, key: "nobody") == nil)
    #expect(rows.setHidden(true, key: "nobody") == nil)
    #expect(rows.setBypassed(true, key: "nobody") == nil)
    #expect(rows.reset(key: "nobody") == nil)
}

@Test func toggleMuteFlipsAndReportsIt() {
    let model = AudioMixerModel(store: InMemoryStore())
    var rows = synced([group(spotify, "Spotify")], model)
    let change = rows.toggleMute(key: spotify)
    #expect(change?.edits == [.muted(true)])
    if let change { model.apply(change) }
    #expect(model.settings(for: spotify).muted)
    #expect(rows.toggleMute(key: spotify)?.edits == [.muted(false)])
}

@Test func routeChangeIsReportedOnceAndPersisted() {
    let model = AudioMixerModel(store: InMemoryStore())
    var rows = synced([group(spotify, "Spotify")], model)
    let change = rows.setRoute("JBL-UID", key: spotify)
    #expect(change?.edits == [.route("JBL-UID")])
    #expect(change?.reroutes == true)
    if let change { model.apply(change) }
    #expect(model.settings(for: spotify).outputDeviceUID == "JBL-UID")
    #expect(rows.setRoute("JBL-UID", key: spotify) == nil)
    #expect(rows.routes == ["JBL-UID"])
}

@Test func resetPutsBackEveryDefaultAndOnlyThose() {
    let model = AudioMixerModel(store: InMemoryStore())
    model.setVolume(1.4, for: spotify)
    model.setOutputDevice("JBL", for: spotify)
    var rows = synced([group(spotify, "Spotify")], model)
    let change = rows.reset(key: spotify)
    #expect(change?.edits == [.volume(1), .route(nil)])
    if let change { model.apply(change) }
    #expect(model.settings(for: spotify).isDefault)
    #expect(rows.reset(key: spotify) == nil)
}

@Test func onlyLevelsRoutesAndTheSkipListConcernTheEngine() {
    #expect(MixerChange(key: spotify, edits: [.volume(0.5)]).affectsEngine)
    #expect(MixerChange(key: spotify, edits: [.bypassed(true)]).affectsEngine)
    #expect(!MixerChange(key: spotify, edits: [.pinned(true)]).affectsEngine)
    #expect(!MixerChange(key: spotify, edits: [.hidden(true)]).affectsEngine)
    #expect(MixerChange(key: spotify, edits: [.bypassed(false)]).reroutes)
    #expect(!MixerChange(key: spotify, edits: [.muted(true)]).reroutes)
    // Only a skip-list change is Settings' business.
    #expect(MixerChange(key: spotify, edits: [.bypassed(true)]).changesBypass)
    #expect(!MixerChange(key: spotify, edits: [.route("jbl")]).changesBypass)
    #expect(!MixerChange(key: spotify, edits: [.pinned(true), .muted(true)]).changesBypass)
}

// MARK: - Rows keyed by app, publishing only real changes (plan 1b)

@Test func syncWithTheSameGroupsIsNotAChange() {
    let model = AudioMixerModel(store: InMemoryStore())
    var rows = MixerRows()
    #expect(rows.sync([group(safari, "Safari"), group(spotify, "Spotify")], model) == true)
    #expect(rows.sync([group(safari, "Safari"), group(spotify, "Spotify")], at: 1, model) == false)
    // Order in the engine's list doesn't matter either: rows are sorted.
    #expect(rows.sync([group(spotify, "Spotify"), group(safari, "Safari")], at: 2, model) == false)
}

@Test func syncOfNothingIntoNothingIsNotAChange() {
    var rows = MixerRows()
    #expect(rows.sync([], AudioMixerModel(store: InMemoryStore())) == false)
}

@Test func aPeakAloneIsNotARowChange() {
    // The engine republishes about 15 times a second while it meters; the rows must not.
    let model = AudioMixerModel(store: InMemoryStore())
    var rows = synced([group(spotify, "Spotify", peak: 0.2)], model)
    #expect(rows.sync([group(spotify, "Spotify", peak: 0.7)], at: 0.07, model) == false)
}

@Test func aNewAppLoadsItsSavedSettings() {
    let model = AudioMixerModel(store: InMemoryStore())
    model.setVolume(0.25, for: chrome)
    var rows = synced([group(spotify, "Spotify")], model)
    #expect(rows.sync([group(chrome, "Chrome", pid: 30)], model) == true)
    #expect(rows.row(key: chrome)?.volume == 0.25)
}

@Test func aShownRowKeepsItsLiveValues() {
    // Sticky rows: the snapshot says who plays, not what the user set. A value set in the row (and
    // maybe not persisted yet) survives the next snapshot.
    let model = AudioMixerModel(store: InMemoryStore())
    var rows = synced([group(spotify, "Spotify")], model)
    _ = rows.setVolume(0.4, key: spotify)   // deliberately not applied to the model
    #expect(rows.sync([group(spotify, "Spotify")], at: 1, model) == false)
    #expect(rows.row(key: spotify)?.volume == 0.4)
}

@Test func aRelaunchedAppKeepsItsRow() {
    // Keyed by app, not pid: a new pid is the same app, and its row (with its values) stays.
    let model = AudioMixerModel(store: InMemoryStore())
    var rows = synced([group(spotify, "Spotify", pid: 10)], model)
    _ = rows.setVolume(0.4, key: spotify)
    #expect(rows.sync([group(spotify, "Spotify", pid: 99)], at: 1, model) == true)
    #expect(rows.row(key: spotify)?.ownerPID == 99)
    #expect(rows.row(key: spotify)?.volume == 0.4)
}

@Test func reloadTakesUpSettingsChangedElsewhere() {
    let model = AudioMixerModel(store: InMemoryStore())
    var rows = synced([group(spotify, "Spotify")], model)
    #expect(rows.reload(key: spotify, settings: AppAudioSettings(volume: 0.3, muted: true)) == true)
    #expect(rows.row(key: spotify)?.volume == 0.3)
    #expect(rows.row(key: spotify)?.muted == true)
    #expect(rows.reload(key: "nobody", settings: AppAudioSettings()) == false)
}

@Test func setMutedChangesOnlyWhatIsNotAlreadySo() {
    // The row menu's timed mutes: muting a muted app is no change (its timer still starts).
    let model = AudioMixerModel(store: InMemoryStore())
    var rows = synced([group(spotify, "Spotify")], model)
    let mute = rows.setMuted(true, key: spotify)
    #expect(mute == MixerChange(key: spotify, edits: [.muted(true)]))
    #expect(mute?.changesMute == true)
    #expect(rows.row(key: spotify)?.muted == true)
    #expect(rows.setMuted(true, key: spotify) == nil)
    #expect(rows.setMuted(false, key: "nobody") == nil)

    model.setBypassed(true, for: spotify)
    rows.sync([group(spotify, "Spotify")], model)
    #expect(rows.setMuted(false, key: spotify) == nil)   // a skipped app's controls are off
}

@Test func onlyMuteEditsEndATimedMute() {
    #expect(MixerChange(key: spotify, edits: [.volume(0.5), .muted(false)]).changesMute)
    #expect(!MixerChange(key: spotify, edits: [.volume(0.5)]).changesMute)
    #expect(!MixerChange(key: spotify, edits: [.route("jbl"), .pinned(true)]).changesMute)
}

@Test func rowsAreSortedPinnedFirstThenByNameThenKey() {
    let model = AudioMixerModel(store: InMemoryStore())
    model.setPinned(true, for: "z.pinned")
    var rows = MixerRows()
    rows.sync([group("b", "beta"), group("a2", "alpha"), group("a1", "Alpha"), group("z.pinned", "Zed")], model)
    #expect(rows.rows.map(\.key) == ["z.pinned", "a1", "a2", "b"])
}

@Test func aDuplicatedKeyIsOneRow() {
    var rows = synced([group(spotify, "Spotify"), group(spotify, "Spotify")])
    #expect(rows.rows.count == 1)
    _ = rows.toggleMute(key: spotify)
}

// MARK: - Which apps keep a row

@Test func aStoppedAppStaysForTheRecentWindow() {
    let model = AudioMixerModel(store: InMemoryStore())
    var rows = synced([group(spotify, "Spotify")], model, at: 0)
    rows.sync([], at: 10, model)   // stopped (it left the snapshot) at 10 s
    #expect(rows.row(key: spotify) != nil)
    #expect(rows.row(key: spotify)?.isPlaying == false)
    #expect(rows.row(key: spotify)?.ownerPID == nil)
    rows.sync([], at: 69.9, model)
    #expect(rows.rows.map(\.key) == [spotify])
    #expect(rows.sync([], at: 70.1, model) == true)
    #expect(rows.rows.isEmpty)
}

@Test func theWindowCountsFromWhenItStoppedNotStarted() {
    let model = AudioMixerModel(store: InMemoryStore())
    var rows = synced([group(spotify, "Spotify")], model, at: 0)
    rows.sync([group(spotify, "Spotify")], at: 100, model)
    rows.sync([group(spotify, "Spotify", playing: false)], at: 200, model)   // paused, still listed
    rows.sync([], at: 230, model)                                             // left the snapshot
    #expect(rows.row(key: spotify) != nil)
    #expect(rows.nextExpiry == 260)
    rows.sync([], at: 260, model)
    #expect(rows.row(key: spotify) == nil)
}

@Test func nextExpiryIsTheEarliestRowKeptOnlyForHavingPlayed() {
    let model = AudioMixerModel(store: InMemoryStore())
    model.setPinned(true, for: chrome)
    var rows = synced([group(spotify, "Spotify"), group(chrome, "Chrome", pid: 30)], model, at: 0)
    #expect(rows.nextExpiry == nil)   // both still in the snapshot
    rows.sync([group(safari, "Safari", pid: 20)], at: 5, model)
    // Spotify is recent only; Chrome is pinned, Safari in the snapshot.
    #expect(rows.nextExpiry == 65)
}

@Test func anAppInTheSnapshotStaysWhileItIsListed() {
    // A controlled app that went idle is still in the snapshot (the engine lists controlled apps),
    // so it keeps its row however long ago it played.
    let model = AudioMixerModel(store: InMemoryStore())
    model.setMuted(true, for: spotify)
    var rows = synced([group(spotify, "Spotify", playing: false)], model, at: 0)
    rows.sync([group(spotify, "Spotify", playing: false)], at: 1000, model)
    #expect(rows.row(key: spotify)?.muted == true)
}

@Test func anAppNeverSeenPlayingOrListedHasNoRow() {
    var rows = synced([])
    #expect(rows.rows.isEmpty)
    #expect(rows.nextExpiry == nil)
    _ = rows.setVolume(0.5, key: spotify)
    #expect(rows.rows.isEmpty)
}

@Test func aPinnedAppAlwaysHasARow() {
    let model = AudioMixerModel(store: InMemoryStore())
    model.setPinned(true, for: spotify)
    model.setVolume(0.6, for: spotify)
    let rows = synced([], model)
    #expect(rows.rows.count == 1)
    #expect(rows.row(key: spotify)?.name == "name of \(spotify)")
    #expect(rows.row(key: spotify)?.isPinned == true)
    #expect(rows.row(key: spotify)?.ownerPID == nil)
    #expect(rows.row(key: spotify)?.volume == 0.6)
}

@Test func unpinningAnIdleAppLetsItGo() {
    let model = AudioMixerModel(store: InMemoryStore())
    model.setPinned(true, for: spotify)
    var rows = synced([], model, at: 0)
    let change = rows.setPinned(false, key: spotify)
    #expect(change?.edits == [.pinned(false)])
    #expect(change?.affectsEngine == false)
    #expect(rows.rows.isEmpty)   // at once, not at the next snapshot
    if let change { model.apply(change) }
    rows.sync([], at: 1, model)
    #expect(rows.rows.isEmpty)
}

@Test func unpinningAnAppThatPlayedKeepsItForTheWindow() {
    let model = AudioMixerModel(store: InMemoryStore())
    model.setPinned(true, for: spotify)
    var rows = synced([group(spotify, "Spotify")], model, at: 0)
    rows.sync([], at: 1, model)
    _ = rows.setPinned(false, key: spotify)
    #expect(rows.rows.map(\.key) == [spotify])
    #expect(rows.nextExpiry == 61)
}

@Test func aHiddenAppIsLeftOutAndCounted() {
    let model = AudioMixerModel(store: InMemoryStore())
    model.setHidden(true, for: spotify)
    var rows = synced([group(spotify, "Spotify"), group(safari, "Safari", pid: 20)], model)
    #expect(rows.rows.map(\.key) == [safari])
    #expect(rows.hiddenCount == 1)
    #expect(rows.setShowHidden(true) == true)
    #expect(rows.rows.map(\.key) == [safari, spotify])
    #expect(rows.row(key: spotify)?.isHidden == true)
    #expect(rows.hiddenCount == 0)
    #expect(rows.setShowHidden(true) == false)
}

@Test func hidingARowTakesItOutAtOnceAndUnpinsIt() {
    let model = AudioMixerModel(store: InMemoryStore())
    model.setPinned(true, for: spotify)
    var rows = synced([group(spotify, "Spotify")], model)
    let change = rows.setHidden(true, key: spotify)
    #expect(change?.edits == [.hidden(true)])
    #expect(rows.rows.isEmpty)
    #expect(rows.hiddenCount == 1)
    if let change { model.apply(change) }
    #expect(model.hidden == [spotify])
    #expect(model.pinned.isEmpty)
}

@Test func aHiddenAppsRouteStillEarnsItsDeviceRow() {
    let model = AudioMixerModel(store: InMemoryStore())
    model.setOutputDevice("JBL", for: spotify)
    var rows = synced([group(spotify, "Spotify")], model)
    _ = rows.setHidden(true, key: spotify)
    #expect(rows.rows.isEmpty)
    #expect(rows.routes == ["JBL"])
}

@Test func pinningUnhides() {
    let model = AudioMixerModel(store: InMemoryStore())
    model.setHidden(true, for: spotify)
    var rows = MixerRows()
    rows.sync([group(spotify, "Spotify")], model, showHidden: true)
    let change = rows.setPinned(true, key: spotify)
    #expect(rows.row(key: spotify)?.isHidden == false)
    #expect(rows.row(key: spotify)?.isPinned == true)
    if let change { model.apply(change) }
    #expect(model.pinned == [spotify])
    #expect(model.hidden.isEmpty)
}

// MARK: - The skip list in the mixer

@Test func aSkippedAppsControlsDoNothing() {
    let model = AudioMixerModel(store: InMemoryStore())
    model.setOutputDevice("JBL", for: "us.zoom.xos")   // saved before it was skipped
    var rows = synced([group("us.zoom.xos", "zoom.us")], model)
    #expect(rows.row(key: "us.zoom.xos")?.isBypassed == true)
    #expect(rows.setVolume(0.5, key: "us.zoom.xos") == nil)
    #expect(rows.toggleMute(key: "us.zoom.xos") == nil)
    #expect(rows.setRoute(nil, key: "us.zoom.xos") == nil)
    // Its saved route isn't in force, so it earns no device row.
    #expect(rows.routes == [nil])
}

@Test func neverControlReachesTheEngineThroughTheSettings() {
    let model = AudioMixerModel(store: InMemoryStore())
    model.setMuted(true, for: spotify)
    var rows = synced([group(spotify, "Spotify")], model)
    let change = rows.setBypassed(true, key: spotify)
    #expect(change?.edits == [.bypassed(true)])
    #expect(change?.affectsEngine == true)
    #expect(rows.row(key: spotify)?.isBypassed == true)
    if let change { model.apply(change) }
    let settings = model.settings(for: spotify)
    #expect(settings.bypassed)
    #expect(settings.muted)             // kept, for when control is allowed again
    #expect(!settings.needsTap)          // but no tap
    #expect(rows.setBypassed(true, key: spotify) == nil)

    let back = rows.setBypassed(false, key: spotify)
    if let back { model.apply(back) }
    #expect(model.settings(for: spotify).needsTap)
    #expect(rows.row(key: spotify)?.muted == true)
}

@Test func skipListEditsInSettingsReachAnOpenMixer() {
    let model = AudioMixerModel(store: InMemoryStore())
    var rows = synced([group(spotify, "Spotify")], model)
    model.setBypassed(true, for: spotify)
    #expect(rows.setPrefs(model.prefs(showHidden: false)) == true)
    #expect(rows.row(key: spotify)?.isBypassed == true)
    #expect(rows.setPrefs(model.prefs(showHidden: false)) == false)
}

// MARK: - What a row says

private let names = ["jbl": "JBL Z BOX", "speakers": "MacBook Pro Speakers"]

private func status(_ row: MixerRow, connected: Set<String> = ["speakers"]) -> MixerRowStatus? {
    MixerRowStatus.of(row, connected: connected, names: names)
}

@Test func aHealthyRowSaysNothing() {
    #expect(status(MixerRow(key: spotify, name: "Spotify")) == nil)
    let live = AudioTapStatus(phase: .live, requestedOutputUID: nil, outputUID: "speakers", isRunning: true)
    #expect(status(MixerRow(key: spotify, name: "Spotify", tap: live)) == nil)
}

@Test func aSkippedRowSaysNotControlled() {
    let row = MixerRow(key: spotify, name: "Spotify", settings: AppAudioSettings(bypassed: true))
    #expect(status(row) == .notControlled)
    #expect(status(row)?.text == "Not controlled")
    #expect(status(row)?.isProblem == false)
}

@Test func tapPhasesAreSaid() {
    func row(_ phase: AudioTapStatus.Phase, _ failure: AudioTapStatus.Failure? = nil) -> MixerRow {
        MixerRow(key: spotify, name: "Spotify",
                 tap: AudioTapStatus(phase: phase, requestedOutputUID: nil, outputUID: nil, failure: failure))
    }
    #expect(status(row(.switching)) == .switching)
    #expect(status(row(.retrying)) == .retrying)
    #expect(status(row(.permissionDenied)) == .permissionDenied)
    #expect(status(row(.failed, .stalled))?.text
            == "Couldn't keep control (its audio kept stalling). Playing untouched.")
    #expect(status(row(.failed, .setup(status: 0x6E6F_7065)))?.text
            == "Couldn't take control (error 'nope'). Playing untouched.")
    #expect(status(row(.failed, .setup(status: nil)))?.text == "Couldn't take control. Playing untouched.")
    #expect(status(row(.failed))?.isProblem == true)
}

@Test func aFailureReasonExistsOnlyWhileFailed() {
    #expect(AudioTapStatus(phase: .live, requestedOutputUID: nil, outputUID: nil, failure: .stalled).failure == nil)
    #expect(AudioTapStatus(phase: .failed, requestedOutputUID: nil, outputUID: nil, failure: .stalled).failure == .stalled)
}

@Test func aDisconnectedRouteSaysWhereTheAppPlaysMeanwhile() {
    // No tap: the app is at 100% and plays on its own device.
    let untouched = MixerRow(key: spotify, name: "Spotify", settings: AppAudioSettings(outputDeviceUID: "jbl"))
    #expect(status(untouched) == .disconnected(device: "JBL Z BOX", fallback: nil))
    #expect(status(untouched)?.text == "JBL Z BOX is disconnected. Playing on its own device meanwhile.")
    // Turned down: its tap renders to the fallback.
    let fallback = AudioTapStatus(phase: .live, requestedOutputUID: "jbl", outputUID: "speakers", isRunning: true)
    let turnedDown = MixerRow(key: spotify, name: "Spotify",
                              settings: AppAudioSettings(volume: 0.5, outputDeviceUID: "jbl"), tap: fallback)
    #expect(status(turnedDown)?.text == "JBL Z BOX is disconnected. Playing on MacBook Pro Speakers meanwhile.")
    // Connected: nothing to say.
    #expect(status(untouched, connected: ["jbl", "speakers"]) == nil)
    // Never seen since launch.
    let unknown = MixerRow(key: spotify, name: "Spotify", settings: AppAudioSettings(outputDeviceUID: "gone"))
    #expect(status(unknown) == .disconnected(device: "Its saved device", fallback: nil))
}

@Test func theBannerIsTheCaptureNoticeOrADeniedTap() {
    #expect(AudioCaptureNotice.banner(capture: nil, anyTapDenied: false) == nil)
    #expect(AudioCaptureNotice.banner(capture: .failed(status: -50), anyTapDenied: false) == .failed(status: -50))
    #expect(AudioCaptureNotice.banner(capture: nil, anyTapDenied: true) == .denied)
    #expect(AudioCaptureNotice.banner(capture: .failed(status: -50), anyTapDenied: true) == .denied)
}

@Test func aDeniedTapAnywhereIsNoticed() {
    let denied = AudioTapStatus(phase: .permissionDenied, requestedOutputUID: nil, outputUID: nil)
    let model = AudioMixerModel(store: InMemoryStore())
    model.setHidden(true, for: spotify)
    let rows = synced([group(spotify, "Spotify", tap: denied)], model)
    #expect(rows.rows.isEmpty)   // hidden, and still counted for the banner
    #expect(rows.anyPermissionDenied)
}

// MARK: - The level meter

@Test func theMeterShowsTheLevelAfterTheGain() {
    // 0.5 × 0.5 = 0.25, about -12 dBFS, four fifths along a -60…0 dB meter.
    #expect(abs(MixerMeter.level(peak: 0.5, volume: 0.5, muted: false) - 0.7993) < 0.001)
    #expect(MixerMeter.level(peak: 1, volume: 1, muted: false) == 1)
}

@Test func theMeterIsEmptyWhenMutedSilentOrBelowItsFloor() {
    #expect(MixerMeter.level(peak: 0.8, volume: 1, muted: true) == 0)
    #expect(MixerMeter.level(peak: 0, volume: 1, muted: false) == 0)
    #expect(MixerMeter.level(peak: 0.8, volume: 0, muted: false) == 0)
    #expect(MixerMeter.level(peak: 0.0001, volume: 1, muted: false) == 0)   // -80 dBFS
    #expect(MixerMeter.level(peak: .nan, volume: 1, muted: false) == 0)
}

@Test func theMeterHoldsABoostAtTheLimitersCeiling() {
    let boosted = MixerMeter.level(peak: 0.9, volume: 2, muted: false)
    let ceiling = MixerMeter.level(peak: Limiter.ceiling, volume: 1, muted: false)
    #expect(boosted == ceiling)
    #expect(boosted < 1)
    // A quiet app boosted stays under the ceiling and just reads louder.
    #expect(MixerMeter.level(peak: 0.1, volume: 2, muted: false) > MixerMeter.level(peak: 0.1, volume: 1, muted: false))
}

// MARK: - The volume bar

@Test func anAppBarPuts100PercentThreeQuartersAlong() {
    let scale = VolumeScale.app
    #expect(scale.position(of: 1) == 0.75)
    #expect(scale.volume(at: 0.75) == 1)
    #expect(scale.volume(at: 0) == 0)
    #expect(scale.volume(at: 1) == 2)
    #expect(scale.volume(at: 0.375) == 0.5)
    #expect(scale.position(of: 1.5) == 0.875)
    #expect(scale.volume(at: 1.5) == 2)      // clamped
    #expect(scale.position(of: 3) == 1)
    for v: Float in [0, 0.25, 0.5, 1, 1.2, 1.5, 2] {
        #expect(abs(scale.volume(at: scale.position(of: v)) - v) < 0.0001)
    }
}

@Test func theDetentLandsExactlyOnOneHundredPercent() {
    let scale = VolumeScale.app   // on a 200 pt bar, 100% is at 150 pt
    #expect(scale.volume(atX: 150, width: 200) == 1)
    #expect(scale.volume(atX: 145, width: 200) == 1)
    #expect(scale.volume(atX: 155, width: 200) == 1)
    #expect(scale.volume(atX: 156, width: 200)! > 1)
    #expect(scale.volume(atX: 144, width: 200)! < 1)
    #expect(scale.volume(atX: 0, width: 200) == 0)
    #expect(scale.volume(atX: 200, width: 200) == 2)
}

@Test func aDeviceBarIsPlainZeroToOneHundred() {
    let scale = VolumeScale.device
    #expect(!scale.hasDetent)
    #expect(scale.volume(atX: 199, width: 200) == 0.995)
    #expect(scale.volume(atX: 100, width: 200) == 0.5)
    #expect(scale.position(of: 1) == 1)
}

@Test func aBarWithNoWidthReadsNoLevelRatherThanFullVolume() {
    // A device bar's 100% is the speakers' own maximum: a bar not laid out yet must not guess it.
    #expect(VolumeScale.device.volume(atX: 10, width: 0) == nil)
    #expect(VolumeScale.app.volume(atX: 0, width: 0) == nil)
    #expect(VolumeScale.device.volume(atX: .nan, width: 200) == nil)
}

@Test func crossingOrLandingOnUnityTicksLeavingDoesNot() {
    #expect(VolumeScale.crossesUnity(from: 0.9, to: 1))
    #expect(VolumeScale.crossesUnity(from: 1.2, to: 1))
    #expect(VolumeScale.crossesUnity(from: 0.9, to: 1.1))   // a fast drag jumps the detent
    #expect(VolumeScale.crossesUnity(from: 1.1, to: 0.9))
    #expect(!VolumeScale.crossesUnity(from: 1, to: 1.1))
    #expect(!VolumeScale.crossesUnity(from: 1, to: 0.9))
    #expect(!VolumeScale.crossesUnity(from: 0.5, to: 0.6))
    #expect(!VolumeScale.crossesUnity(from: 1, to: 1))
}

@Test func accessibilityStepsStopAtOneHundredPercent() {
    let scale = VolumeScale.app
    #expect(scale.stepped(0.97, up: true) == 1)
    #expect(scale.stepped(1, up: true) == 1.05)
    #expect(scale.stepped(1.03, up: false) == 1)
    #expect(scale.stepped(1, up: false) == 0.95)
    #expect(scale.stepped(0.02, up: false) == 0)
    #expect(scale.stepped(1.98, up: true) == 2)
    #expect(scale.stepped(2, up: true) == 2)
    #expect(VolumeScale.device.stepped(0.98, up: true) == 1)
    // The shortcuts' 10% marks.
    #expect(scale.stepped(0.95, up: true, stepsPerUnit: 10) == 1)
    #expect(scale.stepped(1, up: true, stepsPerUnit: 10) == 1.1)
    #expect(scale.stepped(1, up: false, stepsPerUnit: 10) == 0.9)
}

@Test func thePercentLabel() {
    #expect(VolumeScale.percent(1.5) == 150)
    #expect(VolumeScale.percent(0.004) == 0)
    #expect(VolumeScale.percent(-1) == 0)
}

// MARK: - Device rows

@Test func deviceRowsPreferTheHardwareLevel() {
    let rows = MixerRows.deviceRows(sliderUIDs: ["jbl", "hdmi"],
                                    names: ["jbl": "JBL", "hdmi": "LG TV"],
                                    hardware: ["jbl": DeviceLevel(volume: 0.6, muted: true)],
                                    softwareGain: { $0 == "hdmi" ? 0.3 : 1 })
    #expect(rows == [
        MixerDeviceRow(uid: "jbl", name: "JBL", volume: 0.6, muted: true, isHardware: true),
        MixerDeviceRow(uid: "hdmi", name: "LG TV", volume: 0.3, muted: false, isHardware: false),
    ])
}

@Test func heldDeviceRowsKeepTheirLevelButNotTheirName() {
    let held = [MixerDeviceRow(uid: "jbl", name: "old", volume: 0.5, isHardware: true)]
    let rows = MixerRows.deviceRows(sliderUIDs: ["jbl"], names: ["jbl": "JBL"],
                                    hardware: ["jbl": DeviceLevel(volume: 0.4999, muted: false)],
                                    softwareGain: { _ in 1 }, held: held)
    #expect(rows == [MixerDeviceRow(uid: "jbl", name: "JBL", volume: 0.5, isHardware: true)])
}

@Test func deviceRowFallsBackToItsUIDForAName() {
    let rows = MixerRows.deviceRows(sliderUIDs: ["x"], names: [:], hardware: [:], softwareGain: { _ in 1 })
    #expect(rows.first?.name == "x")
}

@Test func deviceSliderOnAMutedDeviceUnmutesIt() {
    var devices = [MixerDeviceRow(uid: "jbl", name: "JBL", volume: 0.6, muted: true, isHardware: true)]
    let change = MixerRows.setDeviceVolume(0.7, uid: "jbl", in: &devices)
    #expect(change == DeviceVolumeChange(uid: "jbl", volume: 0.7, unmute: true, isHardware: true))
    #expect(devices[0].muted == false)
    #expect(devices[0].volume == 0.7)
}

@Test func deviceSliderRepeatIsNotAChange() {
    var devices = [MixerDeviceRow(uid: "hdmi", name: "TV", volume: 0.2, isHardware: false)]
    #expect(MixerRows.setDeviceVolume(0.2, uid: "hdmi", in: &devices) == nil)
    #expect(MixerRows.setDeviceVolume(0.2, uid: "gone", in: &devices) == nil)
    #expect(MixerRows.setDeviceVolume(0.3, uid: "hdmi", in: &devices)?.unmute == false)
}

@Test func deviceSliderToZeroLeavesTheDeviceMuted() {
    var devices = [MixerDeviceRow(uid: "jbl", name: "JBL", volume: 0.6, muted: true, isHardware: true)]
    #expect(MixerRows.setDeviceVolume(0, uid: "jbl", in: &devices)?.unmute == false)
    #expect(devices[0].muted)
}
