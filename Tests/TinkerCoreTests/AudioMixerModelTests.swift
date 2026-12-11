import Testing
@testable import TinkerCore

@Test func audioSettingsDefaults() {
    let s = AppAudioSettings()
    #expect(s.volume == 1)
    #expect(s.muted == false)
    #expect(s.outputDeviceUID == nil)
}

@Test func audioAppEquatable() {
    #expect(AudioApp(pid: 1, bundleID: "b", name: "n") == AudioApp(pid: 1, bundleID: "b", name: "n"))
}

@Test func mixerPersistsAndReloads() {
    let store = InMemoryStore()
    let m1 = AudioMixerModel(store: store)
    m1.setVolume(0.5, for: "com.spotify.client")
    m1.setMuted(true, for: "com.spotify.client")
    m1.setOutputDevice("AirPods-UID", for: "com.spotify.client")
    let m2 = AudioMixerModel(store: store)  // fresh instance, same store
    let s = m2.settings(for: "com.spotify.client")
    #expect(s.volume == 0.5)
    #expect(s.muted == true)
    #expect(s.outputDeviceUID == "AirPods-UID")
}

@Test func mixerDefaultsForUnknownApp() {
    let m = AudioMixerModel(store: InMemoryStore())
    #expect(m.settings(for: "unknown") == AppAudioSettings())
}

@Test func mixerClearOutputDevice() {
    let m = AudioMixerModel(store: InMemoryStore())
    m.setOutputDevice("X", for: "b")
    m.setOutputDevice(nil, for: "b")
    #expect(m.settings(for: "b").outputDeviceUID == nil)
}

@Test func deviceGainDefaultsToUnity() {
    let m = AudioMixerModel(store: InMemoryStore())
    #expect(m.deviceGain(for: "unknown-device") == 1)
}

@Test func deviceGainPersistsAndReloads() {
    let store = InMemoryStore()
    let m1 = AudioMixerModel(store: store)
    m1.setDeviceGain(0.4, for: "HDMI-UID")
    let m2 = AudioMixerModel(store: store)  // fresh instance, same store
    #expect(m2.deviceGain(for: "HDMI-UID") == 0.4)
}

@Test func deviceGainsAreIndependentPerUID() {
    let m = AudioMixerModel(store: InMemoryStore())
    m.setDeviceGain(0.25, for: "HDMI-UID")
    m.setDeviceGain(0.75, for: "DisplayPort-UID")
    #expect(m.deviceGain(for: "HDMI-UID") == 0.25)
    #expect(m.deviceGain(for: "DisplayPort-UID") == 0.75)
}

@Test func deviceGainDoesNotCollideWithAppKeys() {
    let m = AudioMixerModel(store: InMemoryStore())
    let shared = "AirPods-UID"  // same string used as both a bundle id and a device uid
    m.setVolume(0.5, for: shared)
    m.setMuted(true, for: shared)
    m.setOutputDevice("other", for: shared)
    m.setDeviceGain(0.2, for: shared)
    let s = m.settings(for: shared)
    #expect(s.volume == 0.5)
    #expect(s.muted == true)
    #expect(s.outputDeviceUID == "other")
    #expect(m.deviceGain(for: shared) == 0.2)
}
