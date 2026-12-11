import Foundation
import Testing
@testable import TinkerCore

private func output(_ uid: String, _ transport: SoundDevice.Transport = .usb, name: String? = nil,
                    alerts: Bool = true) -> SoundDevice {
    SoundDevice(uid: uid, name: name ?? uid, transport: transport, isInput: false, isOutput: true,
                canPlayAlerts: alerts)
}

private func mic(_ uid: String, _ transport: SoundDevice.Transport = .usb) -> SoundDevice {
    SoundDevice(uid: uid, name: uid, transport: transport, isInput: true, isOutput: false)
}

// MARK: Devices

@Test func transportComesFromTheFourCharCode() {
    #expect(SoundDevice.Transport(code: 0x626C_746E) == .builtIn)      // 'bltn'
    #expect(SoundDevice.Transport(code: 0x626C_7565) == .bluetooth)    // 'blue'
    #expect(SoundDevice.Transport(code: 0x626C_6561) == .bluetooth)    // 'blea'
    #expect(SoundDevice.Transport(code: 0x6772_7570) == .aggregate)    // 'grup'
    #expect(SoundDevice.Transport(code: 0x6667_7270) == .aggregate)    // 'fgrp', auto aggregate
    #expect(SoundDevice.Transport(code: 0x7669_7274) == .virtual)      // 'virt'
    #expect(SoundDevice.Transport(code: 0x7573_6220) == .usb)          // 'usb '
    #expect(SoundDevice.Transport(code: 0) == .unknown)
}

@Test func symbolsFollowNameThenTransport() {
    #expect(output("a", .bluetooth, name: "Sam's AirPods Pro").symbolName() == "airpodspro")
    #expect(output("a", .bluetooth, name: "AirPods Max").symbolName() == "airpodsmax")
    #expect(output("a", .builtIn, name: "External Headphones").symbolName() == "headphones")
    #expect(output("a", .bluetooth, name: "JBL Z BOX").symbolName() == "hifispeaker.fill")
    #expect(output("a", .builtIn, name: "MacBook Pro Speakers").symbolName() == "laptopcomputer")
    #expect(output("a", .hdmi, name: "LG TV").symbolName() == "display")
    #expect(mic("m").symbolName(asInput: true) == "mic.fill")
}

// MARK: Settings

@Test func settingsRoundTripAndDefaults() {
    let kv = InMemoryStore()
    let store = SoundDevicesSettingsStore(store: kv)
    #expect(store.load() == SoundDevicesSettings())
    #expect(store.load().guardMode == .lower)
    #expect(store.load().guardLevel == 0.25)
    #expect(store.load().cycle == nil)

    let edited = SoundDevicesSettings(cycle: [SoundDeviceRef(uid: "jbl", name: "JBL")], cycleMovesAlerts: true,
                                      preferredInputs: [SoundDeviceRef(uid: "BuiltInMicrophoneDevice", name: "Mic")],
                                      guardMode: .mute, guardLevel: 0.375)
    store.save(edited)
    #expect(store.load() == edited)

    // "Every output" and an empty preferred list remove their keys.
    store.save(SoundDevicesSettings())
    #expect(kv.strings[SoundDevicesSettingsStore.cycleKey] == nil)
    #expect(kv.strings[SoundDevicesSettingsStore.preferredInputsKey] == nil)
}

@Test func unreadableSettingsFallBackToDefaults() {
    let kv = InMemoryStore()
    kv.strings[SoundDevicesSettingsStore.cycleKey] = "not json"
    kv.strings[SoundDevicesSettingsStore.guardModeKey] = "loud"
    kv.floats[SoundDevicesSettingsStore.guardLevelKey] = 7
    let loaded = SoundDevicesSettingsStore(store: kv).load()
    #expect(loaded.cycle == nil)
    #expect(loaded.guardMode == .lower)
    #expect(loaded.guardLevel == 1)                                  // clamped
    var settings = SoundDevicesSettings()
    settings.guardLevel = -1
    #expect(settings.guardLevel == 0)
}

@Test func micMuteBookPersistsAndIdleRemovesTheKey() {
    let kv = InMemoryStore()
    let store = SoundDevicesSettingsStore(store: kv)
    var book = MicMuteBook()
    book.beginMute()
    _ = book.silence(uid: "usb", controls: MicControls(volume: [1: 0.8, 2: 0.7]))
    _ = book.silence(uid: "mac", controls: MicControls(mute: [0: false], volume: [0: 0.54]))
    store.saveMicMute(book)
    #expect(store.loadMicMute() == book)
    _ = book.endMute(connected: ["usb", "mac"])
    store.saveMicMute(book)
    #expect(kv.strings[SoundDevicesSettingsStore.micMuteKey] == nil)
    #expect(store.loadMicMute() == MicMuteBook())
}

// MARK: Output cycle

private let speakers = output("speakers", .builtIn)
private let jbl = output("jbl", .bluetooth)
private let hdmi = output("tv", .hdmi, alerts: false)
private let multi = output("multi", .aggregate)
private let loopback = output("blackhole", .virtual)
private let tap = output("tinker.tap.1234", .aggregate)
private let micOnly = mic("mic", .builtIn)

@Test func defaultCycleIsEveryRealOutputInHALOrder() {
    let devices = [speakers, micOnly, jbl, multi, loopback, tap, hdmi]
    #expect(OutputCycle.members(of: devices, chosen: nil) == [speakers, jbl, hdmi])
}

@Test func chosenCycleKeepsTheUsersOrderAndSkipsAbsentOnes() {
    let devices = [speakers, jbl, multi, hdmi]
    let chosen = [SoundDeviceRef(jbl), SoundDeviceRef(uid: "airpods", name: "AirPods"), SoundDeviceRef(multi),
                  SoundDeviceRef(speakers), SoundDeviceRef(jbl), SoundDeviceRef(micOnly)]
    // Aggregates may be chosen; absent, duplicate and input-only entries drop out.
    #expect(OutputCycle.members(of: devices + [micOnly], chosen: chosen) == [jbl, multi, speakers])
    #expect(OutputCycle.members(of: devices, chosen: []) == [])
}

@Test func stepGoesToTheNextAndWraps() {
    let members = [speakers, jbl, hdmi]
    #expect(OutputCycle.step(from: "speakers", members: members) == .switchTo(jbl))
    #expect(OutputCycle.step(from: "tv", members: members) == .switchTo(speakers))
    // From an output outside the cycle (or none): the first.
    #expect(OutputCycle.step(from: "multi", members: members) == .switchTo(speakers))
    #expect(OutputCycle.step(from: nil, members: members) == .switchTo(speakers))
    #expect(OutputCycle.step(from: "jbl", members: [jbl]) == .onlyOne(jbl))
    #expect(OutputCycle.step(from: "speakers", members: [jbl]) == .switchTo(jbl))
    #expect(OutputCycle.step(from: "speakers", members: []) == .noOutputs)
}

@Test func alertsMoveOnlyWhenAskedAndNeeded() {
    #expect(OutputCycle.alertTarget(movesAlerts: true, output: jbl, currentAlert: "speakers") == "jbl")
    #expect(OutputCycle.alertTarget(movesAlerts: false, output: jbl, currentAlert: "speakers") == nil)
    // Already there (Sound settings' "Selected sound output device" moved it): leave it alone.
    #expect(OutputCycle.alertTarget(movesAlerts: true, output: jbl, currentAlert: "jbl") == nil)
    #expect(OutputCycle.alertTarget(movesAlerts: true, output: hdmi, currentAlert: "speakers") == nil)
}

// MARK: Preferred microphone

private let preferred = ["usb-mic", "BuiltInMicrophoneDevice"]

private func primed(_ inputs: Set<String>, current: String) -> PreferredInputKeeper {
    var keeper = PreferredInputKeeper()
    _ = keeper.evaluate(now: 0, preferred: preferred, inputs: inputs, current: current)
    return keeper
}

@Test func airpodsConnectingIsUndone() {
    var keeper = primed(["BuiltInMicrophoneDevice"], current: "BuiltInMicrophoneDevice")
    // AirPods connect and macOS makes them the input, in one burst.
    #expect(keeper.evaluate(now: 100, preferred: preferred, inputs: ["BuiltInMicrophoneDevice", "airpods"],
                            current: "airpods") == .switchTo("BuiltInMicrophoneDevice"))
    keeper.didSwitch(to: "BuiltInMicrophoneDevice", at: 100)
    // Our own switch echoes back: nothing more to do.
    #expect(keeper.evaluate(now: 100.3, preferred: preferred, inputs: ["BuiltInMicrophoneDevice", "airpods"],
                            current: "BuiltInMicrophoneDevice") == .stay(.alreadyPreferred))
}

@Test func automaticSwitchSeenAfterTheArrivalStillCounts() {
    var keeper = primed(["BuiltInMicrophoneDevice"], current: "BuiltInMicrophoneDevice")
    // The device list settles first; macOS picks the headset a second later.
    #expect(keeper.evaluate(now: 50, preferred: preferred, inputs: ["BuiltInMicrophoneDevice", "headset"],
                            current: "BuiltInMicrophoneDevice") == .stay(.alreadyPreferred))
    #expect(keeper.evaluate(now: 51.2, preferred: preferred, inputs: ["BuiltInMicrophoneDevice", "headset"],
                            current: "headset") == .switchTo("BuiltInMicrophoneDevice"))
}

@Test func theBestConnectedPreferredMicWins() {
    var keeper = primed(["BuiltInMicrophoneDevice", "usb-mic"], current: "usb-mic")
    #expect(keeper.evaluate(now: 10, preferred: preferred, inputs: ["BuiltInMicrophoneDevice", "usb-mic", "airpods"],
                            current: "airpods") == .switchTo("usb-mic"))
    // The top choice unplugged: macOS falls back to the second, which is fine.
    #expect(keeper.evaluate(now: 20, preferred: preferred, inputs: ["BuiltInMicrophoneDevice", "airpods"],
                            current: "BuiltInMicrophoneDevice") == .stay(.alreadyPreferred))
    // ... and when it falls back to something unlisted instead, the second is chosen.
    var other = primed(["usb-mic", "BuiltInMicrophoneDevice", "airpods"], current: "usb-mic")
    #expect(other.evaluate(now: 20, preferred: preferred, inputs: ["BuiltInMicrophoneDevice", "airpods"],
                           current: "airpods") == .switchTo("BuiltInMicrophoneDevice"))
}

@Test func aUsersChoiceIsNeverUndone() {
    var keeper = primed(["BuiltInMicrophoneDevice", "airpods"], current: "BuiltInMicrophoneDevice")
    // Picked in Control Center, long after any device change.
    #expect(keeper.evaluate(now: 300, preferred: preferred, inputs: ["BuiltInMicrophoneDevice", "airpods"],
                            current: "airpods") == .stay(.userChoice))
    // Unrelated hardware coming and going doesn't end it.
    #expect(keeper.evaluate(now: 400, preferred: preferred, inputs: ["BuiltInMicrophoneDevice", "airpods", "webcam"],
                            current: "airpods") == .stay(.userChoice))
    #expect(keeper.userChoice == "airpods")
    // A preferred mic connecting does: that is a new situation.
    #expect(keeper.evaluate(now: 500, preferred: preferred,
                            inputs: ["BuiltInMicrophoneDevice", "airpods", "webcam", "usb-mic"],
                            current: "airpods") == .switchTo("usb-mic"))
}

@Test func aChoiceEndsWhenItsMicLeaves() {
    var keeper = primed(["usb-mic", "BuiltInMicrophoneDevice", "airpods", "webcam"], current: "usb-mic")
    #expect(keeper.evaluate(now: 100, preferred: preferred, inputs: ["usb-mic", "BuiltInMicrophoneDevice", "airpods", "webcam"],
                            current: "webcam") == .stay(.userChoice))
    // The webcam unplugs and macOS falls back to the AirPods: automatic, so the preference applies.
    #expect(keeper.evaluate(now: 200, preferred: preferred, inputs: ["usb-mic", "BuiltInMicrophoneDevice", "airpods"],
                            current: "airpods") == .switchTo("usb-mic"))
}

@Test func menuPicksAreChoicesToo() {
    var keeper = primed(["BuiltInMicrophoneDevice"], current: "BuiltInMicrophoneDevice")
    // AirPods connect; macOS leaves the input alone.
    #expect(keeper.evaluate(now: 0.2, preferred: preferred, inputs: ["BuiltInMicrophoneDevice", "airpods"],
                            current: "BuiltInMicrophoneDevice") == .stay(.alreadyPreferred))
    keeper.userChose("airpods")
    // The pick's echo lands right after that device change, and is not mistaken for macOS.
    #expect(keeper.evaluate(now: 0.5, preferred: preferred, inputs: ["BuiltInMicrophoneDevice", "airpods"],
                            current: "airpods") == .stay(.userChoice))
}

@Test func firstLookLeavesTheInputAloneButEditingAppliesAtOnce() {
    var keeper = PreferredInputKeeper()
    #expect(keeper.evaluate(now: 0, preferred: preferred, inputs: ["BuiltInMicrophoneDevice", "airpods"],
                            current: "airpods") == .stay(.firstLook))
    #expect(keeper.evaluate(now: 5, preferred: preferred, inputs: ["BuiltInMicrophoneDevice", "airpods"],
                            current: "airpods") == .stay(.userChoice))
    keeper.preferencesChanged()
    #expect(keeper.evaluate(now: 6, preferred: preferred, inputs: ["BuiltInMicrophoneDevice", "airpods"],
                            current: "airpods") == .switchTo("BuiltInMicrophoneDevice"))
    // Forced on a very first look as well.
    var fresh = PreferredInputKeeper()
    fresh.preferencesChanged()
    #expect(fresh.evaluate(now: 0, preferred: preferred, inputs: ["BuiltInMicrophoneDevice", "airpods"],
                           current: "airpods") == .switchTo("BuiltInMicrophoneDevice"))
}

@Test func nothingToDoWithoutAPreferredMicOrAChange() {
    var keeper = primed(["airpods"], current: "airpods")
    #expect(keeper.evaluate(now: 10, preferred: preferred, inputs: ["airpods", "webcam"],
                            current: "webcam") == .stay(.noPreferredPresent))
    #expect(keeper.evaluate(now: 20, preferred: [], inputs: ["airpods", "webcam"],
                            current: "airpods") == .stay(.noPreferredPresent))
    // A switch that didn't take is not retried on an event that changed nothing (one of
    // Tinker's own aggregates coming and going).
    var idle = PreferredInputKeeper()
    idle.preferencesChanged()
    #expect(idle.evaluate(now: 0, preferred: preferred, inputs: ["BuiltInMicrophoneDevice", "airpods"],
                          current: "airpods") == .switchTo("BuiltInMicrophoneDevice"))
    #expect(idle.evaluate(now: 9, preferred: preferred, inputs: ["BuiltInMicrophoneDevice", "airpods"],
                          current: "airpods") == .stay(.nothingChanged))
}

@Test func aFightBacksOff() {
    var keeper = primed(["BuiltInMicrophoneDevice"], current: "BuiltInMicrophoneDevice")
    var now: TimeInterval = 100
    var inputs: Set<String> = ["BuiltInMicrophoneDevice"]
    // macOS keeps re-selecting the headset as it re-publishes itself: three switches, then out.
    for round in 0..<3 {
        inputs = round.isMultiple(of: 2) ? ["BuiltInMicrophoneDevice", "headset"] : ["BuiltInMicrophoneDevice", "headset", "headset-2"]
        #expect(keeper.evaluate(now: now, preferred: preferred, inputs: inputs, current: "headset")
                == .switchTo("BuiltInMicrophoneDevice"))
        keeper.didSwitch(to: "BuiltInMicrophoneDevice", at: now)
        now += 1
    }
    inputs = ["BuiltInMicrophoneDevice", "headset"]
    #expect(keeper.evaluate(now: now, preferred: preferred, inputs: inputs, current: "headset") == .stay(.backingOff))
    // Still out a minute later, even on a fresh automatic change.
    #expect(keeper.evaluate(now: now + 60, preferred: preferred, inputs: ["BuiltInMicrophoneDevice", "headset", "x"],
                            current: "headset") == .stay(.backingOff))
    // Back after the backoff.
    #expect(keeper.evaluate(now: now + PreferredInputKeeper.backoff + 1, preferred: preferred,
                            inputs: ["BuiltInMicrophoneDevice", "headset"], current: "headset")
            == .switchTo("BuiltInMicrophoneDevice"))
}

// MARK: Unplug guard

private let headphones = output("headphones", .builtIn, name: "External Headphones")

private func fallback(_ lost: SoundDevice, _ speakers: SoundDevice) -> UnplugGuard.Event {
    .fallback(UnplugGuard.Fallback(lost: lost, speakers: speakers))
}

@Test func speakersAreGuardedWhenTheOutputVanishes() {
    var guardian = UnplugGuard()
    #expect(guardian.observe(now: 0, outputs: [speakers, jbl], departed: [], defaultOutput: "jbl") == nil)
    // The JBL switches off; macOS falls back to the speakers in the same refresh.
    #expect(guardian.observe(now: 10, outputs: [speakers], departed: ["jbl"], defaultOutput: "speakers")
            == fallback(jbl, speakers))
}

@Test func removalSeenJustBeforeTheDefaultChangeCounts() {
    var guardian = UnplugGuard()
    _ = guardian.observe(now: 0, outputs: [speakers, headphones], departed: [], defaultOutput: "headphones")
    // The device list notification lands first, the default output one 0.4 s later.
    #expect(guardian.observe(now: 5, outputs: [speakers], departed: ["headphones"], defaultOutput: "headphones") == nil)
    #expect(guardian.observe(now: 5.4, outputs: [speakers], departed: [], defaultOutput: "speakers")
            == fallback(headphones, speakers))
}

@Test func defaultChangeSeenJustBeforeTheRemovalCounts() {
    var guardian = UnplugGuard()
    _ = guardian.observe(now: 0, outputs: [speakers, jbl], departed: [], defaultOutput: "jbl")
    // macOS moves to the speakers while the JBL still lingers in the list, and drops it 0.2 s later.
    #expect(guardian.observe(now: 10, outputs: [speakers, jbl], departed: [], defaultOutput: "speakers") == nil)
    #expect(guardian.observe(now: 10.2, outputs: [speakers], departed: ["jbl"], defaultOutput: "speakers")
            == fallback(jbl, speakers))
    // Once.
    #expect(guardian.observe(now: 10.4, outputs: [speakers], departed: [], defaultOutput: "speakers") == nil)
    // Nor when the default moves on meanwhile, or the removal comes too late.
    var movedOn = UnplugGuard()
    _ = movedOn.observe(now: 0, outputs: [speakers, jbl, hdmi], departed: [], defaultOutput: "jbl")
    _ = movedOn.observe(now: 10, outputs: [speakers, jbl, hdmi], departed: [], defaultOutput: "speakers")
    _ = movedOn.observe(now: 10.3, outputs: [speakers, jbl, hdmi], departed: [], defaultOutput: "tv")
    #expect(movedOn.observe(now: 10.5, outputs: [speakers, hdmi], departed: ["jbl"], defaultOutput: "tv") == nil)
    var late = UnplugGuard()
    _ = late.observe(now: 0, outputs: [speakers, jbl], departed: [], defaultOutput: "jbl")
    _ = late.observe(now: 10, outputs: [speakers, jbl], departed: [], defaultOutput: "speakers")
    #expect(late.observe(now: 11.5, outputs: [speakers], departed: ["jbl"], defaultOutput: "speakers") == nil)
}

@Test func aSwitchIsNeverGuarded() {
    var guardian = UnplugGuard()
    _ = guardian.observe(now: 0, outputs: [speakers, jbl], departed: [], defaultOutput: "jbl")
    // Picked the speakers by hand: the JBL is still there.
    #expect(guardian.observe(now: 5, outputs: [speakers, jbl], departed: [], defaultOutput: "speakers") == nil)
    #expect(guardian.observe(now: 5.5, outputs: [speakers, jbl], departed: [], defaultOutput: "speakers") == nil)
    // Switched away first, and only later turned the JBL off.
    _ = guardian.observe(now: 6, outputs: [speakers, jbl], departed: [], defaultOutput: "jbl")
    #expect(guardian.observe(now: 7, outputs: [speakers, jbl], departed: [], defaultOutput: "speakers") == nil)
    #expect(guardian.observe(now: 9, outputs: [speakers], departed: ["jbl"], defaultOutput: "speakers") == nil)
}

@Test func onlyAFallbackToBuiltInWithinTheWindowCounts() {
    var guardian = UnplugGuard()
    _ = guardian.observe(now: 0, outputs: [speakers, jbl, hdmi], departed: [], defaultOutput: "jbl")
    // To the TV instead of the speakers.
    #expect(guardian.observe(now: 1, outputs: [speakers, hdmi], departed: ["jbl"], defaultOutput: "tv") == nil)
    // A removal older than the window.
    var late = UnplugGuard()
    _ = late.observe(now: 0, outputs: [speakers, jbl], departed: [], defaultOutput: "jbl")
    _ = late.observe(now: 1, outputs: [speakers], departed: ["jbl"], defaultOutput: nil)
    #expect(late.observe(now: 3, outputs: [speakers], departed: [], defaultOutput: "speakers") == nil)
    // An unknown default output keeps the last one instead of forgetting it.
    var unknown = UnplugGuard()
    _ = unknown.observe(now: 0, outputs: [speakers, jbl], departed: [], defaultOutput: "jbl")
    _ = unknown.observe(now: 1, outputs: [speakers], departed: ["jbl"], defaultOutput: nil)
    #expect(unknown.observe(now: 1.2, outputs: [speakers], departed: [], defaultOutput: "speakers")
            == fallback(jbl, speakers))
    // Nothing before the first reading.
    var fresh = UnplugGuard()
    #expect(fresh.observe(now: 0, outputs: [speakers], departed: ["jbl"], defaultOutput: "speakers") == nil)
}

@Test func speakersGoBackUpWhenTheLostOutputReturns() {
    var guardian = UnplugGuard()
    _ = guardian.observe(now: 0, outputs: [speakers, jbl], departed: [], defaultOutput: "jbl")
    let lostJBL = UnplugGuard.Fallback(lost: jbl, speakers: speakers)
    #expect(guardian.observe(now: 10, outputs: [speakers], departed: ["jbl"], defaultOutput: "speakers")
            == .fallback(lostJBL))
    guardian.record(lostJBL, action: .lower(to: 0.25), levelBefore: 0.8)
    // Another output becoming the default is not the JBL coming back.
    _ = guardian.observe(now: 20, outputs: [speakers, hdmi], departed: [], defaultOutput: "tv")
    _ = guardian.observe(now: 30, outputs: [speakers, hdmi], departed: [], defaultOutput: "speakers")
    // The JBL reconnects and macOS makes it the output: the speakers are no longer playing.
    let back = guardian.observe(now: 60, outputs: [speakers, hdmi, jbl], departed: [], defaultOutput: "jbl")
    let quietened = UnplugGuard.Quietened(speakers: "speakers", lost: ["jbl"], action: .lower(to: 0.25),
                                          levelBefore: 0.8)
    #expect(back == .returned(quietened))
    #expect(UnplugGuard.restore(quietened, volume: 0.25, isMuted: false) == .volume(0.8))
    #expect(UnplugGuard.restore(quietened, volume: 0.26, isMuted: false) == .volume(0.8))   // quantised
    // Set by the user since: theirs stands.
    #expect(UnplugGuard.restore(quietened, volume: 0.5, isMuted: false) == .none)
    #expect(UnplugGuard.restore(quietened, volume: 0.1, isMuted: false) == .none)
    // Once.
    _ = guardian.observe(now: 70, outputs: [speakers, hdmi, jbl], departed: [], defaultOutput: "speakers")
    #expect(guardian.observe(now: 80, outputs: [speakers, hdmi, jbl], departed: [], defaultOutput: "jbl") == nil)
    #expect(guardian.quietened == nil)
}

@Test func aMuteIsUndoneOnlyWhileItHolds() {
    let quietened = UnplugGuard.Quietened(speakers: "speakers", lost: ["jbl"], action: .mute, levelBefore: 0.8)
    #expect(UnplugGuard.restore(quietened, volume: 0.8, isMuted: true) == .unmute)
    #expect(UnplugGuard.restore(quietened, volume: 0.8, isMuted: false) == .none)
}

@Test func aSecondFallbackKeepsTheFirstLevel() {
    var guardian = UnplugGuard()
    let lostJBL = UnplugGuard.Fallback(lost: jbl, speakers: speakers)
    let lostHeadphones = UnplugGuard.Fallback(lost: headphones, speakers: speakers)
    guardian.record(lostJBL, action: .lower(to: 0.25), levelBefore: 0.8)
    // The headphones drop too while the speakers are still down: either one's return restores 0.8.
    guardian.record(lostHeadphones, action: .none, levelBefore: 0.25)
    #expect(guardian.quietened == UnplugGuard.Quietened(speakers: "speakers", lost: ["jbl", "headphones"],
                                                        action: .lower(to: 0.25), levelBefore: 0.8))
    // Turned up again in between: the guard acts again and starts from that level.
    guardian.record(lostJBL, action: .lower(to: 0.25), levelBefore: 0.6)
    #expect(guardian.quietened?.levelBefore == 0.6)
    #expect(guardian.quietened?.lost == ["jbl", "headphones"])
    // Nothing done and nothing to add to: nothing to restore.
    var idle = UnplugGuard()
    idle.record(lostJBL, action: .none, levelBefore: 0.2)
    #expect(idle.quietened == nil)
}

@Test func guardOnlyEverTurnsDown() {
    #expect(UnplugGuard.action(mode: .lower, level: 0.25, volume: 0.8, isMuted: false, canSetVolume: true, canMute: true)
            == .lower(to: 0.25))
    #expect(UnplugGuard.action(mode: .lower, level: 0.25, volume: 0.25, isMuted: false, canSetVolume: true, canMute: true)
            == .none)
    #expect(UnplugGuard.action(mode: .lower, level: 0.25, volume: 0.1, isMuted: false, canSetVolume: true, canMute: true)
            == .none)
    #expect(UnplugGuard.action(mode: .lower, level: 0.25, volume: 0.8, isMuted: false, canSetVolume: false, canMute: true)
            == .none)
    #expect(UnplugGuard.action(mode: .mute, level: 0.25, volume: 0.8, isMuted: false, canSetVolume: true, canMute: true)
            == .mute)
    #expect(UnplugGuard.action(mode: .mute, level: 0.25, volume: 0.8, isMuted: true, canSetVolume: true, canMute: true)
            == .none)
    // No mute control: volume 0 instead.
    #expect(UnplugGuard.action(mode: .mute, level: 0.25, volume: 0.8, isMuted: false, canSetVolume: true, canMute: false)
            == .lower(to: 0))
    #expect(UnplugGuard.action(mode: .off, level: 0.25, volume: 1, isMuted: false, canSetVolume: true, canMute: true)
            == .none)
}

// MARK: Unplug guard: apps routed by Per-App Audio

private let airpods = output("airpods", .bluetooth, name: "AirPods")
/// Spotify, routed to the JBL, which is (or isn't) serving it.
private func spotifyOnJBL(serving: Bool = true) -> UnplugGuard.RoutedOutput {
    .init(appKey: "com.spotify.client", deviceUID: "jbl", serving: serving)
}
private let spotifyToken = "com.spotify.client\njbl"

@Test func speakersAreGuardedWhenARoutedDeviceVanishes() {
    var guardian = UnplugGuard()
    // The default stays on the speakers throughout: only the route's device leaves.
    #expect(guardian.observe(now: 0, outputs: [speakers, jbl], departed: [], defaultOutput: "speakers") == nil)
    #expect(guardian.observeRoutes(outputs: [speakers, jbl], departed: [], defaultOutput: "speakers",
                                   routes: [spotifyOnJBL()]) == nil)
    #expect(guardian.observe(now: 10, outputs: [speakers], departed: ["jbl"], defaultOutput: "speakers") == nil)
    let event = guardian.observeRoutes(outputs: [speakers], departed: ["jbl"], defaultOutput: "speakers",
                                       routes: [spotifyOnJBL()])
    #expect(event == .fallback(UnplugGuard.Fallback(lost: jbl, speakers: speakers, routes: [spotifyToken])))
}

@Test func aRouteLeavingIsNoFallbackUnlessTheSpeakersTakeIt() {
    // The default is the AirPods: the routed app's audio lands there, not on the speakers.
    var onAirPods = UnplugGuard()
    _ = onAirPods.observe(now: 0, outputs: [speakers, jbl, airpods], departed: [], defaultOutput: "airpods")
    #expect(onAirPods.observeRoutes(outputs: [speakers, airpods], departed: ["jbl"], defaultOutput: "airpods",
                                    routes: [spotifyOnJBL()]) == nil)
    // A device nobody routes to leaving is not this guard's business.
    var unrouted = UnplugGuard()
    _ = unrouted.observe(now: 0, outputs: [speakers, jbl], departed: [], defaultOutput: "speakers")
    #expect(unrouted.observeRoutes(outputs: [speakers], departed: ["jbl"], defaultOutput: "speakers", routes: []) == nil)
    // Nor is one whose route is to a different device.
    #expect(unrouted.observeRoutes(outputs: [speakers, airpods], departed: ["jbl"], defaultOutput: "speakers",
                                   routes: [.init(appKey: "app", deviceUID: "airpods", serving: true)]) == nil)
    // Nothing leaving, nothing to do, however the routes look.
    #expect(unrouted.observeRoutes(outputs: [speakers, jbl], departed: [], defaultOutput: "speakers",
                                   routes: [spotifyOnJBL(serving: false)]) == nil)
}

@Test func aRoutedFallbackIsRecordedPerAppAndNotPerDevice() {
    var guardian = UnplugGuard()
    _ = guardian.observe(now: 0, outputs: [speakers, jbl], departed: [], defaultOutput: "speakers")
    let fallback = UnplugGuard.Fallback(lost: jbl, speakers: speakers, routes: [spotifyToken])
    guardian.record(fallback, action: .lower(to: 0.25), levelBefore: 0.8)
    #expect(guardian.quietened == UnplugGuard.Quietened(speakers: "speakers", lost: [], routes: [spotifyToken],
                                                        action: .lower(to: 0.25), levelBefore: 0.8))
    // Already quiet: nothing recorded when nothing was done and nothing is held.
    var idle = UnplugGuard()
    idle.record(fallback, action: .none, levelBefore: 0.2)
    #expect(idle.quietened == nil)
}

@Test func aRouteServedAgainLeavesTheSpeakersDownWhileTheyAreTheOutput() {
    var guardian = UnplugGuard()
    _ = guardian.observe(now: 0, outputs: [speakers, jbl], departed: [], defaultOutput: "speakers")
    guardian.record(.init(lost: jbl, speakers: speakers, routes: [spotifyToken]), action: .lower(to: 0.25), levelBefore: 0.8)
    // The JBL is listed again, but Spotify's tap is still on the speakers: they stay down.
    #expect(guardian.observeRoutes(outputs: [speakers, jbl], departed: [], defaultOutput: "speakers",
                                   routes: [spotifyOnJBL(serving: false)]) == nil)
    #expect(guardian.quietened?.routes == [spotifyToken])
    // The board still says "served" for a device that has just left (it describes the tap that
    // was on it): not served until the device is listed.
    #expect(guardian.observeRoutes(outputs: [speakers], departed: [], defaultOutput: "speakers",
                                   routes: [spotifyOnJBL(serving: true)]) == nil)
    // The route's gone from the board (the app quit): not served either.
    #expect(guardian.observeRoutes(outputs: [speakers, jbl], departed: [], defaultOutput: "speakers", routes: []) == nil)
    #expect(guardian.quietened?.routes == [spotifyToken])
    // Spotify is on the JBL again, but the speakers are still the default output and whatever
    // else is playing is on them: nothing is raised, however often the guard looks.
    for _ in 0..<3 {
        #expect(guardian.observeRoutes(outputs: [speakers, jbl], departed: [], defaultOutput: "speakers",
                                       routes: [spotifyOnJBL(serving: true)]) == nil)
        #expect(guardian.observe(now: 20, outputs: [speakers, jbl], departed: [], defaultOutput: "speakers") == nil)
    }
    let waiting = UnplugGuard.Quietened(speakers: "speakers", lost: [], routes: [], action: .lower(to: 0.25),
                                        levelBefore: 0.8)
    #expect(guardian.quietened == waiting)
    // Not while the default output is unknown either.
    #expect(guardian.observeRoutes(outputs: [speakers, jbl], departed: [], defaultOutput: nil,
                                   routes: [spotifyOnJBL(serving: true)]) == nil)
    // The default output moves off the speakers (headphones go in): now they go back, in silence.
    #expect(guardian.observe(now: 300, outputs: [speakers, jbl, airpods], departed: [], defaultOutput: "airpods") == nil)
    let back = guardian.observeRoutes(outputs: [speakers, jbl, airpods], departed: [], defaultOutput: "airpods",
                                      routes: [spotifyOnJBL(serving: true)])
    #expect(back == .returned(waiting))
    #expect(UnplugGuard.restore(waiting, volume: 0.25, isMuted: false) == .volume(0.8))
    // Once.
    #expect(guardian.quietened == nil)
    #expect(guardian.observeRoutes(outputs: [speakers, jbl, airpods], departed: [], defaultOutput: "airpods",
                                   routes: [spotifyOnJBL(serving: true)]) == nil)
}

@Test func speakersWaitingForTheDefaultToMoveStillWaitForARouteThatLeavesAgain() {
    var guardian = UnplugGuard()
    _ = guardian.observe(now: 0, outputs: [speakers, jbl], departed: [], defaultOutput: "speakers")
    guardian.record(.init(lost: jbl, speakers: speakers, routes: [spotifyToken]), action: .lower(to: 0.25), levelBefore: 0.8)
    #expect(guardian.observeRoutes(outputs: [speakers, jbl], departed: [], defaultOutput: "speakers",
                                   routes: [spotifyOnJBL()]) == nil)
    #expect(guardian.quietened?.routes == [])
    // The JBL goes again: the speakers are already down, and the route joins what they wait for
    // with the first level kept.
    let again = guardian.observeRoutes(outputs: [speakers], departed: ["jbl"], defaultOutput: "speakers",
                                       routes: [spotifyOnJBL()])
    guard case .fallback(let fallback)? = again else { Issue.record("expected a fallback"); return }
    guardian.record(fallback, action: .none, levelBefore: 0.25)
    #expect(guardian.quietened == UnplugGuard.Quietened(speakers: "speakers", lost: [], routes: [spotifyToken],
                                                        action: .lower(to: 0.25), levelBefore: 0.8))
    // The default moving elsewhere is not enough while that route is still away.
    _ = guardian.observe(now: 30, outputs: [speakers, airpods], departed: [], defaultOutput: "airpods")
    #expect(guardian.observeRoutes(outputs: [speakers, airpods], departed: [], defaultOutput: "airpods",
                                   routes: [spotifyOnJBL(serving: false)]) == nil)
    #expect(guardian.quietened != nil)
}

@Test func everyRoutedAppMustBeServedBeforeTheSpeakersGoUp() {
    var guardian = UnplugGuard()
    _ = guardian.observe(now: 0, outputs: [speakers, jbl], departed: [], defaultOutput: "speakers")
    let safari = UnplugGuard.RoutedOutput(appKey: "com.apple.Safari", deviceUID: "jbl", serving: true)
    let event = guardian.observeRoutes(outputs: [speakers], departed: ["jbl"], defaultOutput: "speakers",
                                       routes: [spotifyOnJBL(), safari])
    guard case .fallback(let fallback)? = event else { Issue.record("expected a fallback"); return }
    #expect(fallback.routes == [spotifyToken, "com.apple.Safari\njbl"])
    guardian.record(fallback, action: .lower(to: 0.25), levelBefore: 0.8)
    // The default has moved to the AirPods meanwhile, so only the routes hold the speakers down.
    // Spotify comes back first; Safari is still on a fallback.
    _ = guardian.observe(now: 5, outputs: [speakers, jbl, airpods], departed: [], defaultOutput: "airpods")
    #expect(guardian.observeRoutes(outputs: [speakers, jbl, airpods], departed: [], defaultOutput: "airpods",
                                   routes: [spotifyOnJBL(), .init(appKey: "com.apple.Safari", deviceUID: "jbl", serving: false)])
            == nil)
    #expect(guardian.quietened?.routes == ["com.apple.Safari\njbl"])
    #expect(guardian.observeRoutes(outputs: [speakers, jbl, airpods], departed: [], defaultOutput: "airpods",
                                   routes: [spotifyOnJBL(), safari]) != nil)
    #expect(guardian.quietened == nil)
}

@Test func aLostDefaultAndALostRouteWaitForEachOther() {
    var guardian = UnplugGuard()
    _ = guardian.observe(now: 0, outputs: [speakers, jbl], departed: [], defaultOutput: "jbl")
    // The JBL was the default and Spotify's route: both fallbacks arrive for the one disconnect.
    let lostDefault = guardian.observe(now: 10, outputs: [speakers], departed: ["jbl"], defaultOutput: "speakers")
    guard case .fallback(let defaultFallback)? = lostDefault else { Issue.record("expected a fallback"); return }
    guardian.record(defaultFallback, action: .lower(to: 0.25), levelBefore: 0.8)
    let lostRoute = guardian.observeRoutes(outputs: [speakers], departed: ["jbl"], defaultOutput: "speakers",
                                           routes: [spotifyOnJBL()])
    guard case .fallback(let routeFallback)? = lostRoute else { Issue.record("expected a route fallback"); return }
    guardian.record(routeFallback, action: .none, levelBefore: 0.25)   // already down
    #expect(guardian.quietened == UnplugGuard.Quietened(speakers: "speakers", lost: ["jbl"], routes: [spotifyToken],
                                                        action: .lower(to: 0.25), levelBefore: 0.8))
    // The JBL is the default again, but Spotify is still on the speakers until its tap moves.
    #expect(guardian.observe(now: 60, outputs: [speakers, jbl], departed: [], defaultOutput: "jbl") == nil)
    #expect(guardian.quietened?.lost == [])
    #expect(guardian.observeRoutes(outputs: [speakers, jbl], departed: [], defaultOutput: "jbl",
                                   routes: [spotifyOnJBL(serving: false)]) == nil)
    // Now it is.
    #expect(guardian.observeRoutes(outputs: [speakers, jbl], departed: [], defaultOutput: "jbl",
                                   routes: [spotifyOnJBL()]) != nil)
    #expect(guardian.quietened == nil)
    // And the other order: the route is served first, the default returns later.
    var other = UnplugGuard()
    other.record(defaultFallback, action: .lower(to: 0.25), levelBefore: 0.8)
    other.record(routeFallback, action: .none, levelBefore: 0.25)
    _ = other.observe(now: 0, outputs: [speakers, jbl], departed: [], defaultOutput: "speakers")
    #expect(other.observeRoutes(outputs: [speakers, jbl], departed: [], defaultOutput: "speakers",
                                routes: [spotifyOnJBL()]) == nil)   // the default's output is still away
    #expect(other.quietened?.routes == [])
    #expect(other.observe(now: 70, outputs: [speakers, jbl], departed: [], defaultOutput: "jbl") != nil)
}

@Test func aRouteThatFlapsNeverRaisesTheSpeakersWhileTheyAreTheOutput() {
    // The JBL leaves and is back inside Per-App Audio's coalescing window: the board never
    // published "not served", so the route looks served the moment the device is listed again,
    // although the app may still be on the speakers. Nothing may be raised on that.
    var guardian = UnplugGuard()
    _ = guardian.observe(now: 0, outputs: [speakers, jbl], departed: [], defaultOutput: "speakers")
    let gone = guardian.observeRoutes(outputs: [speakers], departed: ["jbl"], defaultOutput: "speakers",
                                      routes: [spotifyOnJBL()])
    guard case .fallback(let fallback)? = gone else { Issue.record("expected a fallback"); return }
    guardian.record(fallback, action: .mute, levelBefore: 0.8)
    #expect(guardian.observe(now: 0.1, outputs: [speakers, jbl], departed: [], defaultOutput: "speakers") == nil)
    #expect(guardian.observeRoutes(outputs: [speakers, jbl], departed: [], defaultOutput: "speakers",
                                   routes: [spotifyOnJBL()]) == nil)
    #expect(guardian.quietened?.action == .mute, "still muted, still remembered")
}

// MARK: Mute all microphones

@Test func muteUsesTheMuteControlElseVolumeZero() {
    var book = MicMuteBook()
    book.beginMute()
    // A main mute wins over channel mutes and any volume.
    #expect(book.silence(uid: "mac", controls: MicControls(mute: [0: false, 1: false], volume: [0: 0.54]))
            == [.mute(element: 0, true)])
    // Channel mutes only.
    #expect(book.silence(uid: "usb", controls: MicControls(mute: [2: false, 1: true]))
            == [.mute(element: 1, true), .mute(element: 2, true)])
    // No mute: volume 0 on the main element, else every channel.
    #expect(book.silence(uid: "cam", controls: MicControls(volume: [1: 0.7, 2: 0.6]))
            == [.volume(element: 1, 0), .volume(element: 2, 0)])
    #expect(book.silence(uid: "dumb", controls: MicControls()) == nil)
    #expect(book.saved.count == 3)
}

@Test func unmuteRestoresExactlyWhatWasThere() {
    var book = MicMuteBook()
    book.beginMute()
    _ = book.silence(uid: "mac", controls: MicControls(mute: [0: false]))
    _ = book.silence(uid: "usb", controls: MicControls(mute: [1: true, 2: false]))   // one channel was muted already
    _ = book.silence(uid: "cam", controls: MicControls(volume: [0: 0.42]))
    let restores = book.endMute(connected: ["mac", "usb", "cam"])
    #expect(restores["mac"] == [.mute(element: 0, false)])
    #expect(restores["usb"] == [.mute(element: 1, true), .mute(element: 2, false)])
    #expect(restores["cam"] == [.volume(element: 0, 0.42)])
    #expect(!book.isMuted)
    #expect(book.isIdle)
}

@Test func aMicConnectingWhileMutedIsSilencedAndKeepsItsFirstRecord() {
    var book = MicMuteBook()
    book.beginMute()
    _ = book.silence(uid: "usb", controls: MicControls(volume: [0: 0.8]))
    // Unplugged and plugged back in while muted; its driver reset it to full.
    #expect(book.reconnected(uid: "usb", controls: MicControls(volume: [0: 1])) == [.volume(element: 0, 0)])
    // A brand new one is silenced with its own record.
    #expect(book.reconnected(uid: "headset", controls: MicControls(mute: [0: false])) == [.mute(element: 0, true)])
    let restores = book.endMute(connected: ["usb", "headset"])
    #expect(restores["usb"] == [.volume(element: 0, 0.8)])          // the level from before the mute
    #expect(restores["headset"] == [.mute(element: 0, false)])
}

@Test func anAbsentMicIsOwedItsRestore() {
    var book = MicMuteBook()
    book.beginMute()
    _ = book.silence(uid: "usb", controls: MicControls(mute: [0: false]))
    _ = book.silence(uid: "airpods", controls: MicControls(volume: [0: 0.6]))
    let restores = book.endMute(connected: ["usb"])
    #expect(restores.keys.sorted() == ["usb"])
    #expect(!book.isIdle)
    // Back, still silenced (coreaudiod remembered it): restored.
    #expect(book.reconnected(uid: "airpods", controls: MicControls(volume: [0: 0])) == [.volume(element: 0, 0.6)])
    #expect(book.isIdle)
    // Once only.
    #expect(book.reconnected(uid: "airpods", controls: MicControls(volume: [0: 0])) == [])
}

@Test func anOwedMicThatCameBackUnsilencedIsLeftAlone() {
    var book = MicMuteBook()
    book.beginMute()
    _ = book.silence(uid: "usb", controls: MicControls(mute: [0: false]))
    _ = book.endMute(connected: [])
    #expect(book.reconnected(uid: "usb", controls: MicControls(mute: [0: false])) == [])
    #expect(book.isIdle)
}

@Test func mutingAgainBeforeAnOwedMicReturnsKeepsItsOriginalLevel() {
    var book = MicMuteBook()
    book.beginMute()
    _ = book.silence(uid: "usb", controls: MicControls(volume: [0: 0.8]))
    _ = book.endMute(connected: [])                  // it was away
    book.beginMute()
    // It comes back still at 0 from the first mute: 0 must not become "the level before".
    #expect(book.reconnected(uid: "usb", controls: MicControls(volume: [0: 0])) == [.volume(element: 0, 0)])
    #expect(book.endMute(connected: ["usb"])["usb"] == [.volume(element: 0, 0.8)])
    #expect(book.isIdle)
}

@Test func aMicThatDidNotTakeTheWriteIsSilencedAgain() {
    var book = MicMuteBook()
    book.beginMute()
    _ = book.silence(uid: "headset", controls: MicControls(mute: [0: false]))
    _ = book.silence(uid: "cam", controls: MicControls(volume: [1: 0.7, 2: 0.6]))
    // Still live a second later (the write didn't take, or the device reset itself).
    #expect(book.resilence(uid: "headset", controls: MicControls(mute: [0: false])) == [.mute(element: 0, true)])
    #expect(book.resilence(uid: "cam", controls: MicControls(volume: [1: 0, 2: 0.6]))
            == [.volume(element: 1, 0), .volume(element: 2, 0)])
    // Silenced as left: nothing to do.
    #expect(book.resilence(uid: "headset", controls: MicControls(mute: [0: true])) == [])
    #expect(book.resilence(uid: "cam", controls: MicControls(volume: [1: 0, 2: 0])) == [])
    // Not one of this mute's, or no mute at all.
    #expect(book.resilence(uid: "other", controls: MicControls(mute: [0: false])) == [])
    _ = book.endMute(connected: ["headset", "cam"])
    #expect(book.resilence(uid: "headset", controls: MicControls(mute: [0: false])) == [])
}

@Test func micBookSurvivesJSON() throws {
    var book = MicMuteBook()
    book.beginMute()
    _ = book.silence(uid: "a", controls: MicControls(mute: [0: true]))
    _ = book.silence(uid: "b", controls: MicControls(volume: [1: 0.25, 2: 0.5]))
    let data = try JSONEncoder().encode(book)
    #expect(try JSONDecoder().decode(MicMuteBook.self, from: data) == book)
}
