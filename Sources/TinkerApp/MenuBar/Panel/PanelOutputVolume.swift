import AppKit
import AudioToolbox
import CoreAudio
import Observation
import os

/// The default output's volume and mute, for the panel's Sound slider: Control Center's own
/// slider, in Tinker's panel.
///
/// Follows the device only while the panel is open (`start` / `stop`), with the same
/// `DefaultOutputFollower` the Touch Bar's volume slider uses, so a device switch or a change made
/// elsewhere (the keys, Control Center) moves the slider. Every HAL read and write runs on the
/// follower's queue, never on main. A drag is coalesced: however many pointer events arrive, the
/// queue writes only the newest level, so a fast drag can't build a backlog that lands late and
/// drags the level back.
///
/// The slider sets the level under the pointer, as the system's does. There is no double-click or
/// any other reset to a fixed level: a reset to 100% here is how the mixer used to blast speakers.
@MainActor
@Observable
final class PanelOutputVolume {
    /// 0...1; nil until the device has been read, or when it has no volume of its own (some HDMI
    /// and DisplayPort outputs).
    private(set) var level: Float?
    private(set) var muted = false
    private(set) var deviceName = ""

    @ObservationIgnored private var volumeFollower: DefaultOutputFollower?
    @ObservationIgnored private var muteFollower: DefaultOutputFollower?
    /// When the user last moved the slider: a device report landing within `dragQuiet` of it is an
    /// echo of our own write, read back a beat late, and would tug the knob back under the pointer.
    @ObservationIgnored private var userMovedAt: TimeInterval = 0
    private static let dragQuiet: TimeInterval = 0.5
    @ObservationIgnored private let pending = OSAllocatedUnfairLock<Float?>(initialState: nil)

    func start() {
        guard volumeFollower == nil else { return }
        let report: (AudioObjectID) -> Void = { [weak self] device in
            let reading = Self.read(device)
            DispatchQueue.main.async { self?.apply(reading) }
        }
        let volume = DefaultOutputFollower(address: Self.volumeAddress, onChange: report)
        let mute = DefaultOutputFollower(address: MuteControl.muteAddress, onChange: report)
        volumeFollower = volume
        muteFollower = mute
        volume.start()
        mute.start()
    }

    func stop() {
        volumeFollower?.stop()
        muteFollower?.stop()
        volumeFollower = nil
        muteFollower = nil
    }

    /// The slider moved to `value` (0...1).
    func set(_ value: Float) {
        let value = min(1, max(0, value))
        guard let follower = volumeFollower else { return }
        userMovedAt = ProcessInfo.processInfo.systemUptime
        level = value
        if value > 0 { muted = false }
        let first = pending.withLock { slot -> Bool in
            let wasEmpty = slot == nil
            slot = value
            return wasEmpty
        }
        guard first else { return }   // a write is already queued; it will take this value
        let pending = self.pending
        follower.withDevice { device in
            guard let next = pending.withLock({ slot -> Float? in
                defer { slot = nil }
                return slot
            }) else { return }
            // Raising a muted device must be heard, as with the volume keys: unmute first.
            if next > 0, MuteControl.isMuted(device) { MuteControl.setMuted(false, on: device) }
            Self.write(next, to: device)
        }
    }

    func toggleMute() {
        guard let follower = muteFollower else { return }
        let target = !muted
        muted = target
        follower.withDevice { device in MuteControl.setMuted(target, on: device) }
    }

    // MARK: Reading

    private struct Reading: Sendable {
        let level: Float?
        let muted: Bool
        let name: String
    }

    /// The default output's main volume, as the system's own slider reads and writes it (the same
    /// property the Touch Bar's volume slider uses).
    nonisolated private static let volumeAddress = HAL.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                                               scope: kAudioDevicePropertyScopeOutput)

    /// On the follower's queue. A device with no main volume (some HDMI and DisplayPort outputs),
    /// or one whose read fails, has no level: the slider greys out rather than guessing one.
    nonisolated private static func read(_ device: AudioObjectID) -> Reading {
        guard device != 0 else { return Reading(level: nil, muted: false, name: "No Output") }
        var address = volumeAddress
        let level = AudioObjectHasProperty(device, &address) ? HAL.read(Float32.self, device, volumeAddress) : nil
        return Reading(level: level, muted: MuteControl.isMuted(device), name: caDeviceName(device) ?? "Output")
    }

    /// On the follower's queue.
    nonisolated private static func write(_ level: Float, to device: AudioObjectID) {
        guard device != 0 else { return }
        var address = volumeAddress
        var value = Float32(min(1, max(0, level)))
        AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
    }

    private func apply(_ reading: Reading) {
        guard volumeFollower != nil else { return }
        if deviceName != reading.name { deviceName = reading.name }
        // An echo of the user's own drag: keep what the slider shows, and look again once the drag
        // has gone quiet, in case it wasn't only an echo (a volume key pressed meanwhile, or a
        // device that rounds to its own steps).
        let sinceMove = ProcessInfo.processInfo.systemUptime - userMovedAt
        guard sinceMove > Self.dragQuiet else {
            rereadAfterQuiet(in: Self.dragQuiet - sinceMove + 0.05)
            return
        }
        if level != reading.level { level = reading.level }
        if muted != reading.muted { muted = reading.muted }
    }

    @ObservationIgnored private var rereadQueued = false

    private func rereadAfterQuiet(in delay: TimeInterval) {
        guard !rereadQueued, let follower = volumeFollower else { return }
        rereadQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.rereadQueued = false
            follower.withDevice { device in
                let reading = Self.read(device)
                DispatchQueue.main.async { self?.apply(reading) }
            }
        }
    }
}
