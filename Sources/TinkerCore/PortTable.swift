import Darwin
import Foundation

public enum PortProtocol: String, CaseIterable, Comparable, Sendable {
    case tcp = "TCP"
    case udp = "UDP"

    public static func < (a: PortProtocol, b: PortProtocol) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }
}

/// Which IP versions a socket accepts. A dual-stack IPv6 socket has both.
public struct AddressFamilies: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let ipv4 = AddressFamilies(rawValue: 1)
    public static let ipv6 = AddressFamilies(rawValue: 2)

    public var label: String {
        switch (contains(.ipv4), contains(.ipv6)) {
        case (true, true): return "IPv4 + IPv6"
        case (false, true): return "IPv6"
        default: return "IPv4"
        }
    }

    /// For narrow table cells: `IPv4`, `IPv6` or `IPv4/6`.
    public var shortLabel: String {
        switch (contains(.ipv4), contains(.ipv6)) {
        case (true, true): return "IPv4/6"
        case (false, true): return "IPv6"
        default: return "IPv4"
        }
    }
}

/// One listening TCP socket or bound (unconnected) UDP socket, as libproc reports it for a
/// single descriptor.
public struct PortSocket: Hashable, Sendable {
    public let pid: Int32
    public let proto: PortProtocol
    public let port: UInt16
    public let families: AddressFamilies
    /// The local address, formatted by `PortTable.ipv4String` / `ipv6String`: `*` for all
    /// interfaces.
    public let address: String

    public init(pid: Int32, proto: PortProtocol, port: UInt16, families: AddressFamilies, address: String) {
        self.pid = pid; self.proto = proto; self.port = port
        self.families = families; self.address = address
    }
}

/// The app a process belongs to (see `PortTable.owningAppPID`): itself when it is an app,
/// else the app responsible for it (Terminal for a dev server, Chrome for its helpers).
public struct PortOwner: Equatable, Sendable {
    public let pid: Int32
    public let name: String
    public let bundleID: String?

    public init(pid: Int32, name: String, bundleID: String?) {
        self.pid = pid; self.name = name; self.bundleID = bundleID
    }
}

public struct PortProcess: Equatable, Sendable {
    public let pid: Int32
    public var name: String
    public var path: String?
    public var workingDirectory: String?
    /// Kernel start time at scan, for `ProcessKiller.targetsSameProcess`. Nil = unknown.
    public var startedAt: Double?
    public var owner: PortOwner?

    public init(pid: Int32, name: String, path: String? = nil, workingDirectory: String? = nil,
                startedAt: Double? = nil, owner: PortOwner? = nil) {
        self.pid = pid; self.name = name; self.path = path
        self.workingDirectory = workingDirectory; self.startedAt = startedAt; self.owner = owner
    }
}

/// Who can reach a port.
public enum PortExposure: Equatable, Sendable {
    /// Bound to a wildcard address: reachable from the network, firewall permitting.
    case allInterfaces
    /// Only loopback addresses: this Mac only.
    case loopback
    /// Specific non-loopback addresses (one interface, a VPN address).
    case specific
}

/// One row of the port list: a process's sockets on one protocol and port, merged.
public struct PortRow: Identifiable, Equatable, Sendable {
    public let pid: Int32
    public let proto: PortProtocol
    public let port: UInt16
    public var families: AddressFamilies
    /// Unique local addresses, `*` first, then in the order libproc listed them.
    public var addresses: [String]
    public var process: PortProcess

    public var id: String { "\(pid)/\(proto.rawValue)/\(port)" }

    public var exposure: PortExposure {
        if addresses.contains("*") { return .allInterfaces }
        if !addresses.isEmpty && addresses.allSatisfy(PortTable.isLoopback) { return .loopback }
        return .specific
    }

    /// `*:3000`, `127.0.0.1:3000` or `[::1]:3000`, joined when there are several.
    public var endpointLabel: String {
        addresses.map { $0.contains(":") ? "[\($0)]:\(port)" : "\($0):\(port)" }
            .joined(separator: ", ")
    }

    public init(pid: Int32, proto: PortProtocol, port: UInt16, families: AddressFamilies,
                addresses: [String], process: PortProcess) {
        self.pid = pid; self.proto = proto; self.port = port
        self.families = families; self.addresses = addresses; self.process = process
    }
}

/// The Port Manager's decisions, apart from libproc so they can be tested.
public enum PortTable {
    /// Merge sockets into rows, one per (pid, protocol, port): a server listening on IPv4 and
    /// IPv6, or on several interfaces, is one row. Sorted by port, then protocol, then pid.
    /// A pid missing from `processes` gets a row named by its pid.
    public static func rows(sockets: [PortSocket], processes: [Int32: PortProcess]) -> [PortRow] {
        var order: [String] = []
        var byID: [String: PortRow] = [:]
        for socket in sockets {
            let id = "\(socket.pid)/\(socket.proto.rawValue)/\(socket.port)"
            if var row = byID[id] {
                row.families.formUnion(socket.families)
                if !row.addresses.contains(socket.address) { row.addresses.append(socket.address) }
                byID[id] = row
            } else {
                order.append(id)
                let process = processes[socket.pid] ?? PortProcess(pid: socket.pid, name: "PID \(socket.pid)")
                byID[id] = PortRow(pid: socket.pid, proto: socket.proto, port: socket.port,
                                   families: socket.families, addresses: [socket.address], process: process)
            }
        }
        return order.compactMap { byID[$0] }
            .map { row in
                var row = row
                if let star = row.addresses.firstIndex(of: "*"), star > 0 {
                    row.addresses.remove(at: star)
                    row.addresses.insert("*", at: 0)
                }
                return row
            }
            .sorted { ($0.port, $0.proto, $0.pid) < ($1.port, $1.proto, $1.pid) }
    }

    /// Rows of the given protocols matching every whitespace-separated word of `query`,
    /// case-insensitively. A word matches the port (`3000`, `:3000`, or a prefix such as
    /// `:30`), the pid, the process or owning app name, the protocol, an address, or the
    /// working directory.
    public static func filter(_ rows: [PortRow], query: String,
                              protocols: Set<PortProtocol> = Set(PortProtocol.allCases)) -> [PortRow] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        return rows.filter { row in
            guard protocols.contains(row.proto) else { return false }
            return words.allSatisfy { matches(row, word: $0) }
        }
    }

    private static func matches(_ row: PortRow, word: String) -> Bool {
        if word.hasPrefix(":") {
            let digits = word.dropFirst()
            return digits.isEmpty || String(row.port).hasPrefix(digits)
        }
        let haystack = [
            String(row.port), String(row.pid), row.proto.rawValue,
            row.process.name, row.process.owner?.name ?? "", row.process.workingDirectory ?? "",
        ] + row.addresses
        return haystack.contains { $0.lowercased().contains(word) }
    }

    /// The row a single-row action (Quit) applies to: the one selected row among `rows`, the
    /// rows the table shows. A selected row the search or protocol filter has hidden doesn't
    /// count, so an action never reaches a process the user can no longer see.
    public static func soleSelection(in rows: [PortRow], selection: Set<PortRow.ID>) -> PortRow? {
        let selected = rows.filter { selection.contains($0.id) }
        return selected.count == 1 ? selected[0] : nil
    }

    /// The socket libproc described for one descriptor (`socket_fdinfo.psi`), when the Port
    /// Manager lists it: a listening TCP socket, or a bound UDP socket with no peer (a
    /// connected UDP socket is a client, like a browser's QUIC flow). Nil for any other socket,
    /// and for one with no local port.
    public static func socket(pid: Int32, info: socket_info) -> PortSocket? {
        let proto: PortProtocol
        let inet: in_sockinfo
        if info.soi_kind == Int32(SOCKINFO_TCP) {
            let tcp = info.soi_proto.pri_tcp
            guard tcp.tcpsi_state == TSI_S_LISTEN else { return nil }
            proto = .tcp
            inet = tcp.tcpsi_ini
        } else if info.soi_kind == Int32(SOCKINFO_IN), info.soi_protocol == IPPROTO_UDP {
            inet = info.soi_proto.pri_in
            guard port(fromNetworkOrder: inet.insi_fport) == 0 else { return nil }
            proto = .udp
        } else {
            return nil
        }

        let localPort = port(fromNetworkOrder: inet.insi_lport)
        guard localPort != 0 else { return nil }
        var families: AddressFamilies = []
        if inet.insi_vflag & UInt8(INI_IPV4) != 0 { families.insert(.ipv4) }
        if inet.insi_vflag & UInt8(INI_IPV6) != 0 { families.insert(.ipv6) }
        // An IPv6 socket (dual-stack or not) keeps its address in the in6 member; an IPv4-only
        // one in the in4-in-6 member's last word.
        let address: String
        if families.contains(.ipv6) {
            address = ipv6String(withUnsafeBytes(of: inet.insi_laddr.ina_6) { Array($0) })
        } else {
            address = ipv4String(networkOrder: inet.insi_laddr.ina_46.i46a_addr4.s_addr)
        }
        return PortSocket(pid: pid, proto: proto, port: localPort,
                          families: families.isEmpty ? .ipv4 : families, address: address)
    }

    /// A port from libproc's `insi_lport`/`insi_fport`: network byte order in the low 16 bits
    /// of an Int32.
    public static func port(fromNetworkOrder raw: Int32) -> UInt16 {
        UInt16(bigEndian: UInt16(truncatingIfNeeded: raw))
    }

    /// Format an IPv4 address held as `in_addr.s_addr` (network byte order); `*` for 0.0.0.0.
    public static func ipv4String(networkOrder s_addr: UInt32) -> String {
        if s_addr == 0 { return "*" }
        var addr = in_addr(s_addr: s_addr)
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &addr, &buffer, socklen_t(buffer.count)) != nil else { return "?" }
        return String(cString: buffer)
    }

    /// Format a 16-byte IPv6 address; `*` for `::`.
    public static func ipv6String(_ bytes: [UInt8]) -> String {
        guard bytes.count == 16 else { return "?" }
        if bytes.allSatisfy({ $0 == 0 }) { return "*" }
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        let ok = bytes.withUnsafeBytes { raw in
            inet_ntop(AF_INET6, raw.baseAddress, &buffer, socklen_t(buffer.count)) != nil
        }
        return ok ? String(cString: buffer) : "?"
    }

    /// 127.0.0.0/8, `::1`, or IPv4-mapped loopback.
    public static func isLoopback(_ address: String) -> Bool {
        address == "::1" || address.hasPrefix("127.") || address.hasPrefix("::ffff:127.")
    }

    /// The pid of the app that owns `pid`: `pid` itself when it is a regular (Dock) app; else
    /// the app macOS holds responsible for it, so a dev server started in Terminal belongs to
    /// Terminal and an Electron helper that is an accessory app of its own (Discord Helper)
    /// belongs to Discord; else `pid` itself when it is any app (Control Centre); else the
    /// nearest app among its first `maxHops` ancestors. Nil when none is an app: launchd agents
    /// and daemons.
    public static func owningAppPID(of pid: Int32, responsible: (Int32) -> Int32?,
                                    parent: (Int32) -> Int32?, isRegularApp: (Int32) -> Bool,
                                    isApp: (Int32) -> Bool, maxHops: Int = 6) -> Int32? {
        if isRegularApp(pid) { return pid }
        if let r = responsible(pid), r > 1, r != pid, isApp(r) { return r }
        if isApp(pid) { return pid }
        var current = pid
        var seen: Set<Int32> = [pid]
        for _ in 0..<maxHops {
            guard let up = parent(current), up > 1, seen.insert(up).inserted else { return nil }
            if isApp(up) { return up }
            current = up
        }
        return nil
    }
}
