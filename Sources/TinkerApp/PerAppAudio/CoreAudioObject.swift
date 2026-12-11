import CoreAudio
import Foundation
import os
import TinkerCore

/// Per-app audio's log (engine, taps, mixer devices). `os.Logger` with public fields, not `NSLog`:
/// on macOS 27 an `NSLog` line reaches the unified log only as `<private>`, which hid every one of
/// these from Console and `log show`. Keys, device UIDs and OSStatus codes carry nothing personal.
let audioLog = Logger(subsystem: "dev.tinker.app", category: "audio")

/// Thin reads over the Core Audio HAL property API for per-app audio, built on `HAL`
/// (Support/HALListener.swift). Every one is a synchronous round trip into coreaudiod: call them
/// off the main thread where you can. Each returns nil / empty / false on any failure, because an
/// object can vanish between two calls (a process exits, AirPods walk out of range).

// MARK: - Processes

/// nil when the read failed, which is not the same as no processes.
func caProcessObjectList() -> [AudioObjectID]? {
    HAL.readArray(AudioObjectID.self, HAL.systemObject, HAL.address(kAudioHardwarePropertyProcessObjectList))
}

func caReadPID(_ processObject: AudioObjectID) -> pid_t? {
    HAL.read(pid_t.self, processObject, HAL.address(kAudioProcessPropertyPID))
}

/// Core Audio's bundle ID for the process itself (helpers keep their own). nil when it has none.
func caProcessBundleID(_ processObject: AudioObjectID) -> String? {
    guard let id = HAL.readString(processObject, HAL.address(kAudioProcessPropertyBundleID)), !id.isEmpty
    else { return nil }
    return id
}

func caIsProcessRunningOutput(_ processObject: AudioObjectID) -> Bool {
    (HAL.read(UInt32.self, processObject, HAL.address(kAudioProcessPropertyIsRunningOutput)) ?? 0) != 0
}

/// The devices the process is doing output on right now, in the HAL's order. Empty while it
/// plays nothing. A tapped app still reports its own device here, not our aggregate.
func caProcessOutputDevices(_ processObject: AudioObjectID) -> [AudioObjectID] {
    HAL.readArray(AudioObjectID.self, processObject,
                  HAL.address(kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeOutput)) ?? []
}

// MARK: - Taps

func caTapUID(_ tap: AudioObjectID) -> String? {
    HAL.readString(tap, HAL.address(kAudioTapPropertyUID))
}

func caTapStreamFormat(_ tap: AudioObjectID) -> AudioStreamBasicDescription? {
    HAL.read(AudioStreamBasicDescription.self, tap, HAL.address(kAudioTapPropertyFormat))
}

// MARK: - Devices

/// nil when the read failed, which is not the same as no devices.
func caDeviceIDs() -> [AudioObjectID]? {
    HAL.readArray(AudioObjectID.self, HAL.systemObject, HAL.address(kAudioHardwarePropertyDevices))
}

func caDefaultOutputDevice() -> AudioObjectID? {
    HAL.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
}

/// The alert / sound-effects device, which `systemsoundserverd` plays to.
func caDefaultSystemOutputDevice() -> AudioObjectID? {
    HAL.defaultDevice(kAudioHardwarePropertyDefaultSystemOutputDevice)
}

func caDefaultOutputDeviceUID() -> String? {
    caDefaultOutputDevice().flatMap(caDeviceUID)
}

func caDeviceUID(_ device: AudioObjectID) -> String? {
    HAL.readString(device, HAL.address(kAudioDevicePropertyDeviceUID))
}

func caDeviceName(_ device: AudioObjectID) -> String? {
    HAL.readString(device, HAL.address(kAudioObjectPropertyName))
}

/// Channels per stream in `scope`, in stream order (one entry per buffer of an IO cycle).
func caStreamChannelCounts(_ device: AudioObjectID, scope: AudioObjectPropertyScope) -> [Int]? {
    var addr = HAL.address(kAudioDevicePropertyStreamConfiguration, scope: scope)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return nil }
    let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size),
                                               alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { raw.deallocate() }
    guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, raw) == noErr else { return nil }
    let abl = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
    return abl.map { Int($0.mNumberChannels) }
}

func caHasOutputChannels(_ device: AudioObjectID) -> Bool {
    (caStreamChannelCounts(device, scope: kAudioObjectPropertyScopeOutput) ?? []).contains { $0 > 0 }
}

func caDeviceIsAlive(_ device: AudioObjectID) -> Bool {
    (HAL.read(UInt32.self, device, HAL.address(kAudioDevicePropertyDeviceIsAlive)) ?? 0) != 0
}

func caDeviceNominalSampleRate(_ device: AudioObjectID) -> Float64? {
    HAL.read(Float64.self, device, HAL.address(kAudioDevicePropertyNominalSampleRate))
}

/// The device's preferred stereo pair (Audio MIDI Setup's "Configure Speakers"), 0-based across
/// all its output channels; nil when it reports none. The HAL numbers channels from 1 and uses 0
/// for "none", which comes out here as -1 (`AudioRender.stereoPair` then uses the first two).
func caDevicePreferredStereoPair(_ device: AudioObjectID) -> (left: Int, right: Int)? {
    guard let pair = HAL.readArray(UInt32.self, device, HAL.address(kAudioDevicePropertyPreferredChannelsForStereo,
                                                                    scope: kAudioObjectPropertyScopeOutput)),
          pair.count >= 2 else { return nil }
    return (Int(pair[0]) - 1, Int(pair[1]) - 1)
}

func caDeviceTransportType(_ device: AudioObjectID) -> UInt32? {
    HAL.read(UInt32.self, device, HAL.address(kAudioDevicePropertyTransportType))
}

/// How long audio handed to the device's output takes to come out: device latency plus safety
/// offset, in seconds. 0 when unknown.
func caDeviceOutputLatency(_ device: AudioObjectID) -> TimeInterval {
    let scope = kAudioObjectPropertyScopeOutput
    let latency = HAL.read(UInt32.self, device, HAL.address(kAudioDevicePropertyLatency, scope: scope)) ?? 0
    let safety = HAL.read(UInt32.self, device, HAL.address(kAudioDevicePropertySafetyOffset, scope: scope)) ?? 0
    guard let rate = caDeviceNominalSampleRate(device), rate > 0 else { return 0 }
    return TimeInterval(latency + safety) / rate
}

/// One of Tinker's own tap aggregates (a private aggregate is visible to the process that made
/// it). Never a routing target and never "the device an app plays to".
func caIsTinkerAggregate(uid: String) -> Bool {
    uid.hasPrefix(ProcessTap.aggregateUIDPrefix)
}

/// All output-capable devices as (uid, name), for the routing picker. Tinker's own tap
/// aggregates are left out; the user's own aggregates and multi-output devices stay, since they
/// are real targets.
func caOutputDevices() -> [(uid: String, name: String)] {
    var result: [(String, String)] = []
    for dev in caDeviceIDs() ?? [] where caHasOutputChannels(dev) {
        guard let uid = caDeviceUID(dev), !caIsTinkerAggregate(uid: uid), let name = caDeviceName(dev) else { continue }
        result.append((uid, name))
    }
    return result
}

// MARK: - Permission

/// The capture permission ("System Audio Recording"), read without prompting: TCC's
/// `TCCAccessPreflight`, private and looked up at runtime. A denied app must not get a tap at all:
/// the tap would mute it and deliver only silence. Unknown (never asked, or the lookup is missing)
/// lets building go ahead as before, and the system prompts if it wants to. The result codes map
/// as the mixer's own lookup maps them (`AudioCaptureState.access(preflightCode:)`).
func caAudioCaptureAccess() -> AudioCaptureAccess {
    guard let preflight = tccPreflight else { return .unknown }
    return AudioCaptureState.access(preflightCode: Int(preflight("kTCCServiceAudioCapture" as CFString, nil)))
}

private let tccPreflight: (@convention(c) (CFString, CFDictionary?) -> Int32)? = {
    guard let handle = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_LAZY),
          let symbol = dlsym(handle, "TCCAccessPreflight") else { return nil }
    return unsafeBitCast(symbol, to: (@convention(c) (CFString, CFDictionary?) -> Int32).self)
}()
