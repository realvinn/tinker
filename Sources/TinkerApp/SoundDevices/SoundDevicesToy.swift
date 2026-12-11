import AppKit
import Carbon.HIToolbox
import SwiftUI
import TinkerCore

/// Sound Devices: a shortcut that steps the default output through your outputs, one that mutes
/// every microphone (a mic-slash item sits in the menu bar while they are muted; clicking it
/// unmutes), a preferred microphone kept when macOS moves the input (AirPods), and speakers turned
/// down when headphones or a speaker disconnect (and back once they return). The Tinker menu's
/// Sound section names the current output and input and lists the others to pick, and a row at
/// its top undoes the mute.
///
/// Idle at rest: `SoundDevicesEngine` only listens (device list, defaults), and its HAL work runs
/// on its own queue. The toy itself is main-thread only: menu, status item and HUD.
final class SoundDevicesToy: NSObject, Toy, ToyMenuProviding {
    static let descriptor = ToyDescriptor(
        metadata: ToyMetadata(id: "sound-devices", name: "Sound Devices", symbol: "hifispeaker.2",
                              summary: "Switch outputs and mute every mic by shortcut, keep your preferred mic, and quieten the speakers when headphones drop."),
        restCost: .idle,
        shortcuts: [
            ToyShortcutSpec(id: "cycle-output", title: "Switch to the next output",
                            defaultKey: KeyCombo(keyCode: UInt16(kVK_ANSI_O), modifiers: [.control, .option, .command])),
            ToyShortcutSpec(id: "mute-microphones", title: "Mute or unmute all microphones",
                            defaultKey: KeyCombo(keyCode: UInt16(kVK_ANSI_M), modifiers: [.control, .option, .command])),
        ])
    var isEnabled = false

    private let engine = SoundDevicesEngine()
    private let settingsStore = SoundDevicesSettingsStore(store: DefaultsStore())
    /// The engine's latest state, for the menu and the status item.
    private var state = SoundDevicesState()
    /// Exists only while the microphones are muted.
    private var muteItem: NSStatusItem?
    private var settingsObserver: NSObjectProtocol?

    func activate() {
        engine.onState = { [weak self] in self?.apply($0) }
        engine.onFeedback = { [weak self] in self?.show($0) }
        settingsObserver = NotificationCenter.default.addObserver(
            forName: .soundDevicesSettingsChanged, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.engine.update(settings: self.settingsStore.load())
            }
        engine.start(settings: settingsStore.load())
    }

    /// Unmutes the microphones if they are muted: switching the toy off (or quitting Tinker) must
    /// not leave them silenced with nothing on screen saying so.
    func deactivate() {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        settingsObserver = nil
        engine.stop()
        engine.onState = nil
        engine.onFeedback = nil
        removeMuteItem()
    }

    func handleShortcut(id: String) {
        switch id {
        case "cycle-output": engine.cycleOutput()
        case "mute-microphones": engine.toggleMicMute()
        default: break
        }
    }

    private func apply(_ state: SoundDevicesState) {
        let muteChanged = state.micsMuted != self.state.micsMuted
        let changed = state != self.state
        self.state = state
        if state.micsMuted { addMuteItem() } else { removeMuteItem() }
        if muteChanged { MainActor.assumeIsolated { ToyMenuState.changed() } }   // the wrench's dot
        if changed { ToyWidgetSignal.post(Self.descriptor.id) }   // the Touch Bar's output and mic widgets
    }

    // MARK: Touch Bar widgets

    /// The default output as the engine last reported it: the Touch Bar's output widget draws its
    /// kind and name. Nil before the first report or with no output.
    var currentOutput: SoundDevice? { state.outputs.first { $0.uid == state.defaultOutput } }

    /// The default input as the engine last reported it, for the panel's Input chip.
    var currentInput: SoundDevice? { state.inputs.first { $0.uid == state.defaultInput } }

    /// Whether every microphone is muted by this toy, for the Touch Bar's mic widget.
    var microphonesMuted: Bool { state.micsMuted }

    /// The widgets' taps are the shortcuts' own paths, so they behave (and show their HUDs)
    /// exactly as the keys do.
    func cycleOutputFromTouchBar() { engine.cycleOutput() }
    func toggleMicrophoneMuteFromTouchBar() { engine.toggleMicMute() }

    // MARK: HUD

    private func show(_ feedback: SoundDevicesFeedback) {
        MainActor.assumeIsolated {
            let hud = GlassHUD.shared
            switch feedback {
            case .switchedOutput(let device, let volume, let muted):
                let level = muted ? nil : volume
                hud.show(symbol: device.symbolName(), title: device.name,
                         subtitle: muted ? "Output · Muted" : level.map { "Output · Volume \(SystemFormat.percent($0))" } ?? "Output",
                         level: level)
            case .onlyOutput(let device):
                hud.show(symbol: device.symbolName(), title: device.name, subtitle: "The only output to switch to")
            case .noOutputs(let chosen):
                hud.show(symbol: "speaker.slash.fill", title: "No Output to Switch To",
                         subtitle: chosen ? "None of the chosen outputs is connected" : nil)
            case .switchFailed(let device):
                hud.show(symbol: "exclamationmark.triangle.fill", title: "Couldn't Switch Output", subtitle: device.name)
            case .inputSwitchFailed(let device):
                hud.show(symbol: "exclamationmark.triangle.fill", title: "Couldn't Switch Input", subtitle: device.name)
            case .micsMuted(let silenced, let unmutable):
                // Still on when nothing could be muted: a microphone that connects next is muted.
                let failed = silenced.isEmpty && !unmutable.isEmpty
                hud.show(symbol: failed ? "exclamationmark.triangle.fill" : "mic.slash.fill",
                         title: failed ? "Couldn't Mute Microphones" : "Microphones Muted",
                         subtitle: Self.muteSubtitle(silenced: silenced, unmutable: unmutable))
            case .micsStillLive(let names):
                // The mic-slash item says every microphone is muted: say which one isn't.
                hud.show(symbol: "exclamationmark.triangle.fill",
                         title: names.count == 1 ? "Couldn't Mute a Microphone" : "Couldn't Mute \(names.count) Microphones",
                         subtitle: names.formatted(.list(type: .and)))
            case .micsUnmuted:
                hud.show(symbol: "mic.fill", title: "Microphones On", subtitle: "Levels restored")
            case .keptPreferredInput(let device, let replaced):
                hud.show(symbol: device.symbolName(asInput: true), title: device.name,
                         subtitle: replaced.map { "Preferred over \($0.name)" } ?? "Preferred microphone")
            case .guardedSpeakers(let fallback, let action):
                switch action {
                case .lower(let level):
                    hud.show(symbol: "speaker.wave.1.fill", title: "\(fallback.lost.name) Disconnected",
                             subtitle: "\(fallback.speakers.name) turned down to \(SystemFormat.percent(level))", level: level)
                case .mute:
                    hud.show(symbol: "speaker.slash.fill", title: "\(fallback.lost.name) Disconnected",
                             subtitle: "\(fallback.speakers.name) muted")
                case .none:
                    break
                }
            }
        }
    }

    /// "MacBook Pro Microphone", "3 microphones", or which ones couldn't be muted.
    private static func muteSubtitle(silenced: [String], unmutable: [String]) -> String {
        if !unmutable.isEmpty {
            return "Can't mute \(unmutable.formatted(.list(type: .and)))"
        }
        switch silenced.count {
        case 0: return "No microphone connected"
        case 1: return silenced[0]
        default: return "\(silenced.count) microphones"
        }
    }

    // MARK: Mute status item

    private func addMuteItem() {
        guard muteItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "mic.slash", accessibilityDescription: "Microphones muted")
        item.button?.toolTip = "Tinker muted every microphone. Click to unmute."
        item.button?.setAccessibilityHelp("Unmutes every microphone")
        item.button?.target = self
        item.button?.action = #selector(unmuteFromStatusItem)
        muteItem = item
    }

    private func removeMuteItem() {
        guard let muteItem else { return }
        NSStatusBar.system.removeStatusItem(muteItem)
        self.muteItem = nil
    }

    @objc private func unmuteFromStatusItem() {
        guard state.micsMuted else { return }
        engine.toggleMicMute()
    }

    // MARK: ToyMenuProviding

    var menuGroup: MenuGroup { .sound }

    /// Where the sound is going and where it comes from, named in the rows themselves, then the
    /// microphone mute. Built from the state the engine already published when the menu opens:
    /// no HAL call on main.
    func menuRows(_ context: ToyMenuContext) -> [NSMenuItem] {
        let output = state.outputs.first { $0.uid == state.defaultOutput }
        let input = state.inputs.first { $0.uid == state.defaultInput }
        return [
            context.submenu(Self.rowTitle("Output", output?.name)) { menu in
                // The same switch as the shortcut, so the key is shown on the row that does it.
                menu.addItem(context.item("Switch to Next Output", shortcut: "cycle-output") { [weak self] in
                    self?.engine.cycleOutput()
                })
                menu.addItem(.separator())
                for device in state.outputs { menu.addItem(deviceItem(device, isDefault: device.uid == state.defaultOutput, context: context) { [weak self] in
                    self?.pickOutput(uid: $0)
                }) }
                if state.outputs.isEmpty { menu.addItem(context.placeholder("No outputs")) }
            },
            context.submenu(Self.rowTitle("Input", input?.name)) { menu in
                for device in state.inputs { menu.addItem(deviceItem(device, isDefault: device.uid == state.defaultInput, context: context) { [weak self] in
                    self?.pickInput(uid: $0)
                }) }
                if state.inputs.isEmpty { menu.addItem(context.placeholder("No microphones")) }
            },
            context.item("Mute All Microphones", shortcut: "mute-microphones", checked: state.micsMuted) { [weak self] in
                self?.engine.toggleMicMute()
            },
        ]
    }

    /// "Output: MacBook Pro Speakers", or just "Output" with nothing selected.
    private static func rowTitle(_ kind: String, _ device: String?) -> String {
        device.map { "\(kind): \($0)" } ?? kind
    }

    /// While the microphones are muted: the same item the menu bar shows, one click to undo.
    func menuStatuses(_ context: ToyMenuContext) -> [ToyMenuStatus] {
        guard state.micsMuted else { return [] }
        return [context.status("Microphones muted — click to unmute") { [weak self] in
            guard let self, self.state.micsMuted else { return }
            self.engine.toggleMicMute()
        }]
    }

    private func deviceItem(_ device: SoundDevice, isDefault: Bool, context: ToyMenuContext,
                            pick: @escaping (String) -> Void) -> NSMenuItem {
        let uid = device.uid
        return context.item(device.name, checked: isDefault) { pick(uid) }
    }

    private func pickOutput(uid: String) {
        guard uid != state.defaultOutput else { return }
        engine.selectOutput(uid: uid)
    }

    private func pickInput(uid: String) {
        guard uid != state.defaultInput else { return }
        engine.selectInput(uid: uid)
    }
}

// MARK: ToyStoredSettingsProviding

extension SoundDevicesToy: ToyStoredSettingsProviding {
    /// Every setting lives in defaults and reaches a running toy through
    /// `soundDevicesSettingsChanged`, so the page needs no instance and stays editable while off.
    static func makeStoredSettingsView() -> AnyView {
        AnyView(SoundDevicesSettingsView())
    }
}

extension Notification.Name {
    /// Posted on main after the Sound Devices page saves a change.
    static let soundDevicesSettingsChanged = Notification.Name("dev.tinker.sound-devices.settingsChanged")
}
