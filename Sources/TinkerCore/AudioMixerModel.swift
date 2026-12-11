import Foundation

/// Per-app audio settings store, keyed by settings key (the owning app's bundle ID) and persisted
/// via `KeyValueStore`. Unknown apps return default settings.
///
/// Besides each app's levels and route it keeps three lists, one key per line
/// (`StoredKeyList`): the mixer's pinned apps (`audio.mixer.pinned`), its hidden ones
/// (`audio.mixer.hidden`), and the user's changes to the skip list (`audio.bypass.added`,
/// `audio.bypass.removed`; see `AudioBypassList`). Reads go to the store every time, so the
/// engine's queue and main see one truth.
public final class AudioMixerModel {
    private let store: KeyValueStore
    public init(store: KeyValueStore) { self.store = store }

    private func vKey(_ b: String) -> String { "audio.\(b).volume" }
    private func mKey(_ b: String) -> String { "audio.\(b).muted" }
    private func dKey(_ b: String) -> String { "audio.\(b).outputDeviceUID" }
    private func gKey(_ uid: String) -> String { "audio.device.\(uid).gain" }

    static let pinnedKey = "audio.mixer.pinned"
    static let hiddenKey = "audio.mixer.hidden"
    static let bypassAddedKey = "audio.bypass.added"
    static let bypassRemovedKey = "audio.bypass.removed"

    public func settings(for bundleID: String) -> AppAudioSettings {
        AppAudioSettings(
            volume: store.float(forKey: vKey(bundleID)) ?? 1,
            muted: store.bool(forKey: mKey(bundleID)) ?? false,
            outputDeviceUID: store.string(forKey: dKey(bundleID)),
            bypassed: bypassList.contains(bundleID)
        )
    }

    public func setVolume(_ v: Float, for bundleID: String) { store.setFloat(v, forKey: vKey(bundleID)) }
    public func setMuted(_ m: Bool, for bundleID: String) { store.setBool(m, forKey: mKey(bundleID)) }
    public func setOutputDevice(_ uid: String?, for bundleID: String) { store.setString(uid, forKey: dKey(bundleID)) }

    /// Software gain for an output device that Core Audio won't let us set directly.
    /// Devices with a real volume control are owned by the OS and never stored here.
    public func deviceGain(for uid: String) -> Float { store.float(forKey: gKey(uid)) ?? 1 }
    public func setDeviceGain(_ g: Float, for uid: String) { store.setFloat(g, forKey: gKey(uid)) }

    // MARK: Pinned and hidden

    /// Apps the mixer always lists, playing, running or not.
    public var pinned: Set<String> { Set(StoredKeyList.decode(store.string(forKey: Self.pinnedKey))) }
    /// Apps the mixer leaves out unless asked to show them.
    public var hidden: Set<String> { Set(StoredKeyList.decode(store.string(forKey: Self.hiddenKey))) }

    /// Pinning shows the app always, so it also unhides it.
    public func setPinned(_ on: Bool, for key: String) {
        update(Self.pinnedKey, key, on)
        if on { update(Self.hiddenKey, key, false) }
    }

    /// Hiding keeps the app out of the mixer, so it also unpins it.
    public func setHidden(_ on: Bool, for key: String) {
        update(Self.hiddenKey, key, on)
        if on { update(Self.pinnedKey, key, false) }
    }

    // MARK: Skip list

    public var bypassList: AudioBypassList {
        AudioBypassList(added: StoredKeyList.decode(store.string(forKey: Self.bypassAddedKey)),
                        removed: StoredKeyList.decode(store.string(forKey: Self.bypassRemovedKey)))
    }

    public func setBypassed(_ on: Bool, for key: String) {
        var list = bypassList
        list.set(on, for: key)
        save(list)
    }

    /// Back to the built-in list. Returns the keys whose standing changed, for the engine.
    @discardableResult
    public func resetBypassList() -> [String] {
        let before = bypassList
        save(AudioBypassList())
        return AudioBypassList().changedKeys(from: before)
    }

    private func save(_ list: AudioBypassList) {
        store.setString(StoredKeyList.encode(list.added), forKey: Self.bypassAddedKey)
        store.setString(StoredKeyList.encode(list.removed), forKey: Self.bypassRemovedKey)
    }

    /// Adds or removes `key` in the stored list at `listKey`, keeping the order the rest were
    /// added in.
    private func update(_ listKey: String, _ key: String, _ on: Bool) {
        var keys = StoredKeyList.decode(store.string(forKey: listKey))
        let had = keys.contains(key)
        guard had != on else { return }
        if on { keys.append(key) } else { keys.removeAll { $0 == key } }
        store.setString(StoredKeyList.encode(keys), forKey: listKey)
    }
}

extension AudioBypassList {
    /// Keys on one list and not the other: whose settings the engine has to re-read.
    public func changedKeys(from other: AudioBypassList) -> [String] {
        let mine = keys, theirs = other.keys
        return mine.filter { !other.contains($0) } + theirs.filter { !contains($0) }
    }
}
