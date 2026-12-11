import Foundation
import Testing
@testable import TinkerCore

// Synthetic monitors only: made-up vendor and product numbers and serials.

private func edid(vendor: UInt16 = 0x1234, product: UInt16 = 0x4321, serial: UInt32 = 0,
                  name: String? = nil, serialText: String? = nil) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 128)
    bytes.replaceSubrange(0..<8, with: [0, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0])
    bytes[8] = UInt8(vendor >> 8); bytes[9] = UInt8(vendor & 0xFF)
    bytes[10] = UInt8(product & 0xFF); bytes[11] = UInt8(product >> 8)
    for i in 0..<4 { bytes[12 + i] = UInt8((serial >> (8 * UInt32(i))) & 0xFF) }
    func descriptor(at start: Int, tag: UInt8, text: String) {
        bytes.replaceSubrange(start..<start + 5, with: [0, 0, 0, tag, 0])
        var payload = Array(text.utf8) + [0x0A]
        while payload.count < 13 { payload.append(0x20) }
        bytes.replaceSubrange(start + 5..<start + 18, with: payload.prefix(13))
    }
    if let name { descriptor(at: 72, tag: 0xFC, text: name) }
    if let serialText { descriptor(at: 90, tag: 0xFF, text: serialText) }
    return bytes
}

private func display(_ id: UInt32, vendor: UInt16 = 0x1234, product: UInt16 = 0x4321, serial: UInt32 = 100,
                     builtIn: Bool = false, pipe: String? = nil) -> DisplayFacts {
    DisplayFacts(id: id, name: "Display \(id)", isBuiltIn: builtIn, vendor: vendor, product: product, serial: serial,
                 registryPath: pipe.map { "IOService:/AppleARMPE/arm-io@10F00000/AppleT810xIO/\($0)@70000000/AppleCLCD2" })
}

private func service(_ index: Int, pipe: String, external: Bool = true, edid: EDIDIdentity? = nil) -> AVServiceFacts {
    AVServiceFacts(index: index, endpointName: "\(pipe):dcpav-service-epic:0", isExternal: external, edid: edid)
}

private let acme = EDIDIdentity(vendor: 0x1234, product: 0x4321, serial: 100)

// MARK: EDID

@Test func edidParsesVendorProductSerialAndNames() {
    let parsed = EDIDIdentity.parse(edid(vendor: 0x05E3, product: 0x2490, serial: 48647, name: "TEST-24", serialText: "ABC123"))
    #expect(parsed?.vendor == 0x05E3)
    #expect(parsed?.product == 0x2490)
    #expect(parsed?.serial == 48647)
    #expect(parsed?.name == "TEST-24")
    #expect(parsed?.serialText == "ABC123")
}

@Test func edidWithoutDescriptorsHasNoNames() {
    let parsed = EDIDIdentity.parse(edid())
    #expect(parsed?.name == nil)
    #expect(parsed?.serialText == nil)
}

@Test func edidRefusesABadHeaderOrAShortBlock() {
    var bad = edid()
    bad[1] = 0
    #expect(EDIDIdentity.parse(bad) == nil)
    #expect(EDIDIdentity.parse(Array(edid().prefix(100))) == nil)
    #expect(EDIDIdentity.parse([]) == nil)
}

// MARK: Pipe names

@Test func pipeNameComesFromTheFramebufferPath() {
    #expect(DisplayMatcher.pipeName(inRegistryPath: "IOService:/AppleARMPE/arm-io@10F00000/AppleT810xIO/dispext0@70000000/AppleCLCD2") == "dispext0")
    #expect(DisplayMatcher.pipeName(inRegistryPath: "IOService:/AppleARMPE/arm-io@10F00000/AppleT810xIO/disp0@30000000/AppleCLCD2") == "disp0")
    #expect(DisplayMatcher.pipeName(inRegistryPath: "IOService:/AppleARMPE/arm-io@10F00000/AppleT811xIO/dispext12@70000000/AppleCLCD2") == "dispext12")
}

@Test func pipeNameIgnoresNodesThatMerelyStartWithDisp() {
    #expect(DisplayMatcher.pipeName(inRegistryPath: "IOService:/AppleARMPE/arm-io@10F00000/dispdfr@28200000/AppleCLCD2") == nil)
    #expect(DisplayMatcher.pipeName(inRegistryPath: "IOService:/AppleARMPE/arm-io/dispext@1/AppleCLCD2") == nil)
    #expect(DisplayMatcher.pipeName(inRegistryPath: "IOService:/IOUSBHostDevice/DisplayLink/IOFramebuffer") == nil)
    #expect(DisplayMatcher.pipeName(inRegistryPath: "") == nil)
}

@Test func endpointPipeIsTheNamePartBeforeTheColon() {
    #expect(DisplayMatcher.pipeName(ofEndpoint: "dispext0:dcpav-service-epic:0") == "dispext0")
    #expect(DisplayMatcher.pipeName(ofEndpoint: "dispext2") == "dispext2")
}

// MARK: Matching

@Test func anExternalMonitorTakesTheServiceUnderItsPipe() {
    let out = DisplayMatcher.match(
        displays: [display(1, serial: 5, builtIn: true, pipe: "disp0"), display(2, pipe: "dispext0")],
        services: [service(0, pipe: "disp0", external: false), service(1, pipe: "dispext0", edid: acme)])
    #expect(out[1] == .builtIn)
    #expect(out[2] == .service(1))
}

@Test func twoIdenticalMonitorsAreToldApartByTheirPipes() {
    // Same vendor, product, serial and EDID: only the registry path can say which is which, and
    // the services are listed in the opposite order to the displays on purpose.
    let out = DisplayMatcher.match(
        displays: [display(10, pipe: "dispext0"), display(11, pipe: "dispext1")],
        services: [service(0, pipe: "dispext1", edid: acme), service(1, pipe: "dispext0", edid: acme)])
    #expect(out[10] == .service(1))
    #expect(out[11] == .service(0))
}

@Test func identicalMonitorsWithNoRegistryPathAreAmbiguousNotGuessed() {
    let out = DisplayMatcher.match(
        displays: [display(10), display(11)],
        services: [service(0, pipe: "dispext0", edid: acme), service(1, pipe: "dispext1", edid: acme)])
    #expect(out[10] == .ambiguous)
    #expect(out[11] == .ambiguous)
}

@Test func withoutAPathTheEDIDPicksTheRightMonitorOfTwoDifferentOnes() {
    let other = EDIDIdentity(vendor: 0x1234, product: 0x9999, serial: 1)
    let out = DisplayMatcher.match(
        displays: [display(10), display(11, product: 0x9999, serial: 1)],
        services: [service(0, pipe: "dispext0", edid: other), service(1, pipe: "dispext1", edid: acme)])
    #expect(out[10] == .service(1))
    #expect(out[11] == .service(0))
}

@Test func withoutAPathTwoMonitorsOfTheSameModelAreToldApartBySerial() {
    let a = EDIDIdentity(vendor: 0x1234, product: 0x4321, serial: 111)
    let b = EDIDIdentity(vendor: 0x1234, product: 0x4321, serial: 222)
    let out = DisplayMatcher.match(
        displays: [display(10, serial: 222), display(11, serial: 111)],
        services: [service(0, pipe: "dispext0", edid: a), service(1, pipe: "dispext1", edid: b)])
    #expect(out[10] == .service(1))
    #expect(out[11] == .service(0))
}

@Test func aSerialThatEndsAnAlphanumericSerialCounts() {
    // macOS reports 48647 for a text serial that ends in those digits and a zero numeric one.
    let a = EDIDIdentity(vendor: 0x1234, product: 0x4321, serial: 0, serialText: "QVIN9HA048647")
    let b = EDIDIdentity(vendor: 0x1234, product: 0x4321, serial: 0, serialText: "QVIN9HA000002")
    let out = DisplayMatcher.match(
        displays: [display(10, serial: 48647)],
        services: [service(0, pipe: "dispext0", edid: b), service(1, pipe: "dispext1", edid: a)])
    #expect(out[10] == .service(1))
}

@Test func aMonitorBehindAHubThatPassesNoServiceHasNoService() {
    // A framebuffer path that names no DCP pipe (DisplayLink) and no service to fall back to.
    let displayLink = DisplayFacts(id: 20, name: "USB monitor", isBuiltIn: false, vendor: 0x1234, product: 0x4321,
                                   serial: 1, registryPath: "IOService:/IOUSBHostDevice/DisplayLink/IOFramebuffer")
    let out = DisplayMatcher.match(displays: [displayLink], services: [])
    #expect(out[20] == .noService)
}

@Test func aPathWhosePipeHasNoServiceIsNoServiceEvenWhenAnotherServiceFits() {
    // dispext1's framebuffer has no service; the lone service belongs to dispext0's monitor.
    let out = DisplayMatcher.match(
        displays: [display(10, pipe: "dispext0"), display(11, pipe: "dispext1")],
        services: [service(0, pipe: "dispext0", edid: acme)])
    #expect(out[10] == .service(0))
    #expect(out[11] == .noService)
}

@Test func aServiceWhoseEDIDNamesAnotherMonitorIsRefused() {
    let stranger = EDIDIdentity(vendor: 0x0001, product: 0x0002, serial: 3)
    let out = DisplayMatcher.match(displays: [display(10, pipe: "dispext0")],
                                   services: [service(0, pipe: "dispext0", edid: stranger)])
    #expect(out[10] == .noService)
}

@Test func aServiceWithNoReadableEDIDIsTrustedByItsPipe() {
    let out = DisplayMatcher.match(displays: [display(10, pipe: "dispext0")],
                                   services: [service(0, pipe: "dispext0", edid: nil)])
    #expect(out[10] == .service(0))
}

@Test func theBuiltInPanelsEmbeddedServiceIsNeverGivenToAnExternalMonitor() {
    let out = DisplayMatcher.match(displays: [display(10)],
                                   services: [service(0, pipe: "disp0", external: false, edid: acme)])
    #expect(out[10] == .noService)
}

@Test func oneServiceIsNeverGivenToTwoDisplays() {
    let out = DisplayMatcher.match(
        displays: [display(10, pipe: "dispext0"), display(11)],
        services: [service(0, pipe: "dispext0", edid: acme)])
    #expect(out[10] == .service(0))
    #expect(out[11] == .noService)   // the fallback finds the only fitting service already taken
}

@Test func noServicesAtAllMeansNoDDCForEveryExternalDisplay() {
    let out = DisplayMatcher.match(displays: [display(1, builtIn: true, pipe: "disp0"), display(2), display(3, pipe: "dispext0")],
                                   services: [])
    #expect(out[1] == .builtIn)
    #expect(out[2] == .noService)
    #expect(out[3] == .noService)
}

@Test func twoServicesUnderOnePipeAreChosenByEDID() {
    // A daisy chain: both monitors report the same pipe, only the EDID tells them apart.
    let a = EDIDIdentity(vendor: 0x1234, product: 0x4321, serial: 100)
    let b = EDIDIdentity(vendor: 0x1234, product: 0x7777, serial: 5)
    let out = DisplayMatcher.match(
        displays: [display(10, product: 0x7777, serial: 5, pipe: "dispext0")],
        services: [service(0, pipe: "dispext0", edid: a), service(1, pipe: "dispext0", edid: b)])
    #expect(out[10] == .service(1))
}

// MARK: Identity

@Test func identityKeysAreStableAcrossDisplayIDs() {
    let first = DisplayIdentity.keys(for: [display(7, vendor: 0x05E3, product: 0x2490, serial: 48647, pipe: "dispext0")])
    let later = DisplayIdentity.keys(for: [display(42, vendor: 0x05E3, product: 0x2490, serial: 48647, pipe: "dispext0")])
    #expect(first[7] == "05e3-2490-48647")
    #expect(later[42] == first[7])
}

@Test func identicalMonitorsGetDistinctKeysInPathOrder() {
    let keys = DisplayIdentity.keys(for: [display(11, pipe: "dispext1"), display(10, pipe: "dispext0")])
    #expect(keys[10] == "1234-4321-100")
    #expect(keys[11] == "1234-4321-100#2")
}

@Test func differentMonitorsKeepPlainKeys() {
    let keys = DisplayIdentity.keys(for: [display(1, serial: 1), display(2, serial: 2)])
    #expect(keys[1] != keys[2])
    #expect(!(keys[1]?.contains("#") ?? true))
}
