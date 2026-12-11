import Testing
@testable import TinkerCore

// MARK: - Which apps need a tap

@Test func anUntouchedAppNeedsNoTap() {
    #expect(!AppAudioSettings().needsTap)
    #expect(!AppAudioSettings(volume: 0.9995).needsTap)     // within the 100% detent
}

@Test func turnedDownBoostedMutedOrRoutedAppsNeedATap() {
    #expect(AppAudioSettings(volume: 0.5).needsTap)
    #expect(AppAudioSettings(volume: 1.5).needsTap)
    #expect(AppAudioSettings(muted: true).needsTap)
    #expect(AppAudioSettings(outputDeviceUID: "JBL").needsTap)
}

@Test func volumeIsClampedToTheBoostRange() {
    #expect(AppAudioSettings(volume: 3).clampedVolume == 2)
    #expect(AppAudioSettings(volume: -1).clampedVolume == 0)
    #expect(AppAudioSettings(volume: .nan).clampedVolume == 1)
    #expect(AppAudioSettings(volume: 1.25).clampedVolume == 1.25)
}

// MARK: - Where a controlled app renders

private let speakers = "BuiltInSpeakerDevice"
private let jbl = "00-00-5E-00-53-01:output"
private let airpods = "AirPods"

@Test func aConnectedRouteWins() {
    let target = AudioTargetResolver.target(requested: jbl, appDevices: [speakers], defaultUID: speakers,
                                            available: [speakers, jbl])
    #expect(target == .init(uid: jbl, reason: .route))
}

@Test func anUnroutedAppFollowsItsOwnDeviceNotTheDefault() {
    // Zoom playing to the AirPods while the default is the speakers: turning Zoom down must not
    // move it to the speakers.
    let target = AudioTargetResolver.target(requested: nil, appDevices: [airpods], defaultUID: speakers,
                                            available: [speakers, airpods])
    #expect(target == .init(uid: airpods, reason: .app))
}

@Test func aGoneRouteFallsBackToTheAppsOwnDevice() {
    let target = AudioTargetResolver.target(requested: jbl, appDevices: [speakers], defaultUID: airpods,
                                            available: [speakers, airpods])
    #expect(target == .init(uid: speakers, reason: .app))
}

@Test func devicesTheListenerDoesNotListAreSkipped() {
    // The first device the app reports is one of Tinker's own tap aggregates (never available).
    let target = AudioTargetResolver.target(requested: nil, appDevices: ["tinker.tap.X", airpods],
                                            defaultUID: speakers, available: [speakers, airpods])
    #expect(target == .init(uid: airpods, reason: .app))
}

@Test func withNothingElseTheSystemDefaultIsUsed() {
    let target = AudioTargetResolver.target(requested: nil, appDevices: [], defaultUID: speakers,
                                            available: [speakers])
    #expect(target == .init(uid: speakers, reason: .systemDefault))
}

@Test func noDeviceAtAllResolvesToNothing() {
    #expect(AudioTargetResolver.target(requested: jbl, appDevices: [], defaultUID: nil, available: []) == nil)
    #expect(AudioTargetResolver.target(requested: nil, appDevices: [], defaultUID: speakers, available: []) == nil)
}

// MARK: - Tap status

@Test func aTapIsAFallbackOnlyWhenItRendersAwayFromItsRoute() {
    func status(_ requested: String?, _ output: String?) -> AudioTapStatus {
        AudioTapStatus(phase: .live, requestedOutputUID: requested, outputUID: output)
    }
    #expect(status(jbl, speakers).isFallback)
    #expect(!status(jbl, jbl).isFallback)
    #expect(!status(nil, speakers).isFallback)        // unrouted: following, not falling back
    #expect(!status(jbl, nil).isFallback)             // nothing playing yet
}

// MARK: - The no-op rule: a tap that would change nothing is never built

private let alerts = "AlertDevice"

@Test func aRouteToTheDeviceTheAppAlreadyPlaysToNeedsNoTap() {
    // WhatsApp "routed" to the speakers it plays to anyway: nothing to do.
    let s = AppAudioSettings(outputDeviceUID: speakers)
    #expect(!AudioTapPolicy.needsTap(s, target: speakers, playsTo: speakers))
}

@Test func aRouteElsewhereNeedsATap() {
    let s = AppAudioSettings(outputDeviceUID: jbl)
    #expect(AudioTapPolicy.needsTap(s, target: jbl, playsTo: speakers))
}

@Test func systemSoundsCompareWithTheAlertDevice() {
    // systemsoundserverd plays to the alert device; a route equal to it is a no-op, a route equal
    // to the default output (while alerts go elsewhere) is not.
    let s = AppAudioSettings(outputDeviceUID: speakers)
    #expect(!AudioTapPolicy.needsTap(s, target: speakers, playsTo: speakers))
    #expect(AudioTapPolicy.needsTap(s, target: speakers, playsTo: alerts))
}

@Test func aGoneRouteAtFullVolumeFallsBackToNothing() {
    // The routed device is gone, so the target is the app's own device: no tap.
    let s = AppAudioSettings(outputDeviceUID: jbl)
    let target = AudioTargetResolver.target(requested: jbl, appDevices: [speakers], defaultUID: speakers,
                                            available: [speakers])
    #expect(!AudioTapPolicy.needsTap(s, target: target?.uid, playsTo: speakers))
}

@Test func volumeOrMuteAlwaysNeedsATapEvenOnTheAppsOwnDevice() {
    #expect(AudioTapPolicy.needsTap(AppAudioSettings(volume: 0.5), target: speakers, playsTo: speakers))
    #expect(AudioTapPolicy.needsTap(AppAudioSettings(volume: 1.5), target: speakers, playsTo: speakers))
    #expect(AudioTapPolicy.needsTap(AppAudioSettings(muted: true, outputDeviceUID: speakers),
                                    target: speakers, playsTo: speakers))
}

@Test func anUntouchedAppNeverNeedsATap() {
    #expect(!AudioTapPolicy.needsTap(AppAudioSettings(), target: speakers, playsTo: speakers))
    #expect(!AudioTapPolicy.needsTap(AppAudioSettings(), target: jbl, playsTo: speakers))
}

@Test func withNowhereToRenderThereIsNoTap() {
    #expect(!AudioTapPolicy.needsTap(AppAudioSettings(muted: true), target: nil, playsTo: nil))
}

// MARK: - Snapshot

@Test func appsAreThePlayingGroupsByOwner() {
    let snapshot = AudioEngineSnapshot(groups: [
        AudioAppGroup(key: "com.google.Chrome", name: "Google Chrome", ownerPID: 10, pids: [10, 11, 12],
                      isPlaying: true),
        AudioAppGroup(key: "com.spotify.client", name: "Spotify", ownerPID: 20, pids: [20], isPlaying: false,
                      tap: AudioTapStatus(phase: .live, requestedOutputUID: jbl, outputUID: jbl)),
    ])
    #expect(snapshot.apps == [AudioApp(pid: 10, bundleID: "com.google.Chrome", name: "Google Chrome")])
    #expect(snapshot.group("com.spotify.client")?.tap?.outputUID == jbl)
    #expect(snapshot.group("nope") == nil)
}
