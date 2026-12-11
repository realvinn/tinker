import Testing
@testable import TinkerCore

// MARK: - Settings keys by owning app

@Test func aHelperIsKeyedByItsOwningApp() {
    #expect(AudioSettingsKeys.key(ownerBundleID: "com.google.Chrome", caBundleID: "com.google.Chrome.helper",
                                  processName: "Google Chrome Helper", pid: 34160) == "com.google.Chrome")
}

@Test func webKitIsKeyedByTheAppHostingIt() {
    // Safari's and Mail's WebKit.GPU used to share one key; each now follows its host.
    #expect(AudioSettingsKeys.key(ownerBundleID: "com.apple.Safari", caBundleID: "com.apple.WebKit.GPU",
                                  processName: "com.apple.WebKit.GPU", pid: 900) == "com.apple.Safari")
    #expect(AudioSettingsKeys.key(ownerBundleID: "com.apple.mail", caBundleID: "com.apple.WebKit.GPU",
                                  processName: "com.apple.WebKit.GPU", pid: 901) == "com.apple.mail")
}

@Test func withoutAnOwnerBundleTheProcessesOwnIDIsUsedByTheHelperRule() {
    #expect(AudioSettingsKeys.key(ownerBundleID: nil, caBundleID: "com.hnc.Discord.helper.Renderer",
                                  processName: nil, pid: 5) == "com.hnc.Discord")
}

@Test func aBundlelessProcessIsKeyedByItsNameNotItsPid() {
    // systemsoundserverd has no bundle and owns itself; its saved key was its name.
    #expect(AudioSettingsKeys.key(ownerBundleID: nil, caBundleID: nil, processName: "systemsoundserverd",
                                  pid: 42851) == "systemsoundserverd")
    #expect(AudioSettingsKeys.key(ownerBundleID: "", caBundleID: "", processName: "", pid: 7) == "pid.7")
}

@Test func legacyKeysListTheOldRulesWithoutTheNewKey() {
    #expect(AudioSettingsKeys.legacyKeys(caBundleID: "com.hnc.Discord.helper.Renderer", pid: 2226,
                                         key: "com.hnc.Discord")
            == ["com.hnc.Discord.helper.Renderer", "pid.2226"])
    #expect(AudioSettingsKeys.legacyKeys(caBundleID: "com.apple.WebKit.GPU", pid: 92484, key: "com.apple.Safari")
            == ["com.apple.WebKit.GPU", "pid.92484"])
    #expect(AudioSettingsKeys.legacyKeys(caBundleID: "com.spotify.client", pid: 5584, key: "com.spotify.client")
            == ["pid.5584"])
    #expect(AudioSettingsKeys.legacyKeys(caBundleID: nil, pid: 2440, key: "com.nousresearch.hermes")
            == ["pid.2440"])
}

@Test func anAppStartedByAnotherAppKeepsItsOwnKeyAndSettings() {
    // Spotify run from Terminal: an app of its own, so it owns itself. Its key is its own ID, which
    // therefore isn't a legacy key: nothing moves its saved route to Terminal or resets it.
    let resolver = OwningAppResolver(responsiblePID: { $0 == 600 ? 500 : nil }, parentPID: { _ in 1 },
                                     isTopLevelApp: { $0 == 500 || $0 == 600 })
    #expect(resolver.owner(of: 600) == 600)
    let key = AudioSettingsKeys.key(ownerBundleID: "com.spotify.client", caBundleID: "com.spotify.client",
                                    processName: "Spotify", pid: 600)
    #expect(key == "com.spotify.client")
    let legacy = AudioSettingsKeys.legacyKeys(caBundleID: "com.spotify.client", pid: 600, key: key)
    #expect(legacy == ["pid.600"])

    let store = InMemoryStore()
    let model = AudioMixerModel(store: store)
    model.setOutputDevice("JBL", for: "com.spotify.client")
    #expect(AudioSettingsMigration.adopt(legacy: legacy, into: key, store: store) == nil)
    #expect(model.settings(for: "com.spotify.client") == AppAudioSettings(outputDeviceUID: "JBL"))
    #expect(model.settings(for: "com.apple.Terminal") == AppAudioSettings())
}

// MARK: - Migration

@Test func legacySettingsMoveToTheOwnerKeyOnce() {
    let store = InMemoryStore()
    let model = AudioMixerModel(store: store)
    model.setVolume(0.4, for: "com.apple.WebKit.GPU")
    model.setOutputDevice("JBL", for: "com.apple.WebKit.GPU")

    let moved = AudioSettingsMigration.adopt(legacy: ["com.apple.WebKit.GPU", "pid.9"], into: "com.apple.Safari",
                                             store: store)
    #expect(moved == "com.apple.WebKit.GPU")
    // Read back through the model: the migration writes the model's own layout.
    #expect(model.settings(for: "com.apple.Safari") == AppAudioSettings(volume: 0.4, outputDeviceUID: "JBL"))
    #expect(model.settings(for: "com.apple.WebKit.GPU") == AppAudioSettings())

    // Mail's WebKit comes along later: the legacy key was spent, so Mail starts untouched.
    #expect(AudioSettingsMigration.adopt(legacy: ["com.apple.WebKit.GPU"], into: "com.apple.mail", store: store) == nil)
    #expect(model.settings(for: "com.apple.mail") == AppAudioSettings())
}

@Test func anOwnerWithItsOwnSettingsKeepsThem() {
    let store = InMemoryStore()
    let model = AudioMixerModel(store: store)
    model.setVolume(1, for: "com.hnc.Discord")                         // explicitly back at 100%
    model.setMuted(true, for: "com.hnc.Discord.helper.Renderer")
    #expect(AudioSettingsMigration.adopt(legacy: ["com.hnc.Discord.helper.Renderer"], into: "com.hnc.Discord",
                                         store: store) == nil)
    #expect(model.settings(for: "com.hnc.Discord") == AppAudioSettings())
}

@Test func defaultLegacySettingsAreNotAdopted() {
    // The persisted `audio.com.hnc.Discord.helper.Renderer.volume = 1`: nothing to carry over.
    let store = InMemoryStore()
    AudioMixerModel(store: store).setVolume(1, for: "com.hnc.Discord.helper.Renderer")
    #expect(AudioSettingsMigration.adopt(legacy: ["com.hnc.Discord.helper.Renderer"], into: "com.hnc.Discord",
                                         store: store) == nil)
    #expect(store.floats["audio.com.hnc.Discord.volume"] == nil)
}

@Test func pidKeysAreSpentEvenWhenNotAdopted() {
    // A pid is never the same app twice: once seen, a pid key can't be inherited by a later process.
    let store = InMemoryStore()
    let model = AudioMixerModel(store: store)
    model.setVolume(0.7, for: "com.example.app")
    model.setMuted(true, for: "pid.2440")
    AudioSettingsMigration.adopt(legacy: ["pid.2440"], into: "com.example.app", store: store)
    #expect(model.settings(for: "pid.2440") == AppAudioSettings())
    #expect(model.settings(for: "com.example.app") == AppAudioSettings(volume: 0.7))
}

@Test func aPidKeyIsAdoptedWhenItIsTheOnlySetting() {
    let store = InMemoryStore()
    let model = AudioMixerModel(store: store)
    model.setMuted(true, for: "pid.2440")
    #expect(AudioSettingsMigration.adopt(legacy: ["pid.2440"], into: "com.nousresearch.hermes", store: store)
            == "pid.2440")
    #expect(model.settings(for: "com.nousresearch.hermes") == AppAudioSettings(muted: true))
    #expect(model.settings(for: "pid.2440") == AppAudioSettings())
}
