import Foundation

// DDC/CI (VESA Display Data Channel Command Interface) on the wire, for the Displays toy: the
// frames a host sends to a monitor and the frames it reads back, as plain bytes, so every length,
// checksum and refusal is testable without a monitor. The bytes travel over I2C to the monitor at
// 7-bit address 0x37; the transport (IOAVService on Apple Silicon, `DDCTransport`) is the app's.

/// MCCS virtual control panel codes this toy uses.
public enum VCPCode: UInt8, CaseIterable, Sendable {
    case brightness = 0x10
    /// "Audio: speaker volume".
    case volume = 0x62
    /// "Audio: speaker mute": 1 is muted, 2 is not (MCCS 2.2), though a few monitors want 0 for off.
    case mute = 0x8D

    public static let muteOn: UInt16 = 1
    public static let muteOff: UInt16 = 2
}

/// A VCP feature's value as a monitor reports it: where it is now and where its scale ends.
public struct VCPValue: Equatable, Sendable {
    public let code: UInt8
    public let current: UInt16
    public let maximum: UInt16
    public init(code: UInt8, current: UInt16, maximum: UInt16) {
        self.code = code; self.current = current; self.maximum = maximum
    }
}

/// Why a reply was not accepted.
public enum DDCReplyError: Error, Equatable, Sendable {
    /// Nothing usable came back: no bytes, or a bus that reads as all zeros or all ones.
    case empty
    case tooShort(Int)
    /// The first byte of a monitor's frame is its own address, 0x6E.
    case wrongSource(UInt8)
    /// The length byte (0x80 | payload length) disagrees with the bytes there are.
    case badLength(UInt8)
    /// "Null message": the monitor is alive but has nothing to say yet. Worth another try.
    case nullMessage
    /// The frame is not a Get VCP Feature reply (opcode 0x02).
    case notAVCPReply(UInt8)
    case badChecksum(expected: UInt8, got: UInt8)
    /// Result code 1: the monitor does not implement this feature. Permanent, never retried.
    case unsupported
    /// Any other non-zero result code.
    case unexpectedResult(UInt8)
    /// The reply is about another feature than the one asked for (a stale reply).
    case wrongCode(expected: UInt8, got: UInt8)
    /// The feature claims a maximum of 0, which no real scale has: a monitor's way of saying no.
    case zeroMaximum
}

/// Why a transaction failed after its retries.
public enum DDCError: Error, Equatable, Sendable {
    /// The bus refused every write: nothing at 0x37 answers. A monitor with DDC/CI switched off, an
    /// adapter or dock that does not pass it, a conversion cable (an I2C NACK, `0xE0114000` here).
    case writeRejected
    /// The writes went through but the bus refused the read.
    case readFailed
    /// A reply came and was refused, on the last try.
    case reply(DDCReplyError)
}

/// What a monitor's DDC/CI channel turned out to be, from one Get VCP.
public enum DDCChannel: Equatable, Sendable {
    /// It answered with a valid reply.
    case live
    /// Writes are accepted but no valid reply comes (some monitors never answer a Get). A slider
    /// still works; the level it starts from is a guess.
    case writeOnly
    /// Every write was rejected: no DDC reaches this monitor.
    case dead

    /// `unsupported` is a live monitor saying it has no such feature; it counts as live.
    public static func classify(_ result: Result<VCPValue, DDCError>) -> DDCChannel {
        switch result {
        case .success, .failure(.reply(.unsupported)): return .live
        case .failure(.writeRejected): return .dead
        case .failure: return .writeOnly
        }
    }
}

/// Frame building, parsing and checksums. IOAVService supplies the address bytes itself, so a
/// write is "chip 0x37, data address 0x51" plus the bytes built here (length byte first), and a
/// read returns the monitor's frame starting at its 0x6E source byte. The checksums still count
/// the address bytes, as the spec says.
public enum DDCPacket {
    /// The monitor's 7-bit I2C address; shifted left, the 0x6E every checksum starts from.
    public static let chipAddress: UInt32 = 0x37
    /// The host's source address. IOAVService takes it as the "data address" of a write.
    public static let hostAddress: UInt32 = 0x51
    private static let monitorWriteAddress: UInt8 = 0x6E
    private static let hostByte: UInt8 = 0x51
    /// A monitor's reply is addressed to this virtual host address, which seeds its checksum.
    private static let virtualHostByte: UInt8 = 0x50

    static let opGetVCP: UInt8 = 0x01
    static let opGetVCPReply: UInt8 = 0x02
    static let opSetVCP: UInt8 = 0x03

    /// How many bytes a Get VCP Feature reply is: source, length, opcode, result, code, type,
    /// max (2), current (2), checksum.
    public static let getVCPReplyLength = 11

    /// XOR of every byte, the checksum DDC/CI uses.
    public static func xor(_ bytes: some Sequence<UInt8>, seed: UInt8 = 0) -> UInt8 {
        bytes.reduce(seed) { $0 ^ $1 }
    }

    /// A frame a host sends: length byte (0x80 | payload count), payload, checksum. The checksum
    /// covers the monitor's write address (0x6E) and the host address (0x51) too, though neither
    /// is in the returned bytes.
    public static func hostFrame(payload: [UInt8]) -> [UInt8] {
        precondition(payload.count < 0x80, "a DDC/CI payload is at most 127 bytes")
        let length = 0x80 | UInt8(payload.count)
        let body = [length] + payload
        return body + [xor(body, seed: monitorWriteAddress ^ hostByte)]
    }

    /// Get VCP Feature: `82 01 <code> <chk>`.
    public static func getVCPRequest(_ code: UInt8) -> [UInt8] {
        hostFrame(payload: [opGetVCP, code])
    }

    /// Set VCP Feature: `84 03 <code> <hi> <lo> <chk>`.
    public static func setVCPRequest(_ code: UInt8, value: UInt16) -> [UInt8] {
        hostFrame(payload: [opSetVCP, code, UInt8(value >> 8), UInt8(value & 0xFF)])
    }

    /// Validates a Get VCP Feature reply: `6E 88 02 <result> <code> <type> <maxH> <maxL> <curH>
    /// <curL> <chk>`. Bytes after the eleventh are ignored (a read of a longer buffer pads).
    /// Everything that can be wrong is a distinct `DDCReplyError`, so the caller can tell a
    /// monitor that is busy (retry) from one that says no (stop).
    public static func parseGetVCPReply(_ bytes: [UInt8], expecting code: UInt8) -> Result<VCPValue, DDCReplyError> {
        if bytes.isEmpty || bytes.allSatisfy({ $0 == 0 }) || bytes.allSatisfy({ $0 == 0xFF }) {
            return .failure(.empty)
        }
        guard bytes.count >= 3 else { return .failure(.tooShort(bytes.count)) }
        guard bytes[0] == monitorWriteAddress else { return .failure(.wrongSource(bytes[0])) }
        let length = bytes[1]
        guard length & 0x80 != 0 else { return .failure(.badLength(length)) }
        let payload = Int(length & 0x7F)
        if payload == 0 { return .failure(.nullMessage) }
        // Source and length byte, `payload` bytes, checksum.
        guard bytes.count >= payload + 3 else { return .failure(.tooShort(bytes.count)) }
        let frame = Array(bytes[0 ..< payload + 3])
        let expected = xor(frame.dropLast(), seed: virtualHostByte)
        guard frame.last == expected else { return .failure(.badChecksum(expected: expected, got: frame.last!)) }
        guard frame[2] == opGetVCPReply else { return .failure(.notAVCPReply(frame[2])) }
        guard payload == 8 else { return .failure(.badLength(length)) }
        guard frame[3] == 0 else {
            return .failure(frame[3] == 1 ? .unsupported : .unexpectedResult(frame[3]))
        }
        guard frame[4] == code else { return .failure(.wrongCode(expected: code, got: frame[4])) }
        let maximum = UInt16(frame[6]) << 8 | UInt16(frame[7])
        let current = UInt16(frame[8]) << 8 | UInt16(frame[9])
        guard maximum > 0 else { return .failure(.zeroMaximum) }
        return .success(VCPValue(code: code, current: current, maximum: maximum))
    }
}

/// What the DDC/CI client needs from the wire. One instance per monitor, used from one queue.
public protocol DDCTransport: AnyObject {
    /// Sends `bytes` (a host frame without the 0x6E/0x51 address bytes) to the monitor.
    func write(_ bytes: [UInt8]) -> Bool
    /// Reads `count` bytes of the monitor's reply, or nil when the bus refused.
    func read(count: Int) -> [UInt8]?
}

/// Pauses the DDC/CI spec asks for and how often to try again. The spec wants 40 ms from a
/// request to its reply and 50 ms between commands; slow monitors want more, so a failed try backs
/// off further each time.
public struct DDCTiming: Equatable, Sendable {
    public var requestToReply: TimeInterval = 0.05
    public var betweenCommands: TimeInterval = 0.05
    public var retryBackoff: TimeInterval = 0.1
    public var readAttempts = 4
    public var writeAttempts = 3
    public init() {}
}

/// Runs DDC/CI transactions over a transport: Get VCP (request, wait, read, validate, retry) and
/// Set VCP (write, retry on a bus error). Blocks the caller for the delays, so it lives on the
/// monitor's own serial queue and nowhere near the main thread. The clock and sleep are injected
/// so tests run in no time and can check the pauses.
public final class DDCClient {
    private let transport: DDCTransport
    private let timing: DDCTiming
    private let sleep: (TimeInterval) -> Void
    private let now: () -> TimeInterval
    /// When the last bus access ended, to keep `betweenCommands` after it.
    private var lastAccess: TimeInterval?

    public init(transport: DDCTransport, timing: DDCTiming = DDCTiming(),
                sleep: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
                now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.transport = transport
        self.timing = timing
        self.sleep = sleep
        self.now = now
    }

    /// Reads a feature. A reply that is malformed, empty, null or for another feature is tried
    /// again (a monitor that is waking answers the second or third time); "unsupported" is final.
    /// What it returns on failure says how far it got: `.writeRejected` only when the bus refused
    /// every request, `.readFailed` or `.reply` when a request went out and nothing usable came back.
    public func get(_ code: UInt8) -> Result<VCPValue, DDCError> {
        var failure: DDCError?
        for attempt in 0 ..< max(1, timing.readAttempts) {
            if attempt > 0 { sleep(timing.retryBackoff * Double(attempt)) }
            spaceFromLastCommand()
            let wrote = transport.write(DDCPacket.getVCPRequest(code))
            sleep(timing.requestToReply)
            guard wrote else {
                markAccess()
                continue
            }
            let reply = transport.read(count: DDCPacket.getVCPReplyLength)
            markAccess()
            guard let reply else {
                failure = .readFailed
                continue
            }
            switch DDCPacket.parseGetVCPReply(reply, expecting: code) {
            case .success(let value): return .success(value)
            case .failure(.unsupported): return .failure(.reply(.unsupported))
            case .failure(let error): failure = .reply(error)
            }
        }
        return .failure(failure ?? .writeRejected)
    }

    /// Writes a feature. The monitor sends nothing back for a Set, so success means the bus took
    /// the bytes; the caller keeps the value it sent as the cached state.
    public func set(_ code: UInt8, value: UInt16) -> Result<Void, DDCError> {
        let frame = DDCPacket.setVCPRequest(code, value: value)
        for attempt in 0 ..< max(1, timing.writeAttempts) {
            if attempt > 0 { sleep(timing.retryBackoff * Double(attempt)) }
            spaceFromLastCommand()
            let wrote = transport.write(frame)
            markAccess()
            if wrote { return .success(()) }
        }
        return .failure(.writeRejected)
    }

    private func spaceFromLastCommand() {
        guard let last = lastAccess else { return }
        let wait = timing.betweenCommands - (now() - last)
        if wait > 0 { sleep(wait) }
    }

    private func markAccess() { lastAccess = now() }
}
