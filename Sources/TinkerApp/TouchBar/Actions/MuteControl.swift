import CoreAudio
import Foundation

/// Reads and sets an output device's mute state via public CoreAudio. Widgets follow changes with
/// a `DefaultOutputFollower` on `muteAddress`, and call these on its queue, never on main: each
/// one is a synchronous round trip to coreaudiod.
enum MuteControl {
    static let muteAddress = HAL.address(kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput)

    /// The user's current default output device, or 0 when there is none.
    static func defaultOutputDevice() -> AudioObjectID {
        HAL.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) ?? 0
    }

    static func isMuted(_ device: AudioObjectID) -> Bool {
        (HAL.read(UInt32.self, device, muteAddress) ?? 0) != 0
    }

    /// False when the device has no main mute (some HDMI, DisplayPort and USB outputs) or refused
    /// the write.
    @discardableResult
    static func setMuted(_ muted: Bool, on device: AudioObjectID) -> Bool {
        var address = muteAddress
        guard device != 0, AudioObjectHasProperty(device, &address) else { return false }
        var value: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectSetPropertyData(device, &address, 0, nil, size, &value) == noErr
    }
}

/// Follows one property of the default output device, and re-binds when the default changes
/// (Sound settings, the menu bar's output picker, headphones plugged in, AirPods connecting), so a
/// widget never keeps showing a device that is no longer the one playing. A coreaudiod restart,
/// which makes every object ID stale, re-binds from scratch.
///
/// Listener callbacks and HAL reads all run on `queue`, off the main thread. `onChange` is called
/// there with the bound device (0 when there is none): once after each bind, and after every
/// change of the property. `start()`, `stop()` and `withDevice(_:)` are safe from any thread and
/// run in call order on the queue, so a `stop()` can never be overtaken by a late re-bind.
final class DefaultOutputFollower: @unchecked Sendable {
    static let queue = DispatchQueue(label: "dev.tinker.touchbar.default-output", qos: .utility)

    private let address: AudioObjectPropertyAddress
    private let onChange: (AudioObjectID) -> Void
    // Confined to `queue`.
    private var running = false
    private var device: AudioObjectID = 0
    private var systemListeners: [HALListener] = []
    private var propertyListener: HALListener?

    init(address: AudioObjectPropertyAddress, onChange: @escaping (AudioObjectID) -> Void) {
        self.address = address
        self.onChange = onChange
    }

    func start() {
        Self.queue.async { [self] in
            guard !running else { return }
            running = true
            listenToSystem()
            bind()
        }
    }

    func stop() {
        Self.queue.async { [self] in
            guard running else { return }
            running = false
            dropListeners()
        }
    }

    /// Runs `body` on the queue with the bound device, or the current default while stopped.
    func withDevice(_ body: @escaping (AudioObjectID) -> Void) {
        Self.queue.async { [self] in
            body(running && device != 0 ? device : MuteControl.defaultOutputDevice())
        }
    }

    private func listenToSystem() {
        if let listener = try? HALListener.defaultOutputDevice(queue: Self.queue, handler: { [weak self] _ in
            self?.bind()
        }) {
            systemListeners.append(listener)
        }
        if let listener = try? HALListener.serviceRestarted(queue: Self.queue, handler: { [weak self] _ in
            self?.restart()
        }) {
            systemListeners.append(listener)
        }
    }

    /// Moves the property listener to the current default device (if it changed), then reports.
    private func bind() {
        guard running else { return }
        let current = MuteControl.defaultOutputDevice()
        if current != device || propertyListener == nil {
            propertyListener?.cancel()
            propertyListener = nil
            device = current
            // Throws when the device lacks the property (some USB and HDMI outputs have no main
            // mute or volume) or vanished meanwhile; the widget then just shows the last value.
            if current != 0 {
                propertyListener = try? HALListener(object: current, address: address, queue: Self.queue) { [weak self] _ in
                    guard let self, self.running else { return }
                    self.onChange(self.device)
                }
            }
        }
        onChange(device)
    }

    /// coreaudiod restarted: every ID we hold is stale. Drop the listeners without trusting them
    /// and bind again from scratch.
    private func restart() {
        guard running else { return }
        dropListeners()
        listenToSystem()
        bind()
    }

    private func dropListeners() {
        systemListeners.forEach { $0.cancel() }
        systemListeners = []
        propertyListener?.cancel()
        propertyListener = nil
        device = 0
    }
}
