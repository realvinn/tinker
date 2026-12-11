import AVFoundation
import CoreAudio
import Foundation
import os
import TinkerCore

private let log = Logger(subsystem: "dev.tinker.app", category: "dictation")

/// What Dictation reads off the default input device. Read-only: Dictation never changes the
/// default devices or any control. Each read is a round trip into coreaudiod, so call from off main.
enum DictationInputDevice {
    /// The default input device, or nil when there is none.
    static func defaultInput() -> AudioObjectID? {
        HAL.defaultDevice(kAudioHardwarePropertyDefaultInputDevice)
    }

    /// True when the default input's hardware mute says muted, which is what Sound Devices' "mute
    /// all microphones" sets. The main element and every input channel that has a mute control are
    /// read; the verdict is `DictationInputGate`'s. Read here directly, so it holds whether or not
    /// that toy is on.
    static func isMuted() -> Bool {
        guard let device = defaultInput() else { return false }
        let scope = kAudioObjectPropertyScopeInput
        let channels = (caStreamChannelCounts(device, scope: scope) ?? []).reduce(0, +)
        var controls: [Bool] = []
        for element in 0...UInt32(max(0, channels)) {
            var address = HAL.address(kAudioDevicePropertyMute, scope: scope, element: element)
            guard AudioObjectHasProperty(device, &address),
                  let value = HAL.read(UInt32.self, device, address) else { continue }
            controls.append(value != 0)
        }
        return DictationInputGate.isMuted(controls: controls)
    }
}

/// A microphone buffer on its way to the recogniser. `AVAudioPCMBuffer` isn't `Sendable`; this one
/// is a private copy nobody writes to again.
struct DictationRawBuffer: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
}

/// The default microphone through `AVAudioEngine`, open only between `start()` and `stop()`. It
/// reads the input node (the system's default device: nothing is selected or changed) and hands
/// out private copies of what it hears on `buffers`, in the device's own format; the recogniser's
/// converter reshapes them. Everything touching the engine runs on one serial queue.
///
/// A Bluetooth headset switches to its call-quality profile while its microphone is in use, which
/// shows up as a configuration change mid-session: the tap is reinstalled for the new format and the
/// session carries on.
final class DictationCapture: @unchecked Sendable {
    enum StartError: Error {
        case noInput
        case engine(Error)
    }

    let buffers: AsyncStream<DictationRawBuffer>
    private let continuation: AsyncStream<DictationRawBuffer>.Continuation

    /// Input level 0...1, about a dozen times a second, from the audio queue.
    var onLevel: (@Sendable (Float) -> Void)?
    /// The device went away or the engine could not restart after a change.
    var onFailure: (@Sendable () -> Void)?

    private let queue = DispatchQueue(label: "dev.tinker.dictation.capture", qos: .userInitiated)
    private let engine = AVAudioEngine()
    private var configObserver: NSObjectProtocol?
    private var running = false
    private var restarts = 0

    init() {
        (buffers, continuation) = AsyncStream<DictationRawBuffer>.makeStream(bufferingPolicy: .unbounded)
    }

    /// Opens the microphone. Throws `StartError.noInput` when there is no input device.
    func start() async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    try self.startLocked()
                    done.resume()
                } catch {
                    done.resume(throwing: error)
                }
            }
        }
    }

    /// Closes the microphone and ends `buffers`. Safe to call twice, from any thread.
    func stop() {
        queue.async { self.stopLocked() }
    }

    // MARK: Queue

    private func startLocked() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw StartError.noInput }
        install(format: format)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw StartError.engine(error)
        }
        running = true
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            self?.queue.async { self?.configurationChanged() }
        }
        log.debug("capture started at \(format.sampleRate, privacy: .public) Hz, \(format.channelCount, privacy: .public) ch")
    }

    private func install(format: AVAudioFormat) {
        let continuation = continuation
        let onLevel = { [weak self] (level: Float) in self?.onLevel?(level) }
        engine.inputNode.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            guard let copy = Self.copy(of: buffer) else { return }
            continuation.yield(DictationRawBuffer(buffer: copy))
            onLevel(Self.level(of: buffer))
        }
    }

    private func configurationChanged() {
        guard running else { return }
        // The engine has stopped itself. Rebuild the tap for whatever the input is now.
        engine.inputNode.removeTap(onBus: 0)
        let format = engine.inputNode.outputFormat(forBus: 0)
        restarts += 1
        guard restarts <= 3, format.sampleRate > 0, format.channelCount > 0 else {
            log.error("capture lost the input (restart \(self.restarts, privacy: .public))")
            stopLocked()
            onFailure?()
            return
        }
        install(format: format)
        engine.prepare()
        do {
            try engine.start()
            log.debug("capture restarted after a configuration change at \(format.sampleRate, privacy: .public) Hz")
        } catch {
            log.error("capture restart failed: \(error.localizedDescription, privacy: .public)")
            stopLocked()
            onFailure?()
        }
    }

    private func stopLocked() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        if running {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            running = false
        }
        continuation.finish()
    }

    // MARK: Buffers

    /// The tap's buffer may be reused once the block returns, so the recogniser gets a copy.
    private static func copy(of buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return nil }
        copy.frameLength = buffer.frameLength
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList))
        let target = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (from, to) in zip(source, target) {
            guard let src = from.mData, let dst = to.mData else { continue }
            memcpy(dst, src, Int(min(from.mDataByteSize, to.mDataByteSize)))
        }
        return copy
    }

    /// RMS of the first channel mapped from -50...0 dBFS onto 0...1, enough for a meter.
    private static func level(of buffer: AVAudioPCMBuffer) -> Float {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return 0 }
        var sum: Float = 0
        if let samples = buffer.floatChannelData?[0] {
            for i in 0..<frames { sum += samples[i] * samples[i] }
        } else if let samples = buffer.int16ChannelData?[0] {
            for i in 0..<frames {
                let v = Float(samples[i]) / Float(Int16.max)
                sum += v * v
            }
        } else {
            return 0
        }
        let rms = (sum / Float(frames)).squareRoot()
        guard rms > 0 else { return 0 }
        return min(1, max(0, (20 * log10(rms) + 50) / 50))
    }
}
