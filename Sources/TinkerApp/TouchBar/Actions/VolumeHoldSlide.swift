import AppKit
import CoreAudio
import TinkerCore
import TouchBarCore

/// Hold the mute button, slide to set the volume. The generic half (the state machine, the
/// overlay, the session and its staleness rules) is `HoldSlideDriver`; this is the default output's
/// side of it: CoreAudio reads and writes, all off the main thread.
///
///  - On `begin` it reads the device (volume, mute, name) on the follower's queue; the overlay and
///    HUD appear when that read lands, a few milliseconds later. The device is PINNED for the
///    whole hold: the source it hands the driver captures that device, so if the default output
///    changes under the finger the slide keeps driving the device it started on rather than
///    jumping another device's level to the first one's.
///  - Every write posts to a `LatestValueMailbox` and, if no drain is running, schedules one on
///    the same queue: a fast drag writes only the newest level, never a backlog of stale ones. Each
///    hold has its own mailbox, so a drain still running from the last hold can never pick up
///    this hold's first write and send it to the old device.
///  - A device with no volume control, or one whose volume could not be read, gets the HUD's
///    "has no volume control" message and no overlay.
///
/// Main actor; the closures it hands to the HAL queue capture only values.
@MainActor
final class VolumeHoldSlide {
    private let backend = VolumeSlideBackend()
    private let driver: HoldSlideDriver

    /// Called when a hold that changed something is over, so the owner can resync its icon with
    /// the device (the follower's listener normally does; this covers a device that doesn't notify).
    var onSettled: (() -> Void)? {
        get { driver.onSettled }
        set { driver.onSettled = newValue }
    }

    init() { driver = HoldSlideDriver(backend: backend) }

    var isActive: Bool { driver.isActive }

    /// The hold fired over `anchor`. `withDevice` is the owner follower's: HAL work runs on its queue.
    func begin(anchor: NSView, withDevice: @escaping (@escaping (AudioObjectID) -> Void) -> Void) {
        backend.withDevice = withDevice
        driver.begin(anchor: anchor)
    }

    func changed(x: CGFloat) { driver.changed(x: x) }
    func end() { driver.end() }
    func abort() { driver.abort() }
}

/// The default output's side of the slide (see `VolumeHoldSlide`).
@MainActor
private final class VolumeSlideBackend: HoldSlideBackend {
    /// The owner follower's `withDevice`, set per hold.
    var withDevice: ((@escaping (AudioObjectID) -> Void) -> Void)?

    let style = HoldSlide.Style.volume

    func read(_ done: @escaping @MainActor (HoldSlideSource) -> Void) {
        guard let withDevice else { return }
        withDevice { device in
            let hasVolume = VolumeSliderItem.hasVolumeControl(device)
            // Nil too when the read itself fails: a slide must never start from a made-up 0, or
            // its first write would drop the real volume to wherever the finger is from silence.
            let level: Float? = hasVolume ? VolumeSliderItem.readVolume(of: device) : nil
            let muted = MuteControl.isMuted(device)
            let name = caDeviceName(device) ?? "Output"
            let mailbox = LatestValueMailbox<HoldSlide.Write>()
            let write: @MainActor (HoldSlide.Write) -> Void = { write in
                guard mailbox.post(write, merging: { $0.merged(with: $1) }) else { return }
                DefaultOutputFollower.queue.async {
                    while let next = mailbox.take() {
                        // Unmute first: raising the level of a muted device must be audible, like the key.
                        if next.unmute { MuteControl.setMuted(false, on: device) }
                        VolumeSliderItem.setVolume(next.level, on: device)
                    }
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    done(HoldSlideSource(level: level, muted: muted, name: name, write: write))
                }
            }
        }
    }

    func showHUD(_ display: HoldSlide.Display, name: String) {
        let hud = TouchBarHUD.volume(level: display.level, muted: display.muted, deviceName: name)
        GlassHUD.shared.show(symbol: hud.symbol, title: hud.title, subtitle: hud.subtitle, level: hud.level)
    }

    func showUnavailable(name: String) {
        let hud = TouchBarHUD.volume(level: nil, muted: false, deviceName: name)
        GlassHUD.shared.show(symbol: hud.symbol, title: hud.title, subtitle: hud.subtitle, level: hud.level)
    }
}
