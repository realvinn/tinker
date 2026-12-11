import AudioToolbox
import CoreAudio
import CoreGraphics
import Foundation
import os
import TinkerCore
import TouchBarCore

/// The service's earlier name, kept for `--diagnose` (`AudioSpectrum.canCreateTap()`).
typealias AudioSpectrum = SpectrumService

/// One analysed frame for the visualizers.
struct SpectrumFrame {
    /// Amplitude per FFT bin (512 bins, 46.9 Hz each at 48 kHz), for `spectrumBins`.
    let magnitudes: [Float]
    /// The newest ~10 ms of audio as raw samples (−1…1 at full scale), for the oscilloscope.
    let wave: [Float]
}

enum SpectrumEvent {
    /// Fresh analysis, about 20 per second while live audio flows.
    case frame(SpectrumFrame)
    /// No frames for now: nothing is playing, it's silent, or the bar or the Mac isn't showing.
    case paused
    /// Live capture can't run: System Audio Recording is off, or the chain failed and
    /// is waiting out its retry (`.paused` follows when it comes). Visualizers fall back to their
    /// decorative animation.
    case unavailable
}

/// Live system audio for the Touch Bar visualizers: one tap shared by every `VisualizerItem` and kept
/// across bar reloads, so an edit in the editor no longer tears the tap down and rebuilds it.
///
/// When the capture runs is `SpectrumGate`'s call (TinkerCore, tested on a fake clock); this class
/// carries out its commands and feeds it presence, audio activity and the frame tick. In short, IO
/// runs only while a visualizer is on the bar, the bar can be seen, the Mac isn't saving power,
/// another process is playing and the audio isn't digital silence. Silence stops it after 4 s and
/// keeps the chain for short listens (15 s, 30 s, then every 60 s) that catch an app resuming on a
/// stream it kept open; any other stop destroys the tap and aggregate after 30 s idle.
///
/// The tap is global but leaves out Tinker itself. E3 (macOS 27.0): a global tap hears an app that a
/// per-app `.mutedWhenTapped` tap has muted at its full pre-mute level, so counting Tinker, which
/// re-renders those apps, would show them twice. The bars therefore show what apps play, before
/// Tinker's per-app volume.
///
/// The aggregate asks for 2048-frame IO buffers. E6: a tap-only aggregate accepts them (15…4096), and
/// other clients of the same hardware keep their own size. That is ~23 IO wakeups a second instead of
/// ~94, still a fresh buffer for every 20 Hz frame.
///
/// Real-time safety: the IOProc only folds L+R into `SpectrumRing` (no lock, allocation, logging or
/// retain/release). The FFT runs on the main thread at the frame rate, in `SpectrumAnalyzer`'s
/// preallocated buffers, and is skipped when no new audio arrived.
///
/// Main-actor only. The Core Audio work (building, starting, stopping and destroying the chain, which
/// are synchronous calls into coreaudiod) runs on `SpectrumCapture`'s own queue.
@MainActor
final class SpectrumService {
    static let shared = SpectrumService()

    static let frameInterval: TimeInterval = 1.0 / 20.0

    private static let log = Logger(subsystem: "dev.tinker.app", category: "visualizer")

    private let gate: SpectrumGate
    private let ring = SpectrumRing(capacity: 8192)
    private let analyzer = SpectrumAnalyzer(fftSize: 1024, waveCount: 96)
    private lazy var capture = SpectrumCapture(writer: ring.writer) { [weak self] reason in
        DispatchQueue.main.async { MainActor.assumeIsolated { self?.captureFailed(reason) } }
    }

    private var subscribers: [UInt64: @MainActor (SpectrumEvent) -> Void] = [:]
    private var nextSubscriberID: UInt64 = 0
    private var presenceHandle: CancelHandle?
    private var activityHandle: CancelHandle?
    private var frameTimer: Timer?
    /// `ring.framesWritten` at the last frame tick: a change means the chain delivered.
    private var framesSeen = 0

    private init() {
        gate = SpectrumGate(scheduler: QueueScheduler(queue: .main)) {
            MainActor.assumeIsolated { SpectrumService.checkPermission() }
        }
        gate.perform = { [weak self] command in MainActor.assumeIsolated { self?.perform(command) } }
    }

    /// True if a system-audio tap can be *created*, which needs no permission (only starting capture
    /// prompts), so `--diagnose` can call it without blocking on a dialog.
    nonisolated static func canCreateTap() -> Bool {
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        desc.name = "Tinker tap probe"
        desc.isPrivate = true
        var id = AudioObjectID(0)
        guard AudioHardwareCreateProcessTap(desc, &id) == noErr, id != 0 else { return false }
        AudioHardwareDestroyProcessTap(id)
        return true
    }

    // MARK: - Subscribers

    /// Subscribes a visualizer that is on screen. The handler gets `.unavailable` or `.paused` at
    /// once when that is the state, then every frame and state change. Keep the handle while the
    /// view is visible; cancelling or dropping it (from any thread) releases the capture.
    func subscribe(_ handler: @escaping @MainActor (SpectrumEvent) -> Void) -> CancelHandle {
        nextSubscriberID += 1
        let id = nextSubscriberID
        subscribers[id] = handler
        let token = gate.acquireViewer()     // the first one starts watching, and maybe the IO
        switch gate.status {
        case .unavailable: handler(.unavailable)
        case .paused: handler(.paused)
        case .live: break
        }
        return CancelHandle { [weak self] in
            Self.onMain {
                self?.subscribers[id] = nil
                token.release()
            }
        }
    }

    /// Playback probably just started (the now-playing source flipped to playing). Ends a silence
    /// stop now instead of at the next listen, for players that resume on a stream they kept open.
    func noteLikelyPlayback() { gate.noteLikelyPlayback() }

    private func broadcast(_ event: SpectrumEvent) {
        // By ID, so a subscriber cancelled by an earlier handler isn't called.
        for id in Array(subscribers.keys) { subscribers[id]?(event) }
    }

    // MARK: - Commands

    private func perform(_ command: SpectrumGate.Command) {
        switch command {
        case .watch(true):
            // `checkPermission` reads the System Audio Recording answer from memory; ask TCC once
            // (a ~4 ms round trip, off main), so the next time watching starts it knows. Per-App
            // Audio already asks at launch while it is on.
            DispatchQueue.global(qos: .utility).async { _ = PermissionsManager.lookUpAudioCaptureState() }
            presenceHandle = PresenceMonitor.shared.observe { [weak self] presence in
                self?.gate.setPresence(presence)
            }
            activityHandle = AudioActivityMonitor.shared.observe { [weak self] activity in
                self?.gate.setActivity(activity)
            }
        case .watch(false):
            presenceHandle = nil
            activityHandle = nil
        case .startIO:
            Self.log.info("capture start (listen: \(self.gate.isListening))")
            capture.start()
            framesSeen = ring.framesWritten
            let timer = Timer(timeInterval: Self.frameInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.frame() }
            }
            timer.tolerance = 0.005
            RunLoop.main.add(timer, forMode: .common)
            frameTimer = timer
        case .stopIO(let fate):
            switch fate {
            case .keep: Self.log.info("capture silent: stopping (next listen in \(Int(self.gate.nextListenDelay)) s)")
            case .tearDownWhenIdle: Self.log.info("capture stop")
            case .discard: Self.log.notice("capture delivered no audio after a rebuild: discarding the chain")
            }
            capture.stop(fate)
            frameTimer?.invalidate()
            frameTimer = nil
        case .releaseChain:
            capture.release()
        case .rebuildChain:
            Self.log.notice("capture delivered no audio: rebuilding the chain")
            capture.renew()
        case .status(let status):
            broadcast(status == .unavailable ? .unavailable : .paused)
        }
    }

    private func frame() {
        let written = ring.framesWritten
        let delivered = written != framesSeen
        framesSeen = written
        var peak: Float = delivered ? ring.latestPeak : 0
        if analyzer.analyze(ring) {
            peak = max(peak, analyzer.peak)
            broadcast(.frame(SpectrumFrame(magnitudes: analyzer.magnitudes, wave: analyzer.wave)))
        }
        gate.frame(delivered: delivered, peak: peak)
    }

    private func captureFailed(_ reason: String) {
        if let delay = gate.captureFailed() {
            Self.log.error("capture failed: \(reason, privacy: .public); retrying in \(Int(delay)) s")
        } else {
            Self.log.error("capture failed: \(reason, privacy: .public)")
        }
    }

    /// Whether live capture may try: unless System Audio Recording (TCC's `kTCCServiceAudioCapture`,
    /// what a process tap needs, and what Per-App Audio's prompt and the Permissions page name) is
    /// known to be off. Never asks for anything itself: when it hasn't been asked yet, the first
    /// `AudioDeviceStart` on the tap raises the System Audio Recording prompt, whose usage string
    /// names the visualizer. It used to require Screen Recording and ask for it, the broadest
    /// screen permission, with Always On Top's wording, and stayed decorative for anyone who had
    /// allowed only System Audio Recording; a Screen Recording grant still counts as a yes. A
    /// denied tap delivers silence rather than failing, which the gate's no-audio discard covers.
    private static func checkPermission() -> Bool {
        if CGPreflightScreenCaptureAccess() || PermissionsManager.audioCaptureAccess() != .denied { return true }
        log.notice("System Audio Recording is off: decorative visualizer")
        return false
    }

    private nonisolated static func onMain(_ body: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(body)
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated(body) }
        }
    }
}

/// The Core Audio half of `SpectrumService`: global tap (minus Tinker) → private aggregate → IOProc.
/// Every call hops onto `queue`, so the synchronous coreaudiod round trips never block the main
/// thread. What happens to the chain when the IO stops is the gate's `ChainFate`: kept for a listen,
/// destroyed after `idleTeardown` unless a start reuses it first, or destroyed now. It is rebuilt when
/// the default output device changes or coreaudiod restarts.
private final class SpectrumCapture: @unchecked Sendable {
    static let idleTeardown: TimeInterval = 30
    static let bufferFrames: UInt32 = 2048

    private let queue = DispatchQueue(label: "dev.tinker.app.spectrum", qos: .userInitiated)
    private let log = Logger(subsystem: "dev.tinker.app", category: "visualizer")
    /// The IOProc's client data, allocated once and never moved.
    private let context: UnsafeMutablePointer<CaptureContext>
    private let onFailure: @Sendable (String) -> Void

    private var tapID = AudioObjectID(0)
    private var aggregateID = AudioObjectID(0)
    private var procID: AudioDeviceIOProcID?
    private var running = false
    private var wanted = false
    private var teardown: DispatchWorkItem?
    private var listeners: [HALListener] = []

    init(writer: SpectrumRing.Writer, onFailure: @escaping @Sendable (String) -> Void) {
        context = .allocate(capacity: 1)
        context.initialize(to: CaptureContext(
            writer: writer, buffersOffset: MemoryLayout<AudioBufferList>.offset(of: \.mBuffers) ?? 8))
        self.onFailure = onFailure
    }

    deinit {
        destroy()
        context.deinitialize(count: 1)
        context.deallocate()
    }

    func start() { queue.async { self.wanted = true; self.run() } }

    func stop(_ fate: SpectrumGate.ChainFate) {
        queue.async {
            self.wanted = false
            self.halt()
            switch fate {
            case .keep: self.cancelTeardown()
            case .tearDownWhenIdle: self.armTeardown()
            case .discard: self.destroy()
            }
        }
    }

    /// A chain kept by `stop(.keep)` is no longer needed: destroy it after `idleTeardown`.
    func release() { queue.async { if !self.wanted { self.armTeardown() } } }

    /// Destroys the chain and, if the IO is wanted, starts a fresh one.
    func renew() {
        queue.async {
            self.destroy()
            if self.wanted { self.run() }
        }
    }

    // MARK: on `queue`

    private func run() {
        cancelTeardown()
        guard !running else { return }
        if procID == nil {
            if let failure = build() {
                destroy()
                wanted = false
                onFailure(failure)
                return
            }
        }
        guard let procID else { return }
        let status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else {
            destroy()
            wanted = false
            onFailure("AudioDeviceStart \(HAL.fourCC(UInt32(bitPattern: status)))")
            return
        }
        running = true
    }

    private func halt() {
        if running, let procID { AudioDeviceStop(aggregateID, procID) }
        running = false
    }

    private func armTeardown() {
        guard procID != nil, teardown == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.wanted else { return }
            self.teardown = nil
            self.destroy()
        }
        teardown = work
        queue.asyncAfter(deadline: .now() + Self.idleTeardown, execute: work)
    }

    private func cancelTeardown() {
        teardown?.cancel()
        teardown = nil
    }

    /// Builds the chain. Returns what failed, or nil.
    private func build() -> String? {
        // Everything but Tinker (see E3 in SpectrumService). Tinker has talked to the HAL by now, so
        // its process object exists; if not, nothing is excluded until the next rebuild.
        let ownObject = Self.processObject(for: getpid())
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: ownObject == 0 ? [] : [ownObject])
        desc.name = "Tinker Visualizer"
        desc.isPrivate = true
        var status = AudioHardwareCreateProcessTap(desc, &tapID)
        guard status == noErr, tapID != 0 else { return "tap \(HAL.fourCC(UInt32(bitPattern: status)))" }

        guard let format = HAL.read(AudioStreamBasicDescription.self, tapID, HAL.address(kAudioTapPropertyFormat)),
              format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32 else {
            return "tap format is not Float32"
        }
        guard let tapUID = HAL.readString(tapID, HAL.address(kAudioTapPropertyUID)) else { return "tap UID" }

        let dict: [String: Any] = [
            kAudioAggregateDeviceNameKey as String: "Tinker Visualizer",
            kAudioAggregateDeviceUIDKey as String: "dev.tinker.touchbar.viz.\(getpid()).\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey as String: true,
            kAudioAggregateDeviceIsStackedKey as String: false,
            kAudioAggregateDeviceTapAutoStartKey as String: true,
            kAudioAggregateDeviceTapListKey as String: [[kAudioSubTapUIDKey as String: tapUID]],
        ]
        status = AudioHardwareCreateAggregateDevice(dict as CFDictionary, &aggregateID)
        guard status == noErr, aggregateID != 0 else { return "aggregate \(HAL.fourCC(UInt32(bitPattern: status)))" }
        setBufferFrames()

        // A C function, not a block: a Swift closure bridged to a block is retained and released by
        // its invoke thunk on every cycle. This one captures nothing and reads plain values through
        // its client data, so the IO thread sees no reference counting at all.
        status = AudioDeviceCreateIOProcID(aggregateID, { _, _, inData, _, _, _, clientData in
            if let clientData { foldToMono(inData, clientData.assumingMemoryBound(to: CaptureContext.self)) }
            return noErr
        }, context, &procID)
        guard status == noErr, procID != nil else { return "IOProc \(HAL.fourCC(UInt32(bitPattern: status)))" }
        listen()
        log.info("chain built: tap \(self.tapID) aggregate \(self.aggregateID), excluding object \(ownObject)")
        return nil
    }

    /// Fewer, larger IO cycles (E6), clamped to what the aggregate allows. A refusal just leaves the
    /// default size: the analysis runs at the frame rate either way.
    private func setBufferFrames() {
        var frames = Self.bufferFrames
        if let range = HAL.read(AudioValueRange.self, aggregateID, HAL.address(kAudioDevicePropertyBufferFrameSizeRange)) {
            frames = UInt32(min(max(Double(frames), range.mMinimum), range.mMaximum))
        }
        var address = HAL.address(kAudioDevicePropertyBufferFrameSize)
        let status = AudioObjectSetPropertyData(aggregateID, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &frames)
        if status != noErr { log.notice("buffer size \(frames) refused: \(HAL.fourCC(UInt32(bitPattern: status)))") }
    }

    /// Rebuild when the output device changes or coreaudiod restarts: a stale chain goes quiet.
    private func listen() {
        guard listeners.isEmpty else { return }
        let rebuild: HALListener.Handler = { [weak self] _ in self?.rebuild() }
        listeners = [
            try? HALListener.defaultOutputDevice(queue: queue, handler: rebuild),
            try? HALListener.serviceRestarted(queue: queue, handler: rebuild),
        ].compactMap { $0 }
    }

    private func rebuild() {
        guard procID != nil else { return }
        let restart = running && wanted
        log.info("output device changed or coreaudiod restarted: \(restart ? "rebuilding" : "dropping", privacy: .public) the chain")
        destroy()
        if restart { run() }
    }

    private func destroy() {
        cancelTeardown()
        listeners.forEach { $0.cancel() }
        listeners = []
        if let procID {
            if running { AudioDeviceStop(aggregateID, procID) }
            AudioDeviceDestroyIOProcID(aggregateID, procID)
            self.procID = nil
        }
        running = false
        if aggregateID != 0 { AudioHardwareDestroyAggregateDevice(aggregateID); aggregateID = 0 }
        if tapID != 0 { AudioHardwareDestroyProcessTap(tapID); tapID = 0 }
    }

    private static func processObject(for pid: pid_t) -> AudioObjectID {
        var address = HAL.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = pid
        var object = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(HAL.systemObject, &address, UInt32(MemoryLayout<pid_t>.size),
                                                &pid, &size, &object)
        return status == noErr ? object : 0
    }
}

/// What the IOProc reads through its client data: plain values, no references.
private struct CaptureContext {
    let writer: SpectrumRing.Writer
    /// Where `mBuffers` starts inside an `AudioBufferList` (a C struct, so this is fixed).
    let buffersOffset: Int
}

/// The IOProc body: fold the tap's Float32 buffer (interleaved stereo in practice) to mono. The buffer
/// list is walked with pointer arithmetic rather than `UnsafeMutableAudioBufferListPointer`, whose
/// resilient overlay calls (metadata accessor, `_read` coroutine) have no place on the IO thread.
private func foldToMono(_ inData: UnsafePointer<AudioBufferList>, _ context: UnsafePointer<CaptureContext>) {
    let count = Int(inData.pointee.mNumberBuffers)
    guard count > 0 else { return }
    let buffers = (UnsafeRawPointer(inData) + context.pointee.buffersOffset).assumingMemoryBound(to: AudioBuffer.self)
    guard let data = buffers[0].mData else { return }
    let channels = Int(buffers[0].mNumberChannels)
    let bytes = Int(buffers[0].mDataByteSize)
    let left = UnsafePointer(data.assumingMemoryBound(to: Float.self))
    if channels == 1, count > 1, let right = buffers[1].mData {
        context.pointee.writer.write(left: left, right: UnsafePointer(right.assumingMemoryBound(to: Float.self)),
                                     frames: bytes / MemoryLayout<Float>.size)
    } else if channels > 0 {
        context.pointee.writer.write(interleaved: left, frames: bytes / (MemoryLayout<Float>.size * channels),
                                     channels: channels)
    }
}
