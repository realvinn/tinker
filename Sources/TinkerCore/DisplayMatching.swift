import Foundation

// Which monitor is which: the rules that pair a `CGDirectDisplayID` with the IOAVService DDC goes
// through, and that give each monitor a name its cached values keep across reconnects. Pure, so
// two identical monitors, a hub that passes no DDC and a registry that changed shape are all
// tests. The app layer gathers the facts (`DisplayRegistry`, `IOAVServices`).

/// What an EDID block says about a monitor.
public struct EDIDIdentity: Hashable, Sendable {
    /// The three-letter PNP manufacturer id packed as in the EDID, "AOC" being 0x05E3.
    public let vendor: UInt16
    public let product: UInt16
    /// Bytes 12-15, little endian. Many monitors leave it 0 and put their serial in a text
    /// descriptor instead (`serialText`).
    public let serial: UInt32
    public let name: String?
    public let serialText: String?

    public init(vendor: UInt16, product: UInt16, serial: UInt32, name: String? = nil, serialText: String? = nil) {
        self.vendor = vendor; self.product = product; self.serial = serial
        self.name = name; self.serialText = serialText
    }

    /// Reads the base block. Nil unless it is at least 128 bytes with the fixed header.
    public static func parse(_ edid: [UInt8]) -> EDIDIdentity? {
        guard edid.count >= 128, Array(edid[0..<8]) == [0, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0] else { return nil }
        let vendor = UInt16(edid[8]) << 8 | UInt16(edid[9])
        let product = UInt16(edid[10]) | UInt16(edid[11]) << 8
        let serial = UInt32(edid[12]) | UInt32(edid[13]) << 8 | UInt32(edid[14]) << 16 | UInt32(edid[15]) << 24
        var name: String?
        var text: String?
        // Four 18-byte descriptors at 54, 72, 90 and 108. A display descriptor starts 00 00 00 <tag> 00.
        for start in stride(from: 54, through: 108, by: 18) {
            guard edid[start] == 0, edid[start + 1] == 0, edid[start + 2] == 0, edid[start + 4] == 0 else { continue }
            let tag = edid[start + 3]
            guard tag == 0xFC || tag == 0xFF else { continue }
            let raw = edid[(start + 5) ..< (start + 18)].prefix { $0 != 0x0A }
            let string = String(decoding: raw, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            if string.isEmpty { continue }
            if tag == 0xFC { name = string } else { text = string }
        }
        return EDIDIdentity(vendor: vendor, product: product, serial: serial, name: name, serialText: text)
    }
}

/// One external or built-in display as macOS lists it.
public struct DisplayFacts: Equatable, Sendable {
    public let id: UInt32
    public let name: String
    public let isBuiltIn: Bool
    public let vendor: UInt16
    public let product: UInt16
    /// `CGDisplaySerialNumber`, which macOS may derive from the text serial when the numeric
    /// one is zero.
    public let serial: UInt32
    /// The IORegistry path of the display's framebuffer (CoreDisplay's `IODisplayLocation`), when
    /// known: `IOService:/AppleARMPE/arm-io@10F00000/AppleT810xIO/dispext0@70000000/AppleCLCD2`.
    public let registryPath: String?

    public init(id: UInt32, name: String, isBuiltIn: Bool, vendor: UInt16, product: UInt16, serial: UInt32,
                registryPath: String? = nil) {
        self.id = id; self.name = name; self.isBuiltIn = isBuiltIn
        self.vendor = vendor; self.product = product; self.serial = serial; self.registryPath = registryPath
    }
}

/// One IOAVService (a `DCPAVServiceProxy` in the registry) that could carry DDC.
public struct AVServiceFacts: Equatable, Sendable {
    /// Where the caller keeps the handle: the index into its own list.
    public let index: Int
    /// The registry name of the endpoint the service hangs under, `dispext0:dcpav-service-epic:0`.
    /// Its first part names the display pipe, the same `dispext0` as in a framebuffer's path.
    public let endpointName: String
    /// "External" for a service behind a connector; "Embedded" is the built-in panel.
    public let isExternal: Bool
    public let edid: EDIDIdentity?

    public init(index: Int, endpointName: String, isExternal: Bool, edid: EDIDIdentity?) {
        self.index = index; self.endpointName = endpointName; self.isExternal = isExternal; self.edid = edid
    }
}

public enum DisplayMatchOutcome: Equatable, Sendable {
    /// DDC goes through the service at this index.
    case service(Int)
    /// The built-in panel: DisplayServices drives it, not DDC.
    case builtIn
    /// Nothing carries DDC for this display: a DisplayLink or USB adapter, AirPlay, a virtual
    /// display, a dock that does not pass the AUX channel, or an Intel Mac.
    case noService
    /// Two services fit equally (identical monitors on a Mac that gave no registry path): it
    /// would be a coin toss which one a slider moves, so neither gets one.
    case ambiguous
}

public enum DisplayMatcher {
    /// The display pipe a framebuffer path goes through: `dispext0` from
    /// `.../dispext0@70000000/AppleCLCD2`, `disp0` for the built-in panel. Nil for a path with no
    /// such component (a DisplayLink screen, a virtual display).
    public static func pipeName(inRegistryPath path: String) -> String? {
        for component in path.split(separator: "/").reversed() {
            let name = component.split(separator: "@", maxSplits: 1).first.map(String.init) ?? String(component)
            if name.hasPrefix("disp"), name.dropFirst(4).drop(while: { $0.isLetter }).allSatisfy(\.isNumber),
               name.last?.isNumber == true {
                return name
            }
        }
        return nil
    }

    /// `dispext0` from `dispext0:dcpav-service-epic:0`.
    public static func pipeName(ofEndpoint endpoint: String) -> String {
        endpoint.split(separator: ":", maxSplits: 1).first.map(String.init) ?? endpoint
    }

    /// Pairs each display with at most one service, never one service with two displays.
    ///
    /// 1. A display whose framebuffer path names a pipe takes the external service under the same
    ///    pipe. If there is none, the answer is `.noService` for good (every display the DCP drives
    ///    has one; a screen with no service is not on this path). A service whose EDID names another
    ///    vendor or product than the display is refused: the registry naming must be wrong.
    /// 2. A display with no path falls back to the EDID: external services that match its vendor
    ///    and product (a service with no readable EDID matches anything), then, among several, those
    ///    whose serial agrees. Exactly one left is the answer; more than one is `.ambiguous`.
    ///
    /// Paths are settled first, so a fallback never takes a service a path owns.
    public static func match(displays: [DisplayFacts], services: [AVServiceFacts]) -> [UInt32: DisplayMatchOutcome] {
        var result: [UInt32: DisplayMatchOutcome] = [:]
        var claimed = Set<Int>()
        let external = services.filter(\.isExternal)

        for display in displays where display.isBuiltIn { result[display.id] = .builtIn }

        for display in displays where !display.isBuiltIn {
            guard let path = display.registryPath, let pipe = pipeName(inRegistryPath: path) else { continue }
            let owners = external.filter { pipeName(ofEndpoint: $0.endpointName) == pipe && !claimed.contains($0.index) }
            if let only = owners.first, owners.count == 1, edidAgrees(only.edid, with: display) {
                result[display.id] = .service(only.index)
                claimed.insert(only.index)
            } else if owners.count > 1 {
                // Several services under one pipe (a hub with two monitors on a daisy chain):
                // let the EDID choose, as the fallback does.
                result[display.id] = chooseByEDID(display, among: owners, claimed: &claimed)
            } else {
                result[display.id] = .noService
            }
        }

        for display in displays where !display.isBuiltIn && result[display.id] == nil {
            let free = external.filter { !claimed.contains($0.index) }
            result[display.id] = chooseByEDID(display, among: free, claimed: &claimed)
        }
        return result
    }

    private static func edidAgrees(_ edid: EDIDIdentity?, with display: DisplayFacts) -> Bool {
        guard let edid else { return true }
        return edid.vendor == display.vendor && edid.product == display.product
    }

    private static func chooseByEDID(_ display: DisplayFacts, among services: [AVServiceFacts],
                                     claimed: inout Set<Int>) -> DisplayMatchOutcome {
        var fits = services.filter { edidAgrees($0.edid, with: display) }
        if fits.count > 1 {
            let bySerial = fits.filter { serialAgrees($0.edid, with: display) }
            if !bySerial.isEmpty { fits = bySerial }
        }
        guard !fits.isEmpty else { return .noService }
        guard fits.count == 1 else { return .ambiguous }
        claimed.insert(fits[0].index)
        return .service(fits[0].index)
    }

    /// Whether an EDID's serial is the display's: the numeric serial, or the number a text serial
    /// ends in (macOS reports 48647 for "QVIN9HA048647").
    static func serialAgrees(_ edid: EDIDIdentity?, with display: DisplayFacts) -> Bool {
        guard let edid, display.serial != 0 else { return false }
        if edid.serial == display.serial { return true }
        guard let text = edid.serialText else { return false }
        let digits = String(text.reversed().prefix { $0.isNumber }.reversed())
        return UInt32(digits) == display.serial
    }
}

/// The name a monitor's remembered values live under.
public enum DisplayIdentity {
    /// A key per display that survives unplugging and a new `CGDirectDisplayID`: vendor, product
    /// and serial. Two displays that share all three (identical monitors with no serial) are told
    /// apart by their position in the registry path order, `#2` and on for the later ones, so each
    /// keeps its own values for as long as they stay on the same ports.
    public static func keys(for displays: [DisplayFacts]) -> [UInt32: String] {
        var seen: [String: Int] = [:]
        var result: [UInt32: String] = [:]
        let ordered = displays.sorted { ($0.registryPath ?? "", $0.id) < ($1.registryPath ?? "", $1.id) }
        for display in ordered {
            let base = String(format: "%04x-%04x-%u", display.vendor, display.product, display.serial)
            let n = (seen[base] ?? 0) + 1
            seen[base] = n
            result[display.id] = n == 1 ? base : "\(base)#\(n)"
        }
        return result
    }
}
