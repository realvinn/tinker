import CoreAudio
import Foundation
import TinkerCore

/// The HAL reads and writes behind Sound Devices, over `HAL` (Support/HALListener.swift) and the
/// `ca*` helpers. Each is a synchronous round trip into coreaudiod, so `SoundDevicesEngine` and the
/// settings page make them on their own queues, never on main. Output volume and mute go through
/// `OutputDeviceVolume`, which already knows main-element versus per-channel controls.
enum SoundDeviceHAL {
    /// Every device object, in the HAL's order. nil when the read failed.
    static func deviceIDs() -> [AudioObjectID]? { caDeviceIDs() }

    /// One device's facts, or nil for a device Sound Devices never offers: Tinker's own private
    /// aggregates (the per-app audio taps and the visualizer's), which only Tinker can see and
    /// which come and go with every tap build, and anything whose UID can't be read.
    static func device(_ id: AudioObjectID) -> SoundDevice? {
        guard let uid = caDeviceUID(id), !AudioRouting.isTapAggregate(uid: uid) else { return nil }
        let transport = SoundDevice.Transport(code: caDeviceTransportType(id) ?? 0)
        if transport == .aggregate, isPrivateAggregate(id) { return nil }
        let hidden = (HAL.read(UInt32.self, id, HAL.address(kAudioDevicePropertyIsHidden)) ?? 0) != 0
        let hasInput = (caStreamChannelCounts(id, scope: kAudioObjectPropertyScopeInput) ?? []).contains { $0 > 0 }
        let hasOutput = caHasOutputChannels(id)
        return SoundDevice(
            uid: uid, name: caDeviceName(id) ?? uid, transport: transport,
            isInput: !hidden && hasInput
                && flag(id, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeInput),
            isOutput: !hidden && hasOutput
                && flag(id, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeOutput),
            canPlayAlerts: !hidden && hasOutput
                && flag(id, kAudioDevicePropertyDeviceCanBeDefaultSystemDevice, kAudioObjectPropertyScopeOutput))
    }

    // MARK: Defaults

    /// `kAudioHardwarePropertyDefaultOutputDevice`, `…DefaultInputDevice` or
    /// `…DefaultSystemOutputDevice`. nil when unset or unreadable.
    static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioObjectID? {
        HAL.defaultDevice(selector)
    }

    /// Makes `device` the default for `selector` (see `defaultDevice`). The raw HAL status.
    static func setDefault(_ selector: AudioObjectPropertySelector, to device: AudioObjectID) -> OSStatus {
        var address = HAL.address(selector)
        var value = device
        return AudioObjectSetPropertyData(HAL.systemObject, &address, 0, nil,
                                          UInt32(MemoryLayout<AudioObjectID>.size), &value)
    }

    // MARK: Output mute

    /// True when the output has a mute Tinker can write (main element or any channel).
    static func hasSettableOutputMute(_ device: AudioObjectID) -> Bool {
        let channels = (caStreamChannelCounts(device, scope: kAudioObjectPropertyScopeOutput) ?? []).reduce(0, +)
        return (0...UInt32(channels)).contains {
            isSettable(device, HAL.address(kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, element: $0))
        }
    }

    // MARK: Microphones

    /// The input mute and volume controls Tinker can write, with their current values, for the
    /// main element (0) and every input channel. Read-only controls are left out: they are no use
    /// for muting.
    static func micControls(_ device: AudioObjectID) -> MicControls {
        let scope = kAudioObjectPropertyScopeInput
        let channels = (caStreamChannelCounts(device, scope: scope) ?? []).reduce(0, +)
        var controls = MicControls()
        for element in 0...UInt32(channels) {
            let mute = HAL.address(kAudioDevicePropertyMute, scope: scope, element: element)
            if isSettable(device, mute), let value = HAL.read(UInt32.self, device, mute) {
                controls.mute[element] = value != 0
            }
            let volume = HAL.address(kAudioDevicePropertyVolumeScalar, scope: scope, element: element)
            if isSettable(device, volume), let value = HAL.read(Float32.self, device, volume) {
                controls.volume[element] = Double(value)
            }
        }
        return controls
    }

    /// Performs `writes` on an input device. Returns how many failed.
    static func apply(_ writes: [MicWrite], to device: AudioObjectID) -> Int {
        let scope = kAudioObjectPropertyScopeInput
        var failures = 0
        for write in writes {
            let status: OSStatus
            switch write {
            case .mute(let element, let muted):
                var address = HAL.address(kAudioDevicePropertyMute, scope: scope, element: element)
                var value: UInt32 = muted ? 1 : 0
                status = AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
            case .volume(let element, let level):
                var address = HAL.address(kAudioDevicePropertyVolumeScalar, scope: scope, element: element)
                var value = Float32(min(1, max(0, level)))
                status = AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
            }
            if status != noErr { failures += 1 }
        }
        return failures
    }

    // MARK: Primitives

    /// A UInt32 capability flag. A device that doesn't publish it is taken as able: the property is
    /// optional, and leaving such a device out would hide a perfectly usable output.
    private static func flag(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector,
                             _ scope: AudioObjectPropertyScope) -> Bool {
        (HAL.read(UInt32.self, device, HAL.address(selector, scope: scope)) ?? 1) != 0
    }

    /// Presence alone is not enough: a control can be read-only, so ask whether a write is taken.
    private static func isSettable(_ device: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        guard AudioObjectHasProperty(device, &address) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(device, &address, &settable) == noErr && settable.boolValue
    }

    /// An aggregate made private by the process that built it. Only that process sees it, and in
    /// Tinker that is always Tinker's own (taps, the visualizer): never a device to offer. The
    /// composition dictionary comes back retained (+1).
    private static func isPrivateAggregate(_ device: AudioObjectID) -> Bool {
        var address = HAL.address(kAudioAggregateDevicePropertyComposition)
        var value: Unmanaged<CFDictionary>?
        var size = UInt32(MemoryLayout<Unmanaged<CFDictionary>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr,
              let value else { return false }
        let composition = value.takeRetainedValue() as NSDictionary
        return (composition[kAudioAggregateDeviceIsPrivateKey] as? NSNumber)?.boolValue ?? false
    }
}
