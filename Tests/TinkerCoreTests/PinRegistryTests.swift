import Testing
@testable import TinkerCore

@Test func addAndQuery() {
    let r = PinRegistry()
    r.add(Pin(windowID: 7, title: "T", appName: "A"))
    #expect(r.isPinned(windowID: 7))
    #expect(r.pin(forWindow: 7)?.appName == "A")
    #expect(r.pins.count == 1)
}

@Test func addSameWindowReplaces() {
    let r = PinRegistry()
    r.add(Pin(windowID: 7, title: "T1", appName: "A"))
    r.add(Pin(windowID: 7, title: "T2", appName: "A"))
    #expect(r.pins.count == 1)
    #expect(r.pin(forWindow: 7)?.title == "T2")
}

@Test func removePin() {
    let r = PinRegistry()
    r.add(Pin(windowID: 7, title: "T", appName: "A"))
    r.remove(windowID: 7)
    #expect(!r.isPinned(windowID: 7))
    #expect(r.pins.isEmpty)
}

// MARK: - Pin.label (the mirror panel's hover overlay, and the status menu's "Unpin …" item)

@Test func pinLabelJoinsAppAndTitle() {
    #expect(Pin(windowID: 1, title: "GitHub", appName: "Safari").label == "Safari — GitHub")
}

@Test func pinLabelFallsBackToWhicheverIsSet() {
    #expect(Pin(windowID: 1, title: "GitHub", appName: "").label == "GitHub")
    #expect(Pin(windowID: 1, title: "", appName: "Safari").label == "Safari")
    #expect(Pin(windowID: 1, title: "", appName: "").label == "")
}
