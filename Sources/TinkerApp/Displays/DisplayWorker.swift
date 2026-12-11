import Foundation
import TinkerCore

/// One monitor's DDC channel: a serial queue that owns the transport, and everything that touches
/// the bus runs on it, never on the main thread (a DDC round trip is 50 ms of waiting by design).
/// Writes are coalesced per control, so dragging a slider leaves only the newest value to write
/// (`CoalescedWriter`). Results come back on the main queue.
///
/// Created when discovery pairs a display with an IOAVService, dropped (`shutdown()`) when the
/// display goes or the toy is switched off. The queue and transport live exactly that long.
final class DisplayWorker: @unchecked Sendable {
    enum Control: Sendable { case brightness, volume, mute }

    private let queue: DispatchQueue
    private let client: DDCClient
    private let lock = NSLock()
    private var isShutDown = false
    private var brightnessWriter: CoalescedWriter<UInt16>!
    private var volumeWriter: CoalescedWriter<UInt16>!

    /// Called on the main queue when a write did not go through.
    var onWriteFailed: (@Sendable (Control) -> Void)?

    init(label: String, transport: DDCTransport) {
        queue = DispatchQueue(label: "dev.tinker.displays.\(label)", qos: .userInitiated)
        client = DDCClient(transport: transport)
        brightnessWriter = CoalescedWriter<UInt16>(enqueue: { [queue] in queue.async(execute: $0) },
                                                   perform: { [weak self] in self?.write(.brightness, $0) })
        volumeWriter = CoalescedWriter<UInt16>(enqueue: { [queue] in queue.async(execute: $0) },
                                               perform: { [weak self] in self?.write(.volume, $0) })
    }

    /// Reads what the monitor supports and where its controls are: brightness first, which decides
    /// the channel, then volume and mute from a monitor that answered. The only reads this toy
    /// makes; `completion` gets the folded state on the main queue.
    func probe(completion: @escaping @Sendable (DisplayControlState) -> Void) {
        queue.async { [self] in
            guard !down else { return }
            let brightness = client.get(VCPCode.brightness.rawValue)
            var volume: Result<VCPValue, DDCError>?
            var mute: Result<VCPValue, DDCError>?
            if DDCChannel.classify(brightness) == .live {
                volume = client.get(VCPCode.volume.rawValue)
                if case .success? = volume { mute = client.get(VCPCode.mute.rawValue) }
            }
            let state = DisplayControlState.from(brightness: brightness, volume: volume, mute: mute)
            DispatchQueue.main.async { completion(state) }
        }
    }

    func setBrightness(_ raw: UInt16) { brightnessWriter.submit(raw) }
    func setVolume(_ raw: UInt16) { volumeWriter.submit(raw) }

    /// Mute is a toggle the person clicked, so it is written as it comes, after any volume write
    /// already queued.
    func setMuted(_ muted: Bool) {
        queue.async { [self] in write(.mute, muted ? VCPCode.muteOn : VCPCode.muteOff) }
    }

    /// Stops writing. A write already on the bus finishes; nothing queued after this runs.
    func shutdown() {
        lock.lock(); isShutDown = true; lock.unlock()
        brightnessWriter.cancel()
        volumeWriter.cancel()
    }

    private var down: Bool {
        lock.lock(); defer { lock.unlock() }
        return isShutDown
    }

    private func write(_ control: Control, _ raw: UInt16) {
        guard !down else { return }
        let code: VCPCode
        switch control {
        case .brightness: code = .brightness
        case .volume: code = .volume
        case .mute: code = .mute
        }
        if case .failure = client.set(code.rawValue, value: raw) {
            DispatchQueue.main.async { [onWriteFailed] in onWriteFailed?(control) }
        }
    }
}
