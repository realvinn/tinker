import Testing
@testable import TinkerCore

private let zoom = "us.zoom.xos"
private let spotify = "com.spotify.client"

// MARK: - The list

@Test func callAndProAudioAppsAreSkippedOutOfTheBox() {
    let list = AudioBypassList()
    for key in [zoom, "com.microsoft.teams2", "com.apple.FaceTime", "com.apple.avconferenced",
                "Cisco-Systems.Spark", "com.apple.logic10", "com.apple.garageband10", "com.ableton.live"] {
        #expect(list.contains(key), "\(key)")
    }
    #expect(!list.contains(spotify))
    #expect(list.isDefault)
    #expect(list.keys == AudioBypassList.defaults.map(\.key))
}

@Test func matchingIgnoresCase() {
    let list = AudioBypassList()
    #expect(list.contains("US.ZOOM.XOS"))
    #expect(list.contains("cisco-systems.spark"))
}

@Test func takingADefaultOffIsRememberedAndUndone() {
    var list = AudioBypassList()
    list.set(false, for: zoom)
    #expect(!list.contains(zoom))
    #expect(list.removed == [zoom])
    #expect(list.added.isEmpty)
    #expect(!list.isDefault)
    list.set(true, for: zoom)
    #expect(list.contains(zoom))
    #expect(list.removed.isEmpty)
    #expect(list.added.isEmpty)
    #expect(list.isDefault)
}

@Test func anyOtherAppCanBePutOnAndTakenOff() {
    var list = AudioBypassList()
    list.set(true, for: spotify)
    #expect(list.contains(spotify))
    #expect(list.keys.last == spotify)
    list.set(true, for: spotify)
    #expect(list.added == [spotify])   // once
    list.set(false, for: spotify)
    #expect(!list.contains(spotify))
    #expect(list.isDefault)
}

@Test func aDefaultAddedAgainIsNotDuplicated() {
    var list = AudioBypassList()
    list.set(true, for: "US.ZOOM.XOS")
    #expect(list.keys.count == AudioBypassList.defaults.count)
    #expect(list.added.isEmpty)
}

@Test func anEditedListStillGetsEveryOtherDefault() {
    // Only the user's changes are stored, so a default added in a later version (here: any
    // default the stored lists don't mention) is on their list too.
    let list = AudioBypassList(added: [spotify], removed: [zoom])
    #expect(list.contains("com.microsoft.teams2"))
    #expect(!list.contains(zoom))
    #expect(list.contains(spotify))
}

@Test func defaultEntriesHaveNamesForAppsNotInstalled() {
    #expect(AudioBypassList.defaultName(for: "com.ableton.live") == "Ableton Live")
    #expect(AudioBypassList.defaultName(for: spotify) == nil)
}

@Test func changedKeysAreThoseWhoseStandingMoved() {
    var edited = AudioBypassList()
    edited.set(false, for: zoom)
    edited.set(true, for: spotify)
    #expect(Set(AudioBypassList().changedKeys(from: edited)) == [zoom, spotify])
    #expect(AudioBypassList().changedKeys(from: AudioBypassList()).isEmpty)
}

@Test func storedKeyListsRoundTrip() {
    #expect(StoredKeyList.decode(nil) == [])
    #expect(StoredKeyList.encode([]) == nil)
    #expect(StoredKeyList.encode(["a", "b.c"]) == "a\nb.c")
    #expect(StoredKeyList.decode("a\n\nb.c\n") == ["a", "b.c"])
}

// MARK: - Through the model and the tap policy

@Test func theSkipListPersistsAndReachesTheSettings() {
    let store = InMemoryStore()
    let model = AudioMixerModel(store: store)
    model.setBypassed(false, for: zoom)
    model.setBypassed(true, for: spotify)
    let reloaded = AudioMixerModel(store: store)
    #expect(!reloaded.settings(for: zoom).bypassed)
    #expect(reloaded.settings(for: spotify).bypassed)
    #expect(store.strings["audio.bypass.added"] == spotify)
    #expect(store.strings["audio.bypass.removed"] == zoom)
}

@Test func resettingTheSkipListReportsWhoChanged() {
    let store = InMemoryStore()
    let model = AudioMixerModel(store: store)
    model.setBypassed(false, for: zoom)
    model.setBypassed(true, for: spotify)
    #expect(Set(model.resetBypassList()) == [zoom, spotify])
    #expect(model.bypassList.isDefault)
    #expect(store.strings["audio.bypass.added"] == nil)
    #expect(store.strings["audio.bypass.removed"] == nil)
}

@Test func aSkippedAppIsNeverTappedWhateverIsSaved() {
    let muted = AppAudioSettings(volume: 0.3, muted: true, outputDeviceUID: "JBL", bypassed: true)
    #expect(!muted.needsTap)
    #expect(!AudioTapPolicy.needsTap(muted, target: "JBL", playsTo: "speakers"))
    // Its levels stay saved, for when it is allowed back.
    var allowed = muted
    allowed.bypassed = false
    #expect(allowed.needsTap)
    #expect(AudioTapPolicy.needsTap(allowed, target: "JBL", playsTo: "speakers"))
}

@Test func theDefaultsOfAnAppAreIndependentOfTheSkipList() {
    #expect(AppAudioSettings(bypassed: true).isDefault)
    #expect(!AppAudioSettings(volume: 0.5).isDefault)
    #expect(!AppAudioSettings(outputDeviceUID: "JBL").isDefault)
}

@Test func pinnedAndHiddenPersistAndExcludeEachOther() {
    let store = InMemoryStore()
    let model = AudioMixerModel(store: store)
    model.setPinned(true, for: spotify)
    model.setPinned(true, for: zoom)
    #expect(AudioMixerModel(store: store).pinned == [spotify, zoom])
    model.setHidden(true, for: spotify)
    #expect(model.pinned == [zoom])
    #expect(model.hidden == [spotify])
    model.setPinned(true, for: spotify)
    #expect(model.hidden.isEmpty)
    model.setPinned(false, for: spotify)
    model.setPinned(false, for: zoom)
    #expect(store.strings["audio.mixer.pinned"] == nil)
}
