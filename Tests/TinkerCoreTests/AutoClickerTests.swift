import Testing
@testable import TinkerCore

@Test func clampBelowMin() {
    #expect(AutoClickerSettings.clamp(5) == 10)
    #expect(AutoClickerSettings.clamp(0) == 10)
    #expect(AutoClickerSettings.clamp(-100) == 10)
}

@Test func clampAboveMax() {
    #expect(AutoClickerSettings.clamp(99999) == 60_000)
    #expect(AutoClickerSettings.clamp(1_000_000) == 60_000)
}

@Test func clampInRangeUnchanged() {
    #expect(AutoClickerSettings.clamp(1000) == 1000)
    #expect(AutoClickerSettings.clamp(250) == 250)
}

@Test func clampBoundaries() {
    #expect(AutoClickerSettings.clamp(10) == 10)
    #expect(AutoClickerSettings.clamp(60_000) == 60_000)
}

@Test func initClampsInterval() {
    #expect(AutoClickerSettings(intervalMs: 5).intervalMs == 10)
    #expect(AutoClickerSettings(intervalMs: 99999).intervalMs == 60_000)
    #expect(AutoClickerSettings(intervalMs: 250).intervalMs == 250)
}

@Test func intervalConversion() {
    #expect(AutoClickerSettings(intervalMs: 1000).interval == 1.0)
    #expect(AutoClickerSettings(intervalMs: 250).interval == 0.25)
    #expect(AutoClickerSettings(intervalMs: 10).interval == 0.01)
}

@Test func settingsDefaults() {
    let s = AutoClickerSettings()
    #expect(s.intervalMs == 1000)
    #expect(s.button == .left)
}

@Test func settingsEquatable() {
    #expect(AutoClickerSettings(intervalMs: 500, button: .right)
        == AutoClickerSettings(intervalMs: 500, button: .right))
    #expect(AutoClickerSettings(intervalMs: 500, button: .left)
        != AutoClickerSettings(intervalMs: 500, button: .right))
}

@Test func storeRoundTrip() {
    let store = InMemoryStore()
    let s = AutoClickerSettingsStore(store: store)
    let settings = AutoClickerSettings(intervalMs: 350, button: .right)
    s.save(settings)
    #expect(s.load() == settings)
}

@Test func storeRoundTripLeftButton() {
    let store = InMemoryStore()
    let s = AutoClickerSettingsStore(store: store)
    let settings = AutoClickerSettings(intervalMs: 60_000, button: .left)
    s.save(settings)
    #expect(s.load() == settings)
}

@Test func storeDefaultsOnEmptyStore() {
    let s = AutoClickerSettingsStore(store: InMemoryStore())
    let loaded = s.load()
    #expect(loaded.intervalMs == 1000)
    #expect(loaded.button == .left)
}

@Test func storeClampsPersistedInterval() {
    // A previously-persisted out-of-range value is clamped on load (via the initializer).
    let store = InMemoryStore()
    store.setFloat(5, forKey: "auto-clicker.intervalMs")
    let loaded = AutoClickerSettingsStore(store: store).load()
    #expect(loaded.intervalMs == 10)
}
