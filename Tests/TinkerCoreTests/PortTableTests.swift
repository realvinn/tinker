import Darwin
import Testing
@testable import TinkerCore

private func socket(_ pid: Int32, _ port: UInt16, _ proto: PortProtocol = .tcp,
                    _ families: AddressFamilies = .ipv4, _ address: String = "127.0.0.1") -> PortSocket {
    PortSocket(pid: pid, proto: proto, port: port, families: families, address: address)
}

private let processes: [Int32: PortProcess] = [
    100: PortProcess(pid: 100, name: "node", workingDirectory: "/Users/me/dev/webapp",
                     owner: PortOwner(pid: 50, name: "Terminal", bundleID: "com.apple.Terminal")),
    200: PortProcess(pid: 200, name: "ControlCenter",
                     owner: PortOwner(pid: 200, name: "Control Centre", bundleID: "com.apple.controlcenter")),
    300: PortProcess(pid: 300, name: "python3"),
]

@Test func portRowsMergeFamiliesAndAddressesPerProcessAndPort() {
    let rows = PortTable.rows(sockets: [
        socket(200, 7000, .tcp, .ipv4, "*"),
        socket(200, 7000, .tcp, .ipv6, "*"),
        socket(200, 5000, .tcp, .ipv6, "*"),
    ], processes: processes)
    #expect(rows.map(\.port) == [5000, 7000])              // sorted by port
    #expect(rows[1].families == [.ipv4, .ipv6])
    #expect(rows[1].families.label == "IPv4 + IPv6")
    #expect(rows[1].addresses == ["*"])
    #expect(rows[1].process.owner?.name == "Control Centre")
}

@Test func samePortOnDifferentProtocolsOrProcessesStaysSeparate() {
    let rows = PortTable.rows(sockets: [
        socket(300, 5353, .udp), socket(100, 5353, .udp), socket(100, 5353, .tcp),
    ], processes: processes)
    #expect(rows.map(\.id) == ["100/TCP/5353", "100/UDP/5353", "300/UDP/5353"])
}

@Test func wildcardAddressSortsFirstAndSetsExposure() {
    let rows = PortTable.rows(sockets: [
        socket(100, 7878, .tcp, .ipv4, "192.0.2.69"), socket(100, 7878, .tcp, .ipv4, "*"),
    ], processes: processes)
    #expect(rows[0].addresses == ["*", "192.0.2.69"])
    #expect(rows[0].exposure == .allInterfaces)
    #expect(rows[0].endpointLabel == "*:7878, 192.0.2.69:7878")
}

@Test func exposureDistinguishesLoopbackFromSpecificAddresses() {
    let loop = PortTable.rows(sockets: [socket(100, 3000), socket(100, 3000, .tcp, .ipv6, "::1")],
                              processes: processes)[0]
    #expect(loop.exposure == .loopback)
    #expect(loop.endpointLabel == "127.0.0.1:3000, [::1]:3000")
    let specific = PortTable.rows(sockets: [socket(100, 3000, .tcp, .ipv4, "192.0.2.69")], processes: processes)[0]
    #expect(specific.exposure == .specific)
}

@Test func unknownProcessIsNamedByPid() {
    let rows = PortTable.rows(sockets: [socket(999, 8080)], processes: processes)
    #expect(rows[0].process.name == "PID 999")
}

@Test func filterMatchesPortPidNamesAndFolder() {
    let rows = PortTable.rows(sockets: [socket(100, 3000), socket(200, 5000, .tcp, .ipv4, "*"),
                                        socket(300, 8765)], processes: processes)
    #expect(PortTable.filter(rows, query: "").count == 3)
    #expect(PortTable.filter(rows, query: "3000").map(\.pid) == [100])
    #expect(PortTable.filter(rows, query: ":30").map(\.pid) == [100])       // port prefix
    #expect(PortTable.filter(rows, query: ":00").isEmpty)                    // prefix, not substring
    #expect(PortTable.filter(rows, query: "TERMINAL").map(\.pid) == [100])  // owning app, any case
    #expect(PortTable.filter(rows, query: "webapp").map(\.pid) == [100])      // working directory
    #expect(PortTable.filter(rows, query: "300").map(\.pid) == [100, 300])  // port 3000 and pid 300
    #expect(PortTable.filter(rows, query: "python 8765").map(\.pid) == [300])  // every word must match
    #expect(PortTable.filter(rows, query: "python 3000").isEmpty)
}

@Test func filterByProtocol() {
    let rows = PortTable.rows(sockets: [socket(100, 3000), socket(300, 5353, .udp, .ipv4, "*")],
                              processes: processes)
    #expect(PortTable.filter(rows, query: "", protocols: [.tcp]).map(\.port) == [3000])
    #expect(PortTable.filter(rows, query: "", protocols: [.udp]).map(\.port) == [5353])
    #expect(PortTable.filter(rows, query: "udp").map(\.port) == [5353])
}

@Test func portFromNetworkOrder() {
    #expect(PortTable.port(fromNetworkOrder: Int32(UInt16(3000).bigEndian)) == 3000)
    #expect(PortTable.port(fromNetworkOrder: Int32(UInt16(65535).bigEndian)) == 65535)
}

@Test func formatsIPv4Addresses() {
    #expect(PortTable.ipv4String(networkOrder: 0) == "*")
    #expect(PortTable.ipv4String(networkOrder: UInt32(0x7F00_0001).bigEndian) == "127.0.0.1")
    #expect(PortTable.ipv4String(networkOrder: UInt32(0xC000_0245).bigEndian) == "192.0.2.69")
}

@Test func formatsIPv6Addresses() {
    #expect(PortTable.ipv6String([UInt8](repeating: 0, count: 16)) == "*")
    #expect(PortTable.ipv6String([UInt8](repeating: 0, count: 15) + [1]) == "::1")
    #expect(PortTable.ipv6String([0xfe, 0x80] + [UInt8](repeating: 0, count: 13) + [1]) == "fe80::1")
    #expect(PortTable.ipv6String([1, 2]) == "?")
}

@Test func loopbackAddresses() {
    #expect(PortTable.isLoopback("127.0.0.1"))
    #expect(PortTable.isLoopback("127.1.2.3"))
    #expect(PortTable.isLoopback("::1"))
    #expect(PortTable.isLoopback("::ffff:127.0.0.1"))
    #expect(!PortTable.isLoopback("*"))
    #expect(!PortTable.isLoopback("192.0.2.2"))
}

@Test func ownerIsTheProcessItselfWhenItIsARegularApp() {
    let owner = PortTable.owningAppPID(of: 10, responsible: { _ in 99 }, parent: { _ in 1 },
                                       isRegularApp: { $0 == 10 }, isApp: { $0 == 10 || $0 == 99 })
    #expect(owner == 10)
}

@Test func ownerIsTheResponsibleApp() {
    // A dev server started in Terminal: Terminal is responsible for it.
    let owner = PortTable.owningAppPID(of: 10, responsible: { _ in 50 }, parent: { _ in 20 },
                                       isRegularApp: { $0 == 50 }, isApp: { $0 == 50 })
    #expect(owner == 50)
}

@Test func accessoryHelperBelongsToItsResponsibleApp() {
    // Discord Helper (Renderer) is an accessory app of its own, but Discord is responsible.
    let owner = PortTable.owningAppPID(of: 2226, responsible: { _ in 2200 }, parent: { _ in 2200 },
                                       isRegularApp: { $0 == 2200 }, isApp: { $0 == 2226 || $0 == 2200 })
    #expect(owner == 2200)
}

@Test func accessoryAppResponsibleForItselfOwnsItself() {
    // Control Centre: an accessory app, responsible for itself, child of launchd.
    let owner = PortTable.owningAppPID(of: 1348, responsible: { $0 }, parent: { _ in 1 },
                                       isRegularApp: { _ in false }, isApp: { $0 == 1348 })
    #expect(owner == 1348)
}

@Test func ownerFallsBackToTheNearestAppAncestor() {
    let parents: [Int32: Int32] = [10: 20, 20: 30, 30: 1]
    let owner = PortTable.owningAppPID(of: 10, responsible: { $0 }, parent: { parents[$0] },
                                       isRegularApp: { _ in false }, isApp: { $0 == 30 })
    #expect(owner == 30)
}

@Test func launchdChildrenHaveNoOwner() {
    let owner = PortTable.owningAppPID(of: 10, responsible: { $0 }, parent: { _ in 1 },
                                       isRegularApp: { _ in false }, isApp: { _ in false })
    #expect(owner == nil)
}

@Test func ownerWalkStopsOnCyclesAndAfterMaxHops() {
    let cyclic = PortTable.owningAppPID(of: 10, responsible: { _ in nil }, parent: { $0 == 10 ? 20 : 10 },
                                        isRegularApp: { _ in false }, isApp: { _ in false })
    #expect(cyclic == nil)
    var asked: [Int32] = []
    let deep = PortTable.owningAppPID(of: 10, responsible: { _ in nil },
                                      parent: { asked.append($0); return $0 + 1 },
                                      isRegularApp: { _ in false }, isApp: { $0 == 100 }, maxHops: 3)
    #expect(deep == nil)
    #expect(asked == [10, 11, 12])
}

@Test func familyLabels() {
    #expect(AddressFamilies.ipv4.label == "IPv4" && AddressFamilies.ipv4.shortLabel == "IPv4")
    #expect(AddressFamilies.ipv6.label == "IPv6" && AddressFamilies.ipv6.shortLabel == "IPv6")
    let both: AddressFamilies = [.ipv4, .ipv6]
    #expect(both.label == "IPv4 + IPv6" && both.shortLabel == "IPv4/6")
}

@Test func soleSelectionIgnoresRowsTheFilterHides() {
    let rows = PortTable.rows(sockets: [socket(100, 3000), socket(300, 8765), socket(300, 5353, .udp)],
                              processes: processes)
    let tcpOnly = PortTable.filter(rows, query: "", protocols: [.tcp])
    // The only selected row is a UDP row the TCP filter hides: nothing to act on.
    #expect(PortTable.soleSelection(in: tcpOnly, selection: ["300/UDP/5353"]) == nil)
    // One visible and one hidden selected row: the visible one is the selection.
    let visible = PortTable.filter(rows, query: "python", protocols: [.tcp])
    #expect(PortTable.soleSelection(in: visible, selection: ["100/TCP/3000", "300/TCP/8765"])?.id == "300/TCP/8765")
    #expect(PortTable.soleSelection(in: rows, selection: ["100/TCP/3000", "300/TCP/8765"]) == nil)
    #expect(PortTable.soleSelection(in: rows, selection: []) == nil)
}

// MARK: - Decoding libproc's socket_info

/// A `socket_info` as `PROC_PIDFDSOCKETINFO` fills it for a TCP socket.
private func tcpInfo(state: Int32, port: UInt16, vflag: Int32, address: [UInt8]) -> socket_info {
    var info = socket_info()
    info.soi_kind = Int32(SOCKINFO_TCP)
    info.soi_protocol = IPPROTO_TCP
    info.soi_proto.pri_tcp.tcpsi_state = state
    info.soi_proto.pri_tcp.tcpsi_ini = inetInfo(port: port, foreignPort: 0, vflag: vflag, address: address)
    return info
}

/// A `socket_info` for a UDP socket (libproc reports it as a plain inet socket).
private func udpInfo(port: UInt16, foreignPort: UInt16, vflag: Int32, address: [UInt8]) -> socket_info {
    var info = socket_info()
    info.soi_kind = Int32(SOCKINFO_IN)
    info.soi_protocol = IPPROTO_UDP
    info.soi_proto.pri_in = inetInfo(port: port, foreignPort: foreignPort, vflag: vflag, address: address)
    return info
}

/// `address` is the 16 raw bytes of `insi_laddr`, laid out as the kernel writes them: an IPv6
/// address fills them, an IPv4 one takes the last 4 (after the in4-in-6 member's 12-byte pad).
private func inetInfo(port: UInt16, foreignPort: UInt16, vflag: Int32, address: [UInt8]) -> in_sockinfo {
    var inet = in_sockinfo()
    inet.insi_lport = Int32(port.bigEndian)
    inet.insi_fport = Int32(foreignPort.bigEndian)
    inet.insi_vflag = UInt8(vflag)
    withUnsafeMutableBytes(of: &inet.insi_laddr) { raw in
        precondition(raw.count == 16)
        raw.copyBytes(from: address)
    }
    return inet
}

private let anyAddress = [UInt8](repeating: 0, count: 16)
private func ipv4(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) -> [UInt8] {
    [UInt8](repeating: 0, count: 12) + [a, b, c, d]
}

@Test func listeningTCPSocketIsKeptAndAnEstablishedOneDropped() {
    let listening = PortTable.socket(pid: 42, info: tcpInfo(state: TSI_S_LISTEN, port: 8765, vflag: INI_IPV4,
                                                             address: ipv4(127, 0, 0, 1)))
    #expect(listening == PortSocket(pid: 42, proto: .tcp, port: 8765, families: .ipv4, address: "127.0.0.1"))
    let established = tcpInfo(state: TSI_S_ESTABLISHED, port: 52000, vflag: INI_IPV4, address: ipv4(192, 0, 2, 2))
    #expect(PortTable.socket(pid: 42, info: established) == nil)
}

@Test func boundUDPSocketIsKeptAndAConnectedOneDropped() {
    let bound = PortTable.socket(pid: 7, info: udpInfo(port: 5353, foreignPort: 0, vflag: INI_IPV4, address: anyAddress))
    #expect(bound == PortSocket(pid: 7, proto: .udp, port: 5353, families: .ipv4, address: "*"))
    // A browser's QUIC flow: bound locally, connected to a server's 443.
    let connected = udpInfo(port: 61000, foreignPort: 443, vflag: INI_IPV4, address: ipv4(192, 0, 2, 5))
    #expect(PortTable.socket(pid: 7, info: connected) == nil)
}

@Test func socketWithoutALocalPortIsDropped() {
    #expect(PortTable.socket(pid: 7, info: udpInfo(port: 0, foreignPort: 0, vflag: INI_IPV4, address: anyAddress)) == nil)
    #expect(PortTable.socket(pid: 7, info: tcpInfo(state: TSI_S_LISTEN, port: 0, vflag: INI_IPV4, address: anyAddress)) == nil)
}

@Test func otherSocketKindsAreDropped() {
    var unix = socket_info()
    unix.soi_kind = Int32(SOCKINFO_UN)
    #expect(PortTable.socket(pid: 7, info: unix) == nil)
    // An inet socket that is neither TCP nor UDP (ICMP, as ping opens).
    var icmp = udpInfo(port: 1, foreignPort: 0, vflag: INI_IPV4, address: anyAddress)
    icmp.soi_protocol = IPPROTO_ICMP
    #expect(PortTable.socket(pid: 7, info: icmp) == nil)
}

@Test func dualStackWildcardSocketHasBothFamiliesAndTheStarAddress() {
    let info = tcpInfo(state: TSI_S_LISTEN, port: 7000, vflag: INI_IPV4 | INI_IPV6, address: anyAddress)
    let socket = PortTable.socket(pid: 1348, info: info)
    #expect(socket?.families == [.ipv4, .ipv6])
    #expect(socket?.address == "*")
}

@Test func ipv6OnlySocketReadsTheIn6Member() {
    let loopback = [UInt8](repeating: 0, count: 15) + [1]
    let socket = PortTable.socket(pid: 9, info: tcpInfo(state: TSI_S_LISTEN, port: 3000, vflag: INI_IPV6, address: loopback))
    #expect(socket?.families == .ipv6)
    #expect(socket?.address == "::1")
}

@Test func ipv4OnlySocketReadsTheIn4In6MembersLastWord() {
    // Written as raw bytes at the kernel's offsets, so this also pins the member layout the
    // decoder relies on: the IPv4 address sits in bytes 12–15.
    let socket = PortTable.socket(pid: 9, info: udpInfo(port: 7878, foreignPort: 0, vflag: INI_IPV4,
                                                        address: ipv4(192, 0, 2, 69)))
    #expect(socket?.families == .ipv4)
    #expect(socket?.address == "192.0.2.69")
}

@Test func socketWithoutAFamilyFlagIsTreatedAsIPv4() {
    let socket = PortTable.socket(pid: 9, info: tcpInfo(state: TSI_S_LISTEN, port: 80, vflag: 0, address: ipv4(127, 0, 0, 1)))
    #expect(socket?.families == .ipv4)
    #expect(socket?.address == "127.0.0.1")
}
