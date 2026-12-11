import Testing
@testable import TinkerCore

private func makeEngine() -> (AlwaysOnTopEngine, FakeTargeter, FakePinController) {
    let t = FakeTargeter(); let c = FakePinController()
    return (AlwaysOnTopEngine(targeter: t, controller: c, registry: PinRegistry()), t, c)
}

@Test func pinsFocusedWindow() {
    let (e, t, c) = makeEngine(); t.next = .stub(5)
    #expect(e.toggleFocused() == .pinned(Pin(windowID: 5, title: "t5", appName: "App")))
    #expect(c.pinned == [5])
    #expect(e.activePins.count == 1)
}

@Test func secondToggleUnpins() {
    let (e, t, c) = makeEngine(); t.next = .stub(5)
    _ = e.toggleFocused()
    #expect(e.toggleFocused() == .unpinned(5))
    #expect(c.unpinned == [5])
    #expect(e.activePins.isEmpty)
}

@Test func noTargetWhenNothingFocused() {
    let (e, t, _) = makeEngine(); t.next = nil
    #expect(e.toggleFocused() == .noTarget)
}

@Test func failedPinLeavesRegistryEmpty() {
    let (e, t, c) = makeEngine(); t.next = .stub(5); c.shouldThrow = true
    #expect(e.toggleFocused() == .failed)
    #expect(e.activePins.isEmpty)
}

@Test func unpinByWindowID() {
    let (e, t, c) = makeEngine(); t.next = .stub(5)
    _ = e.toggleFocused()
    e.unpin(windowID: 5)
    #expect(c.unpinned == [5])
    #expect(e.activePins.isEmpty)
    e.unpin(windowID: 999) // no-op, not pinned
    #expect(c.unpinned == [5])
}
