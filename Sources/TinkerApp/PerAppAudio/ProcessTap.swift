import CoreAudio
import AudioToolbox
import Foundation
import Synchronization
import TinkerCore

/// Everything one tap's IOProc reads or writes, and the only thing it touches.
///
/// The control side (the engine's queue) and the audio thread share it through atomics alone:
/// no lock, no allocation, no Objective-C, no weak reference and no Swift ARC traffic on the audio
/// thread. The IOProc gets it as an unretained client-data pointer; `ProcessTap` holds the strong
/// reference and hands it to the teardown with the IOProc, so it outlives every render.
///
/// Floats travel as their bit patterns in `Atomic<UInt32>`. Every access is relaxed: each value
/// is independent, and a render that sees a new gain one cycle late is still correct.
final class RenderState {
    /// The tap's own channel count (`kAudioTapPropertyFormat`), set before the IOProc starts.
    /// The render uses it to tell the tap's input buffer from the output device's own inputs.
    let tapChannels = Atomic<Int>(0)

    private let gainBits = Atomic<UInt32>(Float(1).bitPattern)
    private let mutedFlag = Atomic<Bool>(false)
    private let deviceGainBits = Atomic<UInt32>(Float(1).bitPattern)
    private let faderBits = Atomic<UInt32>(Float(1).bitPattern)

    /// IOProc cycles so far. It only grows while the aggregate's IO actually runs, so the engine
    /// uses it to tell that a new tap is live (before retiring the one it replaces) and that a
    /// running tap hasn't stalled.
    let callCount = Atomic<UInt64>(0)
    /// Host time (`mach_absolute_time` ticks) of the last cycle whose tap buffer held anything
    /// other than digital silence. 0 until the first one.
    let lastSignalHostTime = Atomic<UInt64>(0)

    /// While set, the render keeps the tap's peak level in `peakBits` (the mixer is open).
    let meterEnabled = Atomic<Bool>(false)
    /// The app's peak level since the last `takePeak()`, as a Float bit pattern. Non-negative
    /// floats order like their bit patterns, so an atomic integer max keeps the loudest.
    private let peakBits = Atomic<UInt32>(0)
    /// The limiter's per-frame release factor for the IO's sample rate, set before IO starts.
    private let limiterCoefficientBits = Atomic<UInt32>(Float(0).bitPattern)
    /// The output device's preferred stereo pair, 0-based across all its output channels; -1
    /// while unknown (the render then uses the first two). Read off the IO thread, at build and
    /// when the device's speaker configuration changes (`AudioRender.stereoPair`). Both sides in
    /// one word (`AudioRender.packPair`): a change lands whole between two cycles.
    private let stereoPairBits = Atomic<UInt64>(AudioRender.packPair(left: -1, right: -1))

    // Owned by the audio thread; atomics only so that reading them costs no exclusivity check.
    /// The gain the last buffer ended on: the next buffer ramps from here.
    private let currentGainBits: Atomic<UInt32>
    private let cachedTapIndex = Atomic<Int>(-1)
    /// The limiter's gain reduction in force (0: none), carried from buffer to buffer.
    private let limiterReductionBits = Atomic<UInt32>(Float(0).bitPattern)

    /// `initialGain` is where the first buffer's ramp starts. The level the listener last heard
    /// is the smooth choice: 1 for an app that was playing untouched, 0 for a replacement that
    /// must come in silent.
    init(initialGain: Float) {
        currentGainBits = Atomic(initialGain.bitPattern)
    }

    /// The app's volume (0…2; above 1 goes through the limiter).
    var gain: Float {
        get { Float(bitPattern: gainBits.load(ordering: .relaxed)) }
        set { gainBits.store(newValue.bitPattern, ordering: .relaxed) }
    }
    var muted: Bool {
        get { mutedFlag.load(ordering: .relaxed) }
        set { mutedFlag.store(newValue, ordering: .relaxed) }
    }
    /// Software volume of the device this tap renders to, for devices Core Audio won't let us
    /// set a real volume on. 1 for everything else.
    var deviceGain: Float {
        get { Float(bitPattern: deviceGainBits.load(ordering: .relaxed)) }
        set { deviceGainBits.store(newValue.bitPattern, ordering: .relaxed) }
    }
    /// The engine's own multiplier for handing over between two taps on one app: a replacement
    /// is built at 0 and the swap moves both faders at once, so each ramps across one buffer.
    var fader: Float {
        get { Float(bitPattern: faderBits.load(ordering: .relaxed)) }
        set { faderBits.store(newValue.bitPattern, ordering: .relaxed) }
    }

    /// The gain the render is heading for right now.
    var targetGain: Float { muted ? 0 : gain * deviceGain * fader }

    /// Where the next buffer's ramp starts, and the limiter fully released. Only while the IO is
    /// stopped: the audio thread owns both while it runs. An IO start after the app's own output
    /// was muted (a persistent tap) ramps up from 0, so joining a sound mid-waveform can't click.
    func resetRamp(from gain: Float) {
        currentGainBits.store(gain.bitPattern, ordering: .relaxed)
        limiterReductionBits.store(Float(0).bitPattern, ordering: .relaxed)
    }

    /// The IO's sample rate, for the limiter's release. Set before IO starts.
    func setSampleRate(_ rate: Double) {
        limiterCoefficientBits.store(Limiter.coefficient(sampleRate: rate).bitPattern, ordering: .relaxed)
    }

    /// The device's preferred stereo pair, 0-based (`caDevicePreferredStereoPair`); nil for none.
    func setStereoPair(_ pair: (left: Int, right: Int)?) {
        stereoPairBits.store(AudioRender.packPair(left: pair?.left ?? -1, right: pair?.right ?? -1),
                             ordering: .relaxed)
    }

    /// The loudest sample the tap delivered since the last call (0…, before any gain), and start
    /// over. Meaningful only while `meterEnabled`.
    func takePeak() -> Float {
        Float(bitPattern: peakBits.exchange(0, ordering: .relaxed))
    }

    /// One IO cycle: find the tap among the aggregate's inputs and re-render it × gain into
    /// every output buffer (the app itself is muted by the tap). Runs on the HAL's IO thread.
    @inline(__always)
    func render(input: UnsafePointer<AudioBufferList>,
                inputTime: UnsafePointer<AudioTimeStamp>,
                output: UnsafeMutablePointer<AudioBufferList>) {
        callCount.wrappingAdd(1, ordering: .relaxed)
        let target = targetGain
        let start = Float(bitPattern: currentGainBits.load(ordering: .relaxed))
        currentGainBits.store(target.bitPattern, ordering: .relaxed)

        let inBuffers = AudioBuffers(input)
        let outBuffers = AudioBuffers(output)
        // Find the tap among the aggregate's input buffers. An output device that also records
        // (USB headset, display with audio) contributes its own input streams first, so neither
        // "buffer 0" nor "every buffer" is the app: one is the microphone.
        guard let tapIndex = AudioRender.tapBufferIndex(inBuffers,
                                                        tapChannels: tapChannels.load(ordering: .relaxed),
                                                        cached: cachedTapIndex.load(ordering: .relaxed)),
              let inData = inBuffers[tapIndex].mData else {
            Self.silence(outBuffers)
            return
        }
        cachedTapIndex.store(tapIndex, ordering: .relaxed)
        let tapBuffer = inBuffers[tapIndex]
        let inChannels = Int(tapBuffer.mNumberChannels)
        let inSamples = UnsafePointer(inData.assumingMemoryBound(to: Float.self))
        let inFloats = Int(tapBuffer.mDataByteSize) / MemoryLayout<Float>.size

        let signal: Bool
        if meterEnabled.load(ordering: .relaxed) {
            let peak = AudioRender.peak(inSamples, count: inFloats)
            signal = peak > 0
            if signal && peak.isFinite { peakBits.max(peak.bitPattern, ordering: .relaxed) }
        } else {
            signal = AudioRender.hasSignal(inSamples, count: inFloats)
        }
        if signal {
            let time = inputTime.pointee
            let host = time.mFlags.contains(.hostTimeValid) && time.mHostTime != 0
                ? time.mHostTime : mach_absolute_time()
            lastSignalHostTime.store(host, ordering: .relaxed)
        }

        // The tap is a stereo mixdown but the output device is whatever the user routed to (an
        // 8-channel HDMI receiver, an interface whose speakers sit on outputs 3–4, a mono
        // headset), so the mix goes to the device's preferred stereo pair, stepped in frames,
        // never in raw floats, with every other channel silent (AudioRender.renderPair). Output
        // buffers are fed from the tap, never from the positionally matching input.
        let inFrames = inChannels > 0 ? inFloats / inChannels : 0
        var limiter = Limiter(reduction: Float(bitPattern: limiterReductionBits.load(ordering: .relaxed)),
                              releaseCoefficient: Float(bitPattern: limiterCoefficientBits.load(ordering: .relaxed)))
        let pair = AudioRender.unpackPair(stereoPairBits.load(ordering: .relaxed))
        AudioRender.renderPair(input: inSamples, inChannels: inChannels, inFrames: inFrames,
                               outputs: outBuffers, left: pair.left, right: pair.right,
                               startGain: start, endGain: target, limiter: &limiter)
        limiterReductionBits.store(limiter.reduction.bitPattern, ordering: .relaxed)
    }

    @inline(__always)
    private static func silence(_ buffers: AudioBuffers) {
        var idx = 0
        let count = buffers.count
        while idx < count {
            let buffer = buffers[idx]
            if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
            idx += 1
        }
    }
}

/// The IOProc. `clientData` is the tap's `RenderState`, borrowed without a retain.
private let renderIOProc: AudioDeviceIOProc = { _, _, inInputData, inInputTime, outOutputData, _, clientData in
    guard let clientData else { return noErr }
    Unmanaged<RenderState>.fromOpaque(clientData)._withUnsafeGuaranteedRef {
        $0.render(input: inInputData, inputTime: inInputTime, output: outOutputData)
    }
    return noErr
}

/// One app's tap (all its processes, mixed to stereo) wrapped in a private aggregate device with
/// an IOProc. The tap mutes the app's normal output, and the IOProc re-renders the captured audio
/// (× gain) to the aggregate's output device, giving per-app volume, mute and routing.
///
/// **Persistent.** A controlled app keeps its tap (and aggregate) for as long as it runs, not just
/// while it plays; only the IO starts and stops with its playback. Experiment E1 (macOS 27.0,
/// coreaudiod's AddMuter/RemoveMuter log): a `.muted` tap mutes its processes from the moment
/// it joins an aggregate until the aggregate is destroyed, *whether or not our IO runs*, while a
/// `.mutedWhenTapped` tap mutes only while our IO reads it. So an idle app's next sound is
/// silent until our IO is up (about 30 ms, measured) instead of escaping at full volume, and an
/// idle tap costs no thread, no sleep assertion and no measurable coreaudiod CPU.
///
/// **Mute modes.** `.always` (`.muted`) is the persistent form. A tap built while the app is
/// already playing uses `.whileReading` (`.mutedWhenTapped`) instead: its mute begins with our
/// first read, so taking control of a playing app has no gap, where `.muted` would silence it
/// from the aggregate's creation until our IO starts. The engine swaps it for an `.always` tap the
/// next time the app goes quiet. (Switching a running tap's mode in place was measured to unmute
/// the app for 6 ms, so it isn't done.) The difference that matters when things go wrong: if our
/// IO stops or wedges while Tinker is still running, a `.whileReading` app becomes audible again
/// on its own device, while an `.always` app stays silent until the tap is destroyed; the
/// engine's health check drops a stalled tap for that reason. A crash restores the app either
/// way: a private tap dies with its process.
///
/// Built and torn down on the engine's control queue. Teardown is split, because the two halves
/// have different urgency: `stopIO()` right away (a `.whileReading` app's own output comes back
/// the moment our IO stops), then `destroy()` hands the IOProc, aggregate and tap to a small
/// background pool, since destroying a wedged tap can block for a long time.
final class ProcessTap {
    enum MuteMode {
        /// `.mutedWhenTapped`: muted only while our IO runs.
        case whileReading
        /// `.muted`: muted for as long as the tap is in its aggregate.
        case always
    }

    /// The HAL process objects the tap mixes: every process of the app Core Audio knows.
    private(set) var processObjects: [AudioObjectID]
    /// The device UID this tap renders to. The engine resolved it (route, the app's own device,
    /// or the default) before building, so it is exactly where the audio goes.
    let outputUID: String
    let muteMode: MuteMode
    /// Live gains, mute and counters, shared with the IOProc.
    let state: RenderState

    private var description: CATapDescription?
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    /// Tap, aggregate and IOProc exist: the app is muted (`.always`) or ready to be.
    private(set) var isBuilt = false
    /// Our IO is running.
    private(set) var isRunning = false
    /// How the last `build()` or `startIO()` ended, for the mixer's permission notice: a failing
    /// call's stage and OSStatus, or `.started` when every step so far went through. Nil when
    /// that call made no attempt, or failed somewhere no OSStatus says why (no format, no UID).
    private(set) var startReport: TapStartReport?

    init(processObjects: [AudioObjectID], outputUID: String, muteMode: MuteMode, initialGain: Float) {
        self.processObjects = processObjects
        self.outputUID = outputUID
        self.muteMode = muteMode
        self.state = RenderState(initialGain: initialGain)
    }

    /// The aggregate's UID prefix. Private aggregates are visible to the process that made them,
    /// so the device list filters this prefix out: they are never routing targets. The mixer's
    /// device watcher filters the same prefix (`AudioRouting.isTapAggregate`).
    static let aggregateUIDPrefix = AudioRouting.tapAggregateUIDPrefix

    /// Builds the tap, the aggregate and the IOProc, without starting IO. From here on an
    /// `.always` tap keeps the app muted. False (with everything undone) on any failure.
    func build() -> Bool {
        startReport = nil
        guard !isBuilt else { return true }
        let desc = CATapDescription(stereoMixdownOfProcesses: processObjects)
        desc.isPrivate = true
        desc.muteBehavior = muteMode == .always ? .muted : .mutedWhenTapped

        var newTap = AudioObjectID(kAudioObjectUnknown)
        let createStatus = AudioHardwareCreateProcessTap(desc, &newTap)
        guard createStatus == noErr else {
            // The most common failure is the TCC "System Audio Recording" denial, which
            // only ever prompts implicitly here — log it so a failed build is diagnosable.
            audioLog.error("AudioHardwareCreateProcessTap failed (osstatus \(createStatus, privacy: .public))")
            startReport = TapStartReport(stage: .createTap, status: createStatus)
            return false
        }
        tapID = newTap
        description = desc
        // The render needs the tap's channel count to tell its buffer from the output device's
        // own inputs. Without it every cycle would render silence while the tap keeps the app
        // muted, so an unknown format fails the build.
        let format = caTapStreamFormat(tapID)
        let tapChannels = Int(format?.mChannelsPerFrame ?? 0)
        guard tapChannels > 0, let tapUID = caTapUID(tapID) else {
            audioLog.error("process tap has no readable format")
            teardownNow(); return false
        }
        state.tapChannels.store(tapChannels, ordering: .relaxed)

        // No `TapAutoStart`: our IO starts only when the engine says so (the app is playing). With
        // it, AudioDeviceStart on an idle app arms the IO to begin at the app's first audio but
        // never stops it again, and leaves an IO thread parked meanwhile (measured).
        let aggUID = Self.aggregateUIDPrefix + desc.uuid.uuidString
        let aggDict: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Tinker-Tap",
            kAudioAggregateDeviceUIDKey: aggUID,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: tapUID,
                kAudioSubTapDriftCompensationKey: true,
            ]],
        ]
        var newAgg = AudioObjectID(0)
        let aggStatus = AudioHardwareCreateAggregateDevice(aggDict as CFDictionary, &newAgg)
        guard aggStatus == noErr else {
            audioLog.error("AudioHardwareCreateAggregateDevice failed (osstatus \(aggStatus, privacy: .public))")
            startReport = TapStartReport(stage: .createAggregate, status: aggStatus)
            teardownNow(); return false
        }
        aggregateID = newAgg
        // The input layout must carry a buffer of the tap's width, or the render could never
        // find the app. (An unreadable layout isn't fatal: the render searches every cycle.)
        if let inputs = caStreamChannelCounts(aggregateID, scope: kAudioObjectPropertyScopeInput),
           !inputs.contains(tapChannels) {
            audioLog.error("tap aggregate has no \(tapChannels, privacy: .public)-channel input (layout \(inputs, privacy: .public))")
            teardownNow(); return false
        }
        // The limiter's release is in frames: it needs the rate the IO will run at.
        state.setSampleRate(caDeviceNominalSampleRate(aggregateID) ?? format?.mSampleRate ?? 48_000)

        // The C function-pointer form, called directly on the HAL's IO thread. The block form
        // costs a retain and release of the closure context per cycle (its invoke thunk), and a
        // block queue adds a dispatch_sync per cycle. The client data is `state`, unretained:
        // this tap owns it until the IOProc is destroyed.
        var procID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcID(aggregateID, renderIOProc,
                                                   Unmanaged.passUnretained(state).toOpaque(), &procID)
        guard procStatus == noErr, let procID else {
            audioLog.error("AudioDeviceCreateIOProcID failed (osstatus \(procStatus, privacy: .public))")
            startReport = TapStartReport(stage: .createIOProc, status: procStatus)
            teardownNow(); return false
        }
        ioProcID = procID
        isBuilt = true
        // Tap creation is the step the permission gates, so a build that got through clears an
        // older failure even before the app plays.
        startReport = .started
        return true
    }

    /// Start the IO: the app's audio re-renders from the next cycle. Set the state's gains first.
    @discardableResult
    func startIO() -> Bool {
        startReport = nil
        guard isBuilt, !isRunning, let ioProcID else { return isRunning }
        keepOnlyTheTapsInputOn(ioProcID)
        let status = AudioDeviceStart(aggregateID, ioProcID)
        guard status == noErr else {
            audioLog.error("AudioDeviceStart failed (osstatus \(status, privacy: .public))")
            startReport = TapStartReport(stage: .startDevice, status: status)
            return false
        }
        isRunning = true
        startReport = .started
        return true
    }

    /// Marks every input stream but the tap's unused by our IOProc
    /// (`kAudioDevicePropertyIOProcStreamUsage`, input scope), before each start. The aggregate's
    /// sub-device is the output device, and when that device also records (AirPods and other
    /// headsets, a USB headset, a display with a microphone) its inputs are streams of the
    /// aggregate too. Left on, starting the IO started that microphone for every controlled app
    /// that played: the mic-in-use indicator for Tinker, a Bluetooth headset dropping to its call
    /// profile, and mic samples reaching the IOProc for nothing. Marked off, the HAL hands the
    /// IOProc NULL buffers for them, which the render already skips (it finds the tap by its
    /// width). Re-applied on every start, because a stream-layout change resets the usage.
    /// Failing changes nothing: the IO runs with every stream on, as before.
    private func keepOnlyTheTapsInputOn(_ ioProcID: AudioDeviceIOProcID) {
        let tapChannels = state.tapChannels.load(ordering: .relaxed)
        guard let channels = caStreamChannelCounts(aggregateID, scope: kAudioObjectPropertyScopeInput),
              let usage = AudioRender.inputStreamUsage(streamChannels: channels, tapChannels: tapChannels)
        else { return }
        var address = HAL.address(kAudioDevicePropertyIOProcStreamUsage, scope: kAudioObjectPropertyScopeInput)
        let flagsOffset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn) ?? 12
        var size = UInt32(flagsOffset + MemoryLayout<UInt32>.stride * usage.count)
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size),
                                                   alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment)
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: Int(size))
        let header = raw.assumingMemoryBound(to: AudioHardwareIOProcStreamUsage.self)
        // The property is qualified by the IOProc: the HAL reads mIOProc from the buffer first.
        header.pointee.mIOProc = unsafeBitCast(ioProcID, to: UnsafeMutableRawPointer.self)
        let getStatus = AudioObjectGetPropertyData(aggregateID, &address, 0, nil, &size, raw)
        guard getStatus == noErr, Int(header.pointee.mNumberStreams) == usage.count else {
            audioLog.error("reading the tap IOProc's stream usage failed (osstatus \(getStatus, privacy: .public), \(header.pointee.mNumberStreams, privacy: .public) streams for layout \(channels, privacy: .public))")
            return
        }
        let flags = (raw + flagsOffset).assumingMemoryBound(to: UInt32.self)
        for (index, on) in usage.enumerated() { flags[index] = on ? 1 : 0 }
        let setStatus = AudioObjectSetPropertyData(aggregateID, &address, 0, nil, size, raw)
        if setStatus != noErr {
            audioLog.error("keeping only the tap's input on failed (osstatus \(setStatus, privacy: .public), layout \(channels, privacy: .public))")
        } else if usage.count > 1 {
            audioLog.info("the output device's own inputs are off for this tap (layout \(channels, privacy: .public))")
        } else {
            audioLog.debug("input stream usage set: the tap's stream only (layout \(channels, privacy: .public))")
        }
    }

    /// Stop the IO now. Idempotent. A `.whileReading` app's own output comes back as soon as this
    /// returns; an `.always` app stays muted.
    func stopIO() {
        guard isRunning, let ioProcID else { return }
        isRunning = false
        AudioDeviceStop(aggregateID, ioProcID)
    }

    /// Change which processes the tap mixes, in place: a helper that appeared or went away. The
    /// IO keeps running and the processes that stay are never unmuted (measured: only the added
    /// or removed process's mute changes). False if the HAL refused; rebuild then.
    func setProcesses(_ objects: [AudioObjectID]) -> Bool {
        guard isBuilt, let description else { return false }
        guard Set(objects) != Set(processObjects) else { return true }
        let previous = description.processes
        description.processes = objects
        var address = HAL.address(kAudioTapPropertyDescription)
        var ref: CATapDescription? = description
        let status = withUnsafeMutablePointer(to: &ref) {
            AudioObjectSetPropertyData(tapID, &address, 0, nil, UInt32(MemoryLayout<CATapDescription?>.size), $0)
        }
        guard status == noErr else {
            audioLog.error("updating a tap's process list failed (osstatus \(status, privacy: .public))")
            description.processes = previous
            return false
        }
        processObjects = objects
        return true
    }

    /// Stop the IO and destroy the IOProc, aggregate and tap, on the teardown pool. Forgets every
    /// ID at once, so a second call does nothing.
    ///
    /// The order follows the mute, so the app is never muted with nothing rendering it:
    /// - `.whileReading`: the IO stops here, now; the app is audible again the moment it does.
    /// - `.always`: the app stays muted until its tap is gone, so the tap goes first, on the pool,
    ///   while our IO still renders the app; then the IO stops (a destroyed tap only feeds it
    ///   silence) and the rest is destroyed. Measured mid-playback: stopping first left the app
    ///   muted and unrendered for 10-12 ms (also with the aggregate destroyed first); tap first,
    ///   the mute lifted 9 ms before our IO stopped.
    func destroy() {
        if muteMode == .whileReading { stopIO() }
        let objects = (tap: tapID, aggregate: aggregateID, ioProc: ioProcID, state: state, running: isRunning)
        isRunning = false
        forget()
        guard objects.tap != kAudioObjectUnknown || objects.aggregate != kAudioObjectUnknown else { return }
        Self.teardownPool.addOperation {
            if objects.tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(objects.tap) }
            if objects.running, let ioProc = objects.ioProc { AudioDeviceStop(objects.aggregate, ioProc) }
            Self.destroy(tap: kAudioObjectUnknown, aggregate: objects.aggregate, ioProc: objects.ioProc)
            // The IOProc's client data points at `state` unretained. This closure holds it until
            // the IOProc is gone, so no late cycle can see it freed.
            withExtendedLifetime(objects.state) {}
        }
    }

    /// coreaudiod restarted: every ID this tap holds is stale, and calling the HAL on a stale
    /// tap can hang. Forget them without touching the HAL.
    ///
    /// The IOProc can no longer be destroyed, so nothing proves it will never be called again.
    /// Its client data must stay valid: the render state is deliberately leaked (a few hundred
    /// bytes per tap per restart) rather than freed under a pointer the HAL still holds.
    func abandon() {
        if ioProcID != nil { _ = Unmanaged.passRetained(state) }
        isRunning = false
        forget()
    }

    /// Stop and destroy synchronously on the calling thread: only for a build() that failed
    /// halfway, when nothing is running yet and the objects were just made.
    private func teardownNow() {
        stopIO()
        Self.destroy(tap: tapID, aggregate: aggregateID, ioProc: ioProcID)
        forget()
    }

    private func forget() {
        ioProcID = nil
        aggregateID = kAudioObjectUnknown
        tapID = kAudioObjectUnknown
        description = nil
        isBuilt = false
    }

    /// A safety net: every engine path stops and destroys a tap before dropping it.
    deinit { destroy() }

    private static func destroy(tap: AudioObjectID, aggregate: AudioObjectID, ioProc: AudioDeviceIOProcID?) {
        if let ioProc, aggregate != kAudioObjectUnknown { AudioDeviceDestroyIOProcID(aggregate, ioProc) }
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
    }

    /// Destroying a tap is a round trip into coreaudiod that has been seen to hang for a wedged
    /// one. A few at a time on their own threads, so neither the engine queue nor main waits on it.
    private static let teardownPool: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "dev.tinker.app.tap-teardown"
        queue.maxConcurrentOperationCount = 3
        queue.qualityOfService = .utility
        return queue
    }()
}
