import AppKit
import CoreAudio
import Observation
import SwiftUI
import TinkerCore

/// The Sound Devices page's state: the saved settings, and the connected devices to choose from.
/// Devices are read, and the device list listened to, only while the page is on screen (shown,
/// in a window that is visible), off main. Every edit is saved at once and announced with
/// `soundDevicesSettingsChanged`, which a running toy applies.
@Observable
final class SoundDevicesSettingsModel: @unchecked Sendable {
    private(set) var settings: SoundDevicesSettings
    /// Connected devices in the HAL's order. Empty until the first read lands.
    private(set) var devices: [SoundDevice] = []

    @ObservationIgnored private let store = SoundDevicesSettingsStore(store: DefaultsStore())
    @ObservationIgnored private let queue = DispatchQueue(label: "tinker.sound-devices.settings", qos: .userInitiated)
    /// Confined to `queue`.
    @ObservationIgnored private var listener: HALListener?
    /// Device facts by object ID, so a device-list change (Tinker's own tap aggregates come and go
    /// with playback) costs one read of the list plus the facts of objects not seen yet; nil for
    /// one the page never lists. Confined to `queue`, and emptied whenever the page shows or goes,
    /// so a page shown again reads everything afresh.
    @ObservationIgnored private var facts: [AudioObjectID: SoundDevice?] = [:]
    /// Main thread.
    @ObservationIgnored private var visible = false

    init() {
        settings = store.load()
    }

    var outputs: [SoundDevice] { devices.filter(\.isOutput) }
    var inputs: [SoundDevice] { devices.filter(\.isInput) }

    func isConnected(_ uid: String) -> Bool { devices.contains { $0.uid == uid } }

    /// The device's current name when connected, else the one remembered with it.
    func name(_ ref: SoundDeviceRef) -> String { devices.first { $0.uid == ref.uid }?.name ?? ref.name }

    /// Main thread: the page is on screen (`true`) or not any more.
    func setVisible(_ visible: Bool) {
        guard visible != self.visible else { return }
        self.visible = visible
        queue.async { [self] in
            if visible {
                facts = [:]
                listener = try? HALListener.deviceList(queue: queue) { [weak self] _ in self?.read() }
                read()
            } else {
                listener?.cancel()
                listener = nil
                facts = [:]
            }
        }
    }

    /// On `queue`.
    private func read() {
        let ids = SoundDeviceHAL.deviceIDs() ?? []
        let current = Set(ids)
        facts = facts.filter { current.contains($0.key) }
        let devices = ids.compactMap { id -> SoundDevice? in
            if let known = facts[id] { return known }
            let device = SoundDeviceHAL.device(id)
            facts[id] = .some(device)
            return device
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.devices != devices else { return }
            self.devices = devices
        }
    }

    func edit(_ change: (inout SoundDevicesSettings) -> Void) {
        var next = settings
        change(&next)
        guard next != settings else { return }
        settings = next
        store.save(next)
        NotificationCenter.default.post(name: .soundDevicesSettingsChanged, object: nil)
    }
}

/// Sections for the Sound Devices page: the output cycle, the preferred microphone, the speaker
/// guard, and a word on muting. The shortcuts come from the pane's own Shortcuts section.
struct SoundDevicesSettingsView: View {
    @StateBox private var model = SoundDevicesSettingsModel()

    var body: some View {
        outputSection
        microphoneSection
        guardSection
        muteSection
    }

    // MARK: Outputs

    private var outputSection: some View {
        Section {
            Toggle("Every connected output", isOn: Binding(
                get: { model.settings.cycle == nil },
                set: { every in
                    model.edit { settings in
                        settings.cycle = every ? nil
                            : OutputCycle.members(of: model.devices, chosen: nil).map(SoundDeviceRef.init)
                    }
                }))
            if let chosen = model.settings.cycle {
                ForEach(Array(chosen.enumerated()), id: \.element.uid) { index, ref in
                    cycleRow(ref, included: true, index: index, count: chosen.count)
                }
                ForEach(model.outputs.filter { device in !chosen.contains { $0.uid == device.uid } }, id: \.uid) { device in
                    cycleRow(SoundDeviceRef(device), included: false, index: 0, count: 0)
                }
            }
            Toggle("Move sound effects too", isOn: Binding(
                get: { model.settings.cycleMovesAlerts },
                set: { on in model.edit { $0.cycleMovesAlerts = on } }))
        } header: {
            Text("Switching outputs")
                // On one view that is always there: a modifier on the section or the body would
                // land on every row, and a row going away would report the page gone.
                .background(WindowVisibilityReader { model.setVisible($0) })
        } footer: {
            Text(model.settings.cycle == nil
                 ? "The shortcut steps through every connected output, skipping aggregate and virtual "
                 + "devices. \"Move sound effects too\" moves your alert sound along with it, if Sound "
                 + "settings has it pinned to one device."
                 : "The shortcut steps through the ticked outputs in this order, skipping any that aren't connected.")
        }
    }

    private func cycleRow(_ ref: SoundDeviceRef, included: Bool, index: Int, count: Int) -> some View {
        HStack {
            Toggle(isOn: Binding(
                get: { included },
                set: { on in
                    model.edit { settings in
                        var cycle = settings.cycle ?? []
                        cycle.removeAll { $0.uid == ref.uid }
                        if on { cycle.append(ref) }
                        settings.cycle = cycle
                    }
                })) {
                    deviceLabel(ref)
                }
                .toggleStyle(.checkbox)
            Spacer()
            if included {
                reorderButtons(name: model.name(ref), index: index, count: count) { from, to in
                    model.edit { settings in settings.cycle?.swapAt(from, to) }
                }
            }
        }
    }

    // MARK: Preferred microphone

    private var microphoneSection: some View {
        let preferred = model.settings.preferredInputs
        let addable = model.inputs.filter { device in !preferred.contains { $0.uid == device.uid } }
        return Section {
            ForEach(Array(preferred.enumerated()), id: \.element.uid) { index, ref in
                HStack {
                    Text("\(index + 1).")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    deviceLabel(ref)
                    Spacer()
                    reorderButtons(name: model.name(ref), index: index, count: preferred.count) { from, to in
                        model.edit { $0.preferredInputs.swapAt(from, to) }
                    }
                    Button {
                        model.edit { $0.preferredInputs.removeAll { $0.uid == ref.uid } }
                    } label: {
                        Image(systemName: "minus.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove")
                    .accessibilityLabel("Remove \(model.name(ref))")
                }
            }
            HStack {
                AddMicrophoneMenu(addable: addable) { device in
                    model.edit { $0.preferredInputs.append(SoundDeviceRef(device)) }
                }
                Spacer()
            }
        } header: {
            Text("Preferred microphone")
        } footer: {
            Text(preferred.isEmpty
                 ? "None: macOS picks the microphone on its own. Add one to keep it when, say, AirPods "
                 + "connect and take over the input, which drops their sound to call quality."
                 : "When macOS switches microphones on its own — AirPods connecting, say — Tinker switches "
                 + "back to the first one here that's connected. Pick one yourself, in Sound settings, "
                 + "Control Center or the Tinker menu, and it stays until the hardware changes again.")
        }
    }

    // MARK: Speaker guard

    private var guardSection: some View {
        Section {
            Picker("When an output disconnects", selection: Binding(
                get: { model.settings.guardMode },
                set: { mode in model.edit { $0.guardMode = mode } })) {
                    Text("Turn the speakers down").tag(UnplugGuardMode.lower)
                    Text("Mute the speakers").tag(UnplugGuardMode.mute)
                    Text("Do nothing").tag(UnplugGuardMode.off)
                }
            if model.settings.guardMode == .lower {
                LabeledContent("Turn down to") {
                    HStack {
                        // Snapped to 5% here rather than with `step:`, which draws 21 tick marks.
                        Slider(value: Binding(
                            get: { model.settings.guardLevel },
                            set: { level in model.edit { $0.guardLevel = (level * 20).rounded() / 20 } }),
                               in: 0...1)
                            .frame(width: 160)
                            .accessibilityLabel("Speaker volume after a disconnect")
                        Text("\(Int((model.settings.guardLevel * 100).rounded()))%")
                            .monospacedDigit()
                            .frame(width: 40, alignment: .trailing)
                    }
                }
            }
        } header: {
            Text("Speakers")
        } footer: {
            Text("If headphones or a speaker disconnect and the Mac falls back to its built-in speakers, "
                 + "Tinker turns them down first so nothing blares out, then restores the level once that "
                 + "output's back — unless you changed the volume yourself. Switching to the speakers on "
                 + "purpose skips this and keeps the lower level.")
        }
    }

    // MARK: Muting

    private var muteSection: some View {
        Section {
            Text("The mute shortcut mutes every microphone, including any that connects while they're "
                 + "muted, and sets input volume to zero for one with no mute control of its own; "
                 + "unmuting — or switching Sound Devices off, or quitting Tinker — puts each back exactly "
                 + "as it was. A crossed-out microphone in the menu bar shows while they're muted; click it "
                 + "to unmute.")
                .foregroundStyle(.secondary)
        } header: {
            Text("Muting microphones")
        }
    }

    // MARK: Pieces

    private func deviceLabel(_ ref: SoundDeviceRef) -> some View {
        HStack(spacing: 6) {
            Text(model.name(ref))
            if !model.devices.isEmpty, !model.isConnected(ref.uid) {
                Text("Not connected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func reorderButtons(name: String, index: Int, count: Int,
                                swap: @escaping (Int, Int) -> Void) -> some View {
        HStack(spacing: 2) {
            Button { swap(index, index - 1) } label: { Image(systemName: "arrow.up") }
                .disabled(index == 0)
                .help("Move up")
                .accessibilityLabel("Move \(name) up")
            Button { swap(index, index + 1) } label: { Image(systemName: "arrow.down") }
                .disabled(index >= count - 1)
                .help("Move down")
                .accessibilityLabel("Move \(name) down")
        }
        .buttonStyle(.borderless)
    }
}

/// The "Add Microphone" control, drawn by hand (see the comment at its call site) so it needs its
/// own dimming and disclosure chevron rather than getting them for free from `.menuStyle(.button)`.
private struct AddMicrophoneMenu: View {
    let addable: [SoundDevice]
    let add: (SoundDevice) -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Menu {
            ForEach(addable, id: \.uid) { device in
                Button(device.name) { add(device) }
            }
        } label: {
            // .menuStyle(.button) + .buttonStyle(.bordered) is Apple's own replacement for the
            // deprecated .borderedButton menu style, but on this SDK a Menu draws no chrome at all
            // under either one (a plain Button or Picker in this same form does) — verified in the
            // UI snapshot harness, light and dark. Drawn by hand so it reads as a button, not a
            // full-width row, until that renders correctly.
            HStack(spacing: 4) {
                Label("Add Microphone", systemImage: "plus")
                Image(systemName: "chevron.down")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color(nsColor: .controlColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .opacity(isEnabled ? 1 : 0.4)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .disabled(addable.isEmpty)
    }
}

/// Reports whether the page it sits on is on screen: in a window, and that window visible. SwiftUI's
/// `onAppear`/`onDisappear` say nothing when an NSHostingView's window is closed and reopened
/// (Settings keeps its window and its selected page), so a page that listens only while seen needs
/// the window's own word: its occlusion state, and its closing.
struct WindowVisibilityReader: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> ReaderView { ReaderView(onChange: onChange) }

    func updateNSView(_ view: ReaderView, context: Context) { view.onChange = onChange }

    static func dismantleNSView(_ view: ReaderView, coordinator: ()) { view.stop() }

    final class ReaderView: NSView {
        var onChange: (Bool) -> Void
        private var observers: [NSObjectProtocol] = []
        private var reported: Bool?

        init(onChange: @escaping (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        /// Behind the header, and never in the way of a click.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeObservers()
            guard let window else {
                report(false)
                return
            }
            let center = NotificationCenter.default
            observers = [
                center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window,
                                   queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.update() }
                },
                center.addObserver(forName: NSWindow.willCloseNotification, object: window,
                                   queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report(false) }
                },
            ]
            update()
        }

        /// The page went away: stop following its window and report it gone.
        func stop() {
            removeObservers()
            report(false)
        }

        private func update() {
            report(window.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false)
        }

        private func report(_ visible: Bool) {
            guard visible != reported else { return }
            reported = visible
            onChange(visible)
        }

        private func removeObservers() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
        }
    }
}
