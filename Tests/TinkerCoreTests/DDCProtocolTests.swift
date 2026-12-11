import Foundation
import Testing
@testable import TinkerCore

// The frames checked here were worked out by hand from the DDC/CI spec: a host checksum is the XOR
// of 0x6E (the monitor's write address), 0x51 (the host) and every byte of the frame; a monitor's
// reply checksum is the XOR of 0x50 (the virtual host address) and every byte before it.

/// A well-formed Get VCP Feature reply for `code`, checksum computed.
private func reply(code: UInt8, current: UInt16, maximum: UInt16, result: UInt8 = 0, type: UInt8 = 0) -> [UInt8] {
    let body: [UInt8] = [0x6E, 0x88, 0x02, result, code, type,
                         UInt8(maximum >> 8), UInt8(maximum & 0xFF), UInt8(current >> 8), UInt8(current & 0xFF)]
    return body + [DDCPacket.xor(body, seed: 0x50)]
}

// MARK: Requests

@Test func getVCPRequestForBrightnessIsEightyTwoZeroOneTenChecksum() {
    // 0x6E ^ 0x51 ^ 0x82 ^ 0x01 ^ 0x10 = 0xAC. The same bytes the probe wrote to the monitor.
    #expect(DDCPacket.getVCPRequest(0x10) == [0x82, 0x01, 0x10, 0xAC])
}

@Test func setVCPRequestCarriesTheValueBigEndian() {
    // 0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x10 ^ 0x00 ^ 0x32 = 0x9A.
    #expect(DDCPacket.setVCPRequest(0x10, value: 50) == [0x84, 0x03, 0x10, 0x00, 0x32, 0x9A])
    // A value above one byte: 300 = 0x012C.
    let big = DDCPacket.setVCPRequest(0x62, value: 0x012C)
    #expect(Array(big.prefix(5)) == [0x84, 0x03, 0x62, 0x01, 0x2C])
    #expect(big.last == DDCPacket.xor(big.dropLast(), seed: 0x6E ^ 0x51))
}

@Test func setVCPRequestLengthByteCountsThePayloadWithTheHighBitSet() {
    #expect(DDCPacket.setVCPRequest(0x10, value: 0)[0] == 0x80 | 4)
    #expect(DDCPacket.getVCPRequest(0x10)[0] == 0x80 | 2)
}

@Test func hostChecksumCoversTheAddressBytesThatAreNotInTheFrame() {
    // Without the 0x6E ^ 0x51 seed (0x3F) the checksum of the brightness read would be 0x93.
    let frame = DDCPacket.getVCPRequest(0x10)
    #expect(DDCPacket.xor(frame.dropLast()) == 0x93)
    let seeded: UInt8 = 0x93 ^ 0x3F
    #expect(seeded == 0xAC)
    #expect(frame.last == seeded)
}

@Test func muteSetsUseMccsValuesOneAndTwo() {
    #expect(VCPCode.muteOn == 1)
    #expect(VCPCode.muteOff == 2)
    #expect(DDCPacket.setVCPRequest(VCPCode.mute.rawValue, value: VCPCode.muteOn)[2...4] == [0x8D, 0x00, 0x01])
}

// MARK: Replies

@Test func parsesABrightnessReply() {
    // 0x50 ^ 6E ^ 88 ^ 02 ^ 00 ^ 10 ^ 00 ^ 00 ^ 64 ^ 00 ^ 32 = 0xF2.
    let bytes: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x32, 0xF2]
    #expect(DDCPacket.parseGetVCPReply(bytes, expecting: 0x10) == .success(VCPValue(code: 0x10, current: 50, maximum: 100)))
}

@Test func parsesValuesWiderThanAByte() {
    let value = try? DDCPacket.parseGetVCPReply(reply(code: 0x10, current: 0x0123, maximum: 0x0400), expecting: 0x10).get()
    #expect(value == VCPValue(code: 0x10, current: 0x0123, maximum: 0x0400))
}

@Test func ignoresPaddingAfterTheReply() {
    var bytes = reply(code: 0x62, current: 30, maximum: 100)
    bytes += [0, 0, 0, 0, 0]
    #expect(DDCPacket.parseGetVCPReply(bytes, expecting: 0x62) == .success(VCPValue(code: 0x62, current: 30, maximum: 100)))
}

@Test func refusesAWrongChecksum() {
    var bytes = reply(code: 0x10, current: 50, maximum: 100)
    bytes[bytes.count - 1] ^= 0x01
    guard case .failure(.badChecksum(let expected, let got)) = DDCPacket.parseGetVCPReply(bytes, expecting: 0x10) else {
        Issue.record("expected a checksum failure"); return
    }
    #expect(expected != got)
}

@Test func refusesAReplyWhoseCorruptByteKeepsTheChecksumIntact() {
    // A flipped payload byte with the old checksum: caught, never read as a level.
    var bytes = reply(code: 0x10, current: 50, maximum: 100)
    bytes[9] = 0x63
    #expect(DDCPacket.parseGetVCPReply(bytes, expecting: 0x10) != .success(VCPValue(code: 0x10, current: 99, maximum: 100)))
    if case .success = DDCPacket.parseGetVCPReply(bytes, expecting: 0x10) { Issue.record("accepted a corrupt reply") }
}

@Test func refusesAFrameThatIsNotFromTheMonitor() {
    var bytes = reply(code: 0x10, current: 50, maximum: 100)
    bytes[0] = 0x51
    #expect(DDCPacket.parseGetVCPReply(bytes, expecting: 0x10) == .failure(.wrongSource(0x51)))
}

@Test func nothingOnTheBusIsEmpty() {
    #expect(DDCPacket.parseGetVCPReply([], expecting: 0x10) == .failure(.empty))
    #expect(DDCPacket.parseGetVCPReply([UInt8](repeating: 0, count: 12), expecting: 0x10) == .failure(.empty))
    #expect(DDCPacket.parseGetVCPReply([UInt8](repeating: 0xFF, count: 12), expecting: 0x10) == .failure(.empty))
}

@Test func aShortFrameIsRefused() {
    #expect(DDCPacket.parseGetVCPReply([0x6E, 0x88], expecting: 0x10) == .failure(.tooShort(2)))
    let truncated = Array(reply(code: 0x10, current: 50, maximum: 100).prefix(8))
    #expect(DDCPacket.parseGetVCPReply(truncated, expecting: 0x10) == .failure(.tooShort(8)))
}

@Test func aLengthByteWithoutTheHighBitIsRefused() {
    var bytes = reply(code: 0x10, current: 50, maximum: 100)
    bytes[1] = 0x08
    #expect(DDCPacket.parseGetVCPReply(bytes, expecting: 0x10) == .failure(.badLength(0x08)))
}

@Test func aNullMessageMeansTheMonitorIsNotReady() {
    // 6E 80 <chk>: a zero-length frame.
    let bytes: [UInt8] = [0x6E, 0x80, DDCPacket.xor([0x6E, 0x80], seed: 0x50)]
    #expect(DDCPacket.parseGetVCPReply(bytes, expecting: 0x10) == .failure(.nullMessage))
}

@Test func resultCodeOneMeansTheFeatureIsUnsupported() {
    let bytes = reply(code: 0x62, current: 0, maximum: 0, result: 1)
    #expect(DDCPacket.parseGetVCPReply(bytes, expecting: 0x62) == .failure(.unsupported))
}

@Test func anyOtherResultCodeIsReportedAsItIs() {
    let bytes = reply(code: 0x62, current: 0, maximum: 100, result: 2)
    #expect(DDCPacket.parseGetVCPReply(bytes, expecting: 0x62) == .failure(.unexpectedResult(2)))
}

@Test func aReplyForAnotherFeatureIsStale() {
    // Some monitors answer one request behind when read too soon.
    let bytes = reply(code: 0x10, current: 50, maximum: 100)
    #expect(DDCPacket.parseGetVCPReply(bytes, expecting: 0x62) == .failure(.wrongCode(expected: 0x62, got: 0x10)))
}

@Test func aFrameWithAnotherOpcodeIsNotAVCPReply() {
    let body: [UInt8] = [0x6E, 0x88, 0xE3, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x32]
    let bytes = body + [DDCPacket.xor(body, seed: 0x50)]
    #expect(DDCPacket.parseGetVCPReply(bytes, expecting: 0x10) == .failure(.notAVCPReply(0xE3)))
}

@Test func aMaximumOfZeroIsRefused() {
    #expect(DDCPacket.parseGetVCPReply(reply(code: 0x10, current: 0, maximum: 0), expecting: 0x10) == .failure(.zeroMaximum))
}

@Test func aReplyWithTheWrongPayloadSizeIsRefused() {
    // A well-checksummed 6-byte payload with the reply opcode: not a Get VCP reply.
    let body: [UInt8] = [0x6E, 0x86, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64]
    let bytes = body + [DDCPacket.xor(body, seed: 0x50)]
    #expect(DDCPacket.parseGetVCPReply(bytes, expecting: 0x10) == .failure(.badLength(0x86)))
}

// MARK: Client

private extension Result {
    /// `Result<Void, _>` is not Equatable, so a test compares its failure.
    var error: Failure? { if case .failure(let error) = self { return error } else { return nil } }
}

private final class FakeWire: DDCTransport {
    var writes: [[UInt8]] = []
    var reads = 0
    var writeResults: [Bool]
    var replies: [[UInt8]?]
    init(writeResults: [Bool] = [], replies: [[UInt8]?] = []) { self.writeResults = writeResults; self.replies = replies }

    func write(_ bytes: [UInt8]) -> Bool {
        writes.append(bytes)
        return writeResults.isEmpty ? true : writeResults.removeFirst()
    }

    func read(count: Int) -> [UInt8]? {
        reads += 1
        lastReadCount = count
        return replies.isEmpty ? nil : replies.removeFirst()
    }
    var lastReadCount = 0
}

/// A client on a clock that only `sleep` advances, so the pauses can be read back.
private final class Rig {
    var time = 0.0
    var sleeps: [Double] = []
    let wire: FakeWire
    lazy var client = DDCClient(transport: wire, sleep: { [unowned self] in self.sleeps.append($0); self.time += $0 },
                                now: { [unowned self] in self.time })
    init(_ wire: FakeWire) { self.wire = wire }
}

@Test func clientReadsBrightnessInOneRoundTripWithTheSpecDelay() {
    let rig = Rig(FakeWire(replies: [reply(code: 0x10, current: 40, maximum: 100)]))
    #expect(rig.client.get(0x10) == .success(VCPValue(code: 0x10, current: 40, maximum: 100)))
    #expect(rig.wire.writes == [[0x82, 0x01, 0x10, 0xAC]])
    #expect(rig.wire.lastReadCount == 11)
    #expect(rig.sleeps == [0.05])   // the wait between the request and the read, nothing else
}

@Test func clientRetriesANullMessageAndBacksOff() {
    let null: [UInt8] = [0x6E, 0x80, DDCPacket.xor([0x6E, 0x80], seed: 0x50)]
    let rig = Rig(FakeWire(replies: [null, null, reply(code: 0x10, current: 7, maximum: 100)]))
    #expect(rig.client.get(0x10) == .success(VCPValue(code: 0x10, current: 7, maximum: 100)))
    #expect(rig.wire.writes.count == 3)
    // reply wait, then 0.1 backoff + spacing + reply wait, then 0.2 backoff + spacing + reply wait.
    #expect(rig.sleeps.filter { $0 == 0.1 || $0 == 0.2 }.count == 2)
}

@Test func clientDoesNotRetryAnUnsupportedFeature() {
    let rig = Rig(FakeWire(replies: [reply(code: 0x62, current: 0, maximum: 0, result: 1)]))
    #expect(rig.client.get(0x62) == .failure(.reply(.unsupported)))
    #expect(rig.wire.writes.count == 1)
}

@Test func clientGivesUpAfterItsAttemptsAndReportsTheLastReplyError() {
    var bad = reply(code: 0x10, current: 50, maximum: 100)
    bad[bad.count - 1] ^= 0xFF
    let rig = Rig(FakeWire(replies: [bad, bad, bad, bad, bad]))
    guard case .failure(.reply(.badChecksum)) = rig.client.get(0x10) else { Issue.record("expected a checksum failure"); return }
    #expect(rig.wire.writes.count == DDCTiming().readAttempts)
}

@Test func clientReportsAMonitorThatRejectsEveryWriteAsWriteRejected() {
    let rig = Rig(FakeWire(writeResults: [false, false, false, false]))
    let result = rig.client.get(0x10)
    #expect(result == .failure(.writeRejected))
    #expect(rig.wire.reads == 0)   // never reads a bus that took no request
    #expect(DDCChannel.classify(result) == .dead)
}

@Test func clientReportsAMonitorThatTakesWritesButNeverAnswersAsReadFailed() {
    let rig = Rig(FakeWire())
    #expect(rig.client.get(0x10) == .failure(.readFailed))
    #expect(DDCChannel.classify(.failure(.readFailed)) == .writeOnly)
}

@Test func aMonitorThatAcceptsOnlyTheLaterWriteIsNotDead() {
    let rig = Rig(FakeWire(writeResults: [false, true], replies: [reply(code: 0x10, current: 9, maximum: 100)]))
    #expect(rig.client.get(0x10) == .success(VCPValue(code: 0x10, current: 9, maximum: 100)))
}

@Test func setWritesTheFrameOnceAndReadsNothing() {
    let rig = Rig(FakeWire())
    #expect(rig.client.set(0x10, value: 50).error == nil)
    #expect(rig.wire.writes == [[0x84, 0x03, 0x10, 0x00, 0x32, 0x9A]])
    #expect(rig.wire.reads == 0)
}

@Test func setRetriesARejectedWriteThenGivesUp() {
    let rig = Rig(FakeWire(writeResults: [false, false, true]))
    #expect(rig.client.set(0x10, value: 50).error == nil)
    #expect(rig.wire.writes.count == 3)

    let dead = Rig(FakeWire(writeResults: [false, false, false, false]))
    #expect(dead.client.set(0x10, value: 50).error == .writeRejected)
    #expect(dead.wire.writes.count == DDCTiming().writeAttempts)
}

@Test func commandsAreSpacedByTheSpecGapFromTheLastBusAccess() {
    let rig = Rig(FakeWire())
    _ = rig.client.set(0x10, value: 10)
    rig.time += 0.02   // 20 ms of other work before the next command
    _ = rig.client.set(0x10, value: 20)
    #expect(rig.sleeps.count == 1)
    #expect(abs(rig.sleeps[0] - 0.03) < 1e-9)   // the missing 30 ms of the 50
}

@Test func aLongIdleAddsNoDelay() {
    let rig = Rig(FakeWire())
    _ = rig.client.set(0x10, value: 10)
    rig.time += 5
    _ = rig.client.set(0x10, value: 20)
    #expect(rig.sleeps.isEmpty)
}

// MARK: Channel

@Test func channelClassificationFollowsWhatTheMonitorDid() {
    #expect(DDCChannel.classify(.success(VCPValue(code: 0x10, current: 1, maximum: 100))) == .live)
    #expect(DDCChannel.classify(.failure(.reply(.unsupported))) == .live)
    #expect(DDCChannel.classify(.failure(.writeRejected)) == .dead)
    #expect(DDCChannel.classify(.failure(.readFailed)) == .writeOnly)
    #expect(DDCChannel.classify(.failure(.reply(.nullMessage))) == .writeOnly)
}
