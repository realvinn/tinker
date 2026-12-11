import AppKit
import SwiftUI
import TinkerCore

/// Observable mixer state. Rows come from the engine's snapshots (`MixerRows`: which apps get
/// one, and their sticky values); volume, mute and route change only on user action.
///
/// Every published property changes only when its content does: an assignment of an equal value
/// still invalidates the whole mixer. The meters live in their own object (`MixerMeters`), because
/// the engine republishes about 15 times a second while it meters, and only the meters move then.
final class AudioMixerState: ObservableObject {
    typealias Row = MixerRow
    typealias DeviceRow = MixerDeviceRow
    struct OutputDevice: Equatable, Identifiable {
        let uid: String
        let name: String
        let transport: SoundDevice.Transport
        var id: String { uid }
        /// For the app row's leading routing icon: the same symbol Sound Devices shows for it.
        var symbolName: String {
            SoundDevice(uid: uid, name: name, transport: transport, isInput: false, isOutput: true).symbolName()
        }
    }

    @Published private(set) var rows: [Row] = []
    /// Hidden apps that would have a row: the count on "Show Hidden".
    @Published private(set) var hiddenCount = 0
    @Published private(set) var showHidden = false
    @Published private(set) var outputDevices: [OutputDevice] = []
    /// Output devices some app is routed to that aren't the system default — the ones macOS
    /// gives the user no way to turn up.
    @Published private(set) var devices: [DeviceRow] = []
    /// Why per-app control can't work right now (System Audio Recording off, a tap refused).
    @Published private(set) var banner: AudioCaptureNotice?
    /// Pending timed mutes by key (`TimedMuteKeeper`), for the rows' "Muted until …" lines.
    @Published private(set) var timedMutes: [String: TimedMuteEnd] = [:]
    let meters = MixerMeters()

    private var mixer = MixerRows()
    private var groups: [AudioAppGroup] = []
    private var captureNotice: AudioCaptureNotice?
    /// The name of every output seen since launch, so a saved route whose device has gone away
    /// still reads as that device in the route picker. Only grows: one entry per device ever seen.
    private var deviceNames: [String: String] = [:]
    private var connected: Set<String> = []

    /// A row's saved settings, and a name for an app the engine doesn't list. Set before the
    /// first snapshot.
    var settingsFor: (String) -> AppAudioSettings = { _ in AppAudioSettings() }
    var nameFor: (String) -> String = { $0 }
    /// A row edit to persist and apply. Slider moves on a muted app arrive with the unmute.
    var onChange: ((MixerChange) -> Void)?
    var onDeviceVolume: ((DeviceVolumeChange) -> Void)?
    var onOpenCaptureSettings: (() -> Void)?
    /// The row menu's "Mute for …": the owner mutes the app (through `setMuted`) and starts the
    /// timer.
    var onTimedMute: ((_ key: String, _ choice: TimedMuteChoice) -> Void)?

    var routes: [String?] { mixer.routes }
    /// When a row kept for having played recently runs out (uptime); see `MixerRows.nextExpiry`.
    var nextExpiry: TimeInterval? { mixer.nextExpiry }

    /// Takes up the engine's snapshot at `now` (uptime). Returns whether the rows changed.
    @discardableResult
    func update(_ snapshot: AudioEngineSnapshot, now: TimeInterval) -> Bool {
        groups = snapshot.groups
        setOutputDevices(snapshot.outputDevices.map { OutputDevice(uid: $0.uid, name: $0.name, transport: $0.transport) })
        return resync(now: now)
    }

    /// Re-applies the last snapshot at `now`: the recent window moved on.
    @discardableResult
    func resync(now: TimeInterval) -> Bool {
        let changed = mixer.sync(groups: groups, now: now, prefs: mixer.prefs,
                                 settings: settingsFor, name: nameFor)
        if changed { publishRows() }
        meters.update(groups: groups, rows: mixer.rows)
        return changed
    }

    /// `key`'s saved settings changed outside the mixer (a hotkey): its row takes them up. The
    /// caller tells the engine (`applySettings`) itself.
    func reload(key: String) {
        if mixer.reload(key: key, settings: settingsFor(key)) { publishRows() }
    }

    /// The saved lists changed outside the mixer (Settings' skip list), or at start.
    func setPrefs(_ prefs: MixerPrefs) {
        var prefs = prefs
        prefs.showHidden = mixer.prefs.showHidden
        if mixer.setPrefs(prefs) { publishRows() }
    }

    func setVolume(_ v: Float, key: String) { publish(mixer.setVolume(v, key: key)) }
    func toggleMute(key: String) { publish(mixer.toggleMute(key: key)) }
    func setMuted(_ muted: Bool, key: String) { publish(mixer.setMuted(muted, key: key)) }
    func mute(key: String, for choice: TimedMuteChoice) { onTimedMute?(key, choice) }
    func setRoute(_ uid: String?, key: String) { publish(mixer.setRoute(uid, key: key)) }
    func reset(key: String) { publish(mixer.reset(key: key)) }
    func setPinned(_ on: Bool, key: String) { publish(mixer.setPinned(on, key: key)) }
    func setHidden(_ on: Bool, key: String) { publish(mixer.setHidden(on, key: key)) }
    func setBypassed(_ on: Bool, key: String) { publish(mixer.setBypassed(on, key: key)) }

    /// Always republishes: the rows may not change (the hidden app has dropped out of the list, and
    /// while hidden apps show `hiddenCount` is 0), yet `showHidden` did, and the button's title
    /// reads it. `publishRows` assigns only what differs.
    func toggleShowHidden() {
        _ = mixer.setShowHidden(!mixer.prefs.showHidden)
        publishRows()
    }

    /// The row for `key`, shown or hidden, if the mixer has one.
    func row(key: String) -> Row? { mixer.row(key: key) }

    func setTimedMutes(_ ends: [String: TimedMuteEnd]) { if ends != timedMutes { timedMutes = ends } }

    /// The running process "Mute Until It Quits" waits for: the owning app the engine lists, else
    /// a running app with the key as its bundle ID. Nil when it isn't running.
    func runningPID(for key: String) -> Int32? {
        if let pid = mixer.row(key: key)?.ownerPID { return pid }
        return NSRunningApplication.runningApplications(withBundleIdentifier: key)
            .first { !$0.isTerminated }?.processIdentifier
    }

    private func publish(_ change: MixerChange?) {
        guard let change else { return }
        publishRows()
        onChange?(change)
    }

    private func publishRows() {
        if mixer.rows != rows { rows = mixer.rows }
        if mixer.hiddenCount != hiddenCount { hiddenCount = mixer.hiddenCount }
        if mixer.prefs.showHidden != showHidden { showHidden = mixer.prefs.showHidden }
        meters.update(groups: groups, rows: mixer.rows)
        refreshBanner()
    }

    /// Move the row first so the drag tracks the pointer: a hardware write is a
    /// round trip through Core Audio, and the device watcher reconciles either way.
    ///
    /// Unchanged values are dropped: the bar's drag gesture fires on every
    /// mouse-moved event and derives the level from x alone, so moving straight
    /// up or dragging past either end repeats the same value dozens of times a
    /// second — each one otherwise a fresh round trip to the device.
    func setDeviceVolume(_ v: Float, uid: String) {
        var next = devices
        guard let change = MixerRows.setDeviceVolume(v, uid: uid, in: &next) else { return }
        devices = next
        onDeviceVolume?(change)
    }

    private func setOutputDevices(_ list: [OutputDevice]) {
        for device in list { deviceNames[device.uid] = device.name }
        guard list != outputDevices else { return }
        outputDevices = list
        connected = Set(list.map(\.uid))
    }

    /// The route picker's entry for `row`'s saved route while its device is disconnected.
    func disconnectedRouteLabel(for row: Row) -> String? {
        AudioRouting.disconnectedRouteLabel(saved: row.outputDeviceUID,
                                            connected: outputDevices.map(\.uid),
                                            knownName: row.outputDeviceUID.flatMap { deviceNames[$0] })
    }

    /// The line under `row`'s controls, if any.
    func status(for row: Row) -> MixerRowStatus? {
        MixerRowStatus.of(row, connected: connected, names: deviceNames)
    }

    func setDevices(_ list: [DeviceRow]) { if list != devices { devices = list } }

    func setCaptureNotice(_ notice: AudioCaptureNotice?) {
        captureNotice = notice
        refreshBanner()
    }

    private func refreshBanner() {
        let next = AudioCaptureNotice.banner(capture: captureNotice, anyTapDenied: mixer.anyPermissionDenied)
        if next != banner { banner = next }
    }
}

/// The rows' level meters, by settings key: only apps whose tap is running have one (the engine
/// meters nothing else). Levels as `MixerMeter` shows them: after the gain, on a dB scale.
final class MixerMeters: ObservableObject {
    @Published private(set) var levels: [String: Float] = [:]

    func update(groups: [AudioAppGroup], rows: [MixerRow]) {
        var peaks: [String: Float] = [:]
        for group in groups { peaks[group.key] = group.peak }
        var next: [String: Float] = [:]
        for row in rows where row.tap?.isRunning == true {
            next[row.key] = MixerMeter.level(peak: peaks[row.key] ?? 0, volume: row.volume, muted: row.muted)
        }
        if next != levels { levels = next }
    }
}

/// Says why moving a slider won't do anything, with the one place that can fix it.
struct CaptureNoticeRow: View {
    let notice: AudioCaptureNotice
    let openSettings: () -> Void

    var body: some View {
        WarningLabel.Detailed(title: title, detail: detail, buttonTitle: "Open Privacy & Security…",
                              action: openSettings)
    }

    private var title: String {
        switch notice {
        case .denied: return "System Audio Recording is off"
        case .failed: return "Couldn't start capturing audio"
        }
    }

    private var detail: String {
        switch notice {
        // Wording from System Settings (SecurityPrivacyExtension's AUDIO_CAPTURE_HEADER and
        // AUDIO_CAPTURE_QUIT_ALLOW_TITLE): a grant may only take effect after a relaunch.
        case .denied:
            return "Tinker needs it to change an app's volume or output. Turn Tinker on under "
                + "System Audio Recording Only, then quit and reopen Tinker if nothing changes."
        case .failed(let status):
            return "macOS refused with error \(AudioCaptureNotice.statusText(status)). "
                + "If Tinker is off under System Audio Recording Only, turn it on."
        }
    }
}

/// The app's icon, or a symbol for a process with no app behind it.
struct AppIcon: View {
    let key: String
    let pid: Int32?
    var size: CGFloat = 18

    var body: some View {
        Group {
            if let icon = AppDirectory.shared.icon(key: key, pid: pid) {
                Image(nsImage: icon).resizable()
            } else {
                Image(systemName: "waveform").resizable().scaledToFit().padding(size / 9)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// The level beside a bar, in the primary colour above 100%. Not in the boost's orange: as caption
/// text that is about 2.3:1 on a light background, and the bar's orange fill already shows the
/// boost. VoiceOver reads the bar's own value instead.
struct PercentLabel: View {
    static let width: CGFloat = 40
    let volume: Float
    let muted: Bool

    var body: some View {
        let boosted = !muted && volume > 1
        Text("\(VolumeScale.percent(muted ? 0 : volume))%")
            .font(.caption).monospacedDigit()
            .foregroundStyle(boosted ? Color.primary : Color.secondary)
            .frame(width: Self.width, alignment: .trailing)
            .accessibilityHidden(true)
    }
}

/// The app's level after its gain (`MixerMeter`): a thin bar under the volume bar, the width of
/// its track. Only for an app whose tap runs.
struct LevelMeter: View {
    let key: String
    @ObservedObject var meters: MixerMeters

    var body: some View {
        let level = CGFloat(meters.levels[key] ?? 0)
        GeometryReader { geo in
            Capsule().fill(.quaternary)
                .overlay(alignment: .leading) {
                    // vibrancyProof: the panel's own glass turns plain orange pale in dark mode.
                    Capsule().fill(level > 0.97 ? Color.orange : Color.green).vibrancyProof()
                        .frame(width: geo.size.width * level)
                }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}

/// The mixer's volume slider, in the panel's Control Center style: a rounded white fill on a
/// recessed track, as long as the volume. Click or drag anywhere on the bar to set the level. It
/// reads as 0 when muted.
///
/// An app's bar runs 0…200% (`VolumeScale.app`): 100% sits three quarters along, marked by a
/// tick, with a detent a few points wide that lands exactly on it (and a haptic tick on a Force
/// Touch trackpad when a drag reaches or crosses it). The boost past 100% fills in orange.
/// A device's bar is a plain 0…100%.
///
/// A click only ever sets the level under the pointer. There is no double-click reset: two quick
/// clicks to nudge the level count as a double-click, and on a device's bar the reset wrote 100%
/// to the speakers themselves ("occasionally when I click it jumps to 100"). The row's "…" menu
/// has Reset to Default for an app.
///
/// For VoiceOver it is one element with the slider role (`AccessibleSlider`): increment/decrement
/// move it 5% (never past 100% in one step). Incrementing a muted bar unmutes it at its saved level (a pointer click above zero
/// unmutes too); decrementing a muted bar does nothing, because it is already silent.
///
/// From the keyboard it works like a slider: with Full Keyboard Access on (as for the system's
/// sliders), Tab reaches it and the arrow keys move it by the same steps, through the same rules.
struct VolumeBar: View {
    let label: String
    let volume: Float
    let muted: Bool
    let scale: VolumeScale
    let onChange: (Float) -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let level = muted ? 0 : volume
            let unityX = w * CGFloat(scale.unityPosition)
            let x = w * CGFloat(scale.position(of: level))
            capsuleBar(level: level, width: w, x: x, unityX: unityX)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            guard let level = scale.volume(atX: Double(g.location.x), width: Double(w)) else { return }
                            set(level)
                        }
                )
        }
        .frame(height: Self.capsuleHeight)
        .focusable(interactions: .activate)
        .onMoveCommand { direction in
            switch direction {
            case .right, .up: step(up: true)
            case .left, .down: step(up: false)
            @unknown default: break
            }
        }
        // One accessibility element, and it is a slider: the AppKit view over the bar carries the
        // role (SwiftUI cannot set one), the label, the value and increment/decrement.
        .accessibilityHidden(true)
        .overlay {
            AccessibleSlider(label: label, value: Double(muted ? 0 : volume) * 100,
                             range: 0...Double(scale.maxVolume) * 100, valueText: accessibilityValue,
                             isEnabled: isEnabled) { up in step(up: up) }
                .allowsHitTesting(false)
        }
    }

    private static let capsuleHeight: CGFloat = 22

    /// The fill is one capsule as wide as the level, round at its right end, holding the app's own
    /// level in white and the boost past 100% in orange; it never narrows below a circle, so a low
    /// level still reads as a level. The notch at 100% sits above it. The whole thing is flattened
    /// (`vibrancyProof`) so the orange keeps its hue over the panel's glass.
    private func capsuleBar(level: Float, width: CGFloat, x: CGFloat, unityX: CGFloat) -> some View {
        let height = Self.capsuleHeight
        let fillWidth = level > 0 ? min(width, max(height, x)) : 0
        let fillColor: Color = !isEnabled ? Color.secondary.opacity(0.35) : PanelInk.sliderFill
        return ZStack(alignment: .leading) {
            Capsule().fill(PanelInk.sliderTrack)
            ZStack(alignment: .leading) {
                Rectangle().fill(fillColor)
                if level > 1 {
                    Rectangle().fill(isEnabled ? Color.orange : Color.secondary.opacity(0.35))
                        .frame(width: max(0, x - unityX))
                        .offset(x: unityX)
                }
                LinearGradient(colors: [Color.white.opacity(0.4), .clear], startPoint: .top, endPoint: .center)
            }
            .frame(width: fillWidth, height: height, alignment: .leading)
            .clipShape(Capsule())
            .shadow(color: .black.opacity(isEnabled ? 0.16 : 0), radius: 2, y: 1)
            if scale.hasDetent {
                Capsule().fill(Color.primary.opacity(0.4))
                    .frame(width: 2, height: 8)
                    .offset(x: unityX - 1)
            }
        }
        .vibrancyProof()
    }

    /// One step, from VoiceOver or the arrow keys.
    private func step(up: Bool) {
        if up {
            set(muted ? max(volume, 1 / 20) : scale.stepped(volume, up: true))
        } else if !muted {
            set(scale.stepped(volume, up: false))
        }
    }

    private var accessibilityValue: String {
        if muted { return "Muted" }
        let percent = "\(VolumeScale.percent(volume)) percent"
        return volume > 1 ? percent + ", boosted" : percent
    }

    /// Hands on a new level, with a haptic tick where it reaches or crosses 100%.
    private func set(_ next: Float) {
        if scale.hasDetent, VolumeScale.crossesUnity(from: muted ? 0 : volume, to: next) {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        onChange(next)
    }
}
