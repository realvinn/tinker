import Testing
@testable import TinkerCore

@Test func routingEmptyInput() {
    #expect(AudioRouting.sliderDeviceUIDs(routes: [], defaultUID: "built-in", available: ["built-in"]) == [])
}

@Test func routingAllNilRoutes() {
    #expect(AudioRouting.sliderDeviceUIDs(routes: [nil, nil, nil],
                                          defaultUID: "built-in",
                                          available: ["built-in", "airpods"]) == [])
}

@Test func routingDedupesKeepingFirstSeenOrder() {
    let r = AudioRouting.sliderDeviceUIDs(routes: ["airpods", "hdmi", "airpods", "hdmi", "airpods"],
                                          defaultUID: "built-in",
                                          available: ["built-in", "airpods", "hdmi"])
    #expect(r == ["airpods", "hdmi"])
}

@Test func routingExcludesDefault() {
    let r = AudioRouting.sliderDeviceUIDs(routes: ["built-in", "airpods"],
                                          defaultUID: "built-in",
                                          available: ["built-in", "airpods"])
    #expect(r == ["airpods"])
}

@Test func routingNilDefaultExcludesNothing() {
    let r = AudioRouting.sliderDeviceUIDs(routes: ["built-in", "airpods"],
                                          defaultUID: nil,
                                          available: ["built-in", "airpods"])
    #expect(r == ["built-in", "airpods"])
}

@Test func routingExcludesDisconnectedDevice() {
    // AirPods routed but no longer in caOutputDevices().
    let r = AudioRouting.sliderDeviceUIDs(routes: ["airpods", "hdmi"],
                                          defaultUID: "built-in",
                                          available: ["built-in", "hdmi"])
    #expect(r == ["hdmi"])
}

@Test func routingEmptyAvailableYieldsNothing() {
    #expect(AudioRouting.sliderDeviceUIDs(routes: ["airpods"], defaultUID: nil, available: []) == [])
}

@Test func routingEveryRouteIsDefault() {
    let r = AudioRouting.sliderDeviceUIDs(routes: ["built-in", "built-in", "built-in"],
                                          defaultUID: "built-in",
                                          available: ["built-in"])
    #expect(r == [])
}

@Test func routingPreservesOrderAcrossMixedEntries() {
    let r = AudioRouting.sliderDeviceUIDs(routes: [nil, "hdmi", "built-in", "airpods", nil, "gone", "hdmi", "dac"],
                                          defaultUID: "built-in",
                                          available: ["built-in", "hdmi", "airpods", "dac"])
    #expect(r == ["hdmi", "airpods", "dac"])
}

@Test func softwareGainAppliesToARoutedDeviceWithNoHardwareControl() {
    #expect(AudioRouting.carriesSoftwareGain(uid: "hdmi", defaultUID: "built-in",
                                             connected: ["built-in", "hdmi"],
                                             hasHardwareVolume: false))
}

@Test func softwareGainDropsWhenTheDeviceIsUnplugged() {
    // Its row is gone (§3 condition 3), so there is no slider left to undo a gain.
    #expect(!AudioRouting.carriesSoftwareGain(uid: "hdmi", defaultUID: "built-in",
                                              connected: ["built-in"],
                                              hasHardwareVolume: false))
}

@Test func softwareGainDropsWhenTheDeviceBecomesTheSystemDefault() {
    #expect(!AudioRouting.carriesSoftwareGain(uid: "hdmi", defaultUID: "hdmi",
                                              connected: ["hdmi"],
                                              hasHardwareVolume: false))
}

@Test func softwareGainDropsWhenTheDeviceHasARealVolumeControl() {
    // The OS owns that level; folding in a second attenuation would double it.
    #expect(!AudioRouting.carriesSoftwareGain(uid: "airpods", defaultUID: "built-in",
                                              connected: ["built-in", "airpods"],
                                              hasHardwareVolume: true))
}

@Test func softwareGainAgreesWithTheSliderRule() {
    // Whatever earns a software row carries a gain, and nothing else does.
    let routes: [String?] = [nil, "hdmi", "airpods", "built-in", "gone"]
    let connected = ["built-in", "hdmi", "airpods"]
    let rows = AudioRouting.sliderDeviceUIDs(routes: routes, defaultUID: "built-in", available: connected)
    for uid in ["hdmi", "airpods", "built-in", "gone"] {
        let carries = AudioRouting.carriesSoftwareGain(uid: uid, defaultUID: "built-in",
                                                       connected: connected, hasHardwareVolume: false)
        #expect(carries == rows.contains(uid))
    }
}

@Test func routingDuplicatedAndUnavailableUIDStaysOut() {
    let r = AudioRouting.sliderDeviceUIDs(routes: ["gone", "airpods", "gone"],
                                          defaultUID: "built-in",
                                          available: ["built-in", "airpods"])
    #expect(r == ["airpods"])
}

@Test func onlyTinkersOwnTapAggregatesAreTapAggregates() {
    #expect(AudioRouting.isTapAggregate(uid: "tinker.tap.6F1C2A4E-0000-4000-8000-000000000000"))
    #expect(!AudioRouting.isTapAggregate(uid: "BuiltInSpeakerDevice"))
    #expect(!AudioRouting.isTapAggregate(uid: "tinker.tapped"))   // the dot is part of the prefix
    #expect(!AudioRouting.isTapAggregate(uid: "dev.tinker.touchbar.viz.123.ABC"))
}

@Test func disconnectedRouteGetsAPickerEntryNamedAfterTheDevice() {
    #expect(AudioRouting.disconnectedRouteLabel(saved: "jbl", connected: ["built-in"], knownName: "JBL Z BOX")
            == "JBL Z BOX (disconnected)")
    // Never seen since launch (it was already off): still an entry, so the picker isn't blank.
    #expect(AudioRouting.disconnectedRouteLabel(saved: "jbl", connected: ["built-in"], knownName: nil)
            == "Saved device (disconnected)")
}

@Test func connectedOrMissingRoutesNeedNoExtraPickerEntry() {
    #expect(AudioRouting.disconnectedRouteLabel(saved: nil, connected: ["built-in"], knownName: nil) == nil)
    #expect(AudioRouting.disconnectedRouteLabel(saved: "jbl", connected: ["built-in", "jbl"], knownName: "JBL Z BOX") == nil)
}
