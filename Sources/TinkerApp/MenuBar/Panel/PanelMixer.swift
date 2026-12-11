import AppKit
import SwiftUI
import TinkerCore

// MARK: - Mixer page

/// The Mixer page of the Tinker panel: per-app volume and output in the panel's own cards, in
/// place of the tiles, with a back button. Read from the `AudioMixerState` that Per-App Audio's toy
/// owns, so nothing here keeps a copy.
///
/// Menus (an app's "…" and its output) are popped through `actions.popMenu`, as every other menu in
/// the panel is: the panel's outside-click watch knows to leave a tracking menu alone, which it
/// can't know of a SwiftUI `Menu` or context menu, whose rows may sit outside the window.
struct MixerPage: View {
    @ObservedObject var state: AudioMixerState
    let model: TinkerPanelModel
    let actions: TinkerPanelActions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MixerHeader(back: model.closeMixer)
            if let notice = state.banner {
                PanelCard(padding: 10) {
                    CaptureNoticeRow(notice: notice) { state.onOpenCaptureSettings?() }
                }
            }
            if state.rows.isEmpty {
                EmptyMixer()
            } else {
                ForEach(state.rows) { row in
                    MixerAppCard(row: row, state: state, actions: actions)
                }
            }
            if !state.devices.isEmpty {
                // Output devices an app is routed to that aren't the default: macOS has no volume
                // control for these.
                Text("Devices")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
                PanelCard(padding: 10) {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(state.devices) { device in
                            MixerDeviceRow(device: device, state: state)
                        }
                    }
                }
            }
            if state.hiddenCount > 0 || state.showHidden {
                Button(state.showHidden ? "Leave Out Hidden Apps" : "Show Hidden Apps (\(state.hiddenCount))") {
                    state.toggleShowHidden()
                }
                .buttonStyle(PressStyle())
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
            }
        }
        .padding(12)
        .frame(width: TinkerPanelView.width)
    }
}

private struct MixerHeader: View {
    let back: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            PanelRoundButton(symbol: "chevron.left", size: 26, help: "Back", action: back)
            Text("Mixer").font(.system(size: 15, weight: .semibold))
            Spacer()
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }
}

private struct EmptyMixer: View {
    var body: some View {
        PanelCard(padding: 18) {
            VStack(spacing: 6) {
                Image(systemName: "waveform")
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text("No apps playing audio").font(.system(size: 12, weight: .medium))
                Text("An app shows up here while it plays sound.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - An app

/// One app: its icon and name with the output it plays through, a mute button and a "…", then its
/// volume slider (past the 100% notch is boost) and, for an app being heard, its level.
private struct MixerAppCard: View {
    let row: AudioMixerState.Row
    @ObservedObject var state: AudioMixerState
    let actions: TinkerPanelActions

    var body: some View {
        PanelCard(padding: 10) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    // A hidden row (shown by Show Hidden Apps) dims its icon and name only, beside
                    // the eye.slash badge, so its caption lines keep their contrast.
                    AppIcon(key: row.key, pid: row.ownerPID, size: 30)
                        .opacity(row.isHidden ? 0.6 : 1)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Text(row.name)
                                .font(.system(size: 13, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .opacity(row.isHidden ? 0.6 : 1)
                            if row.isPinned {
                                Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(.secondary)
                                    .help("Pinned: always in the mixer")
                                    .accessibilityLabel("Pinned")
                            }
                            if row.isHidden {
                                Image(systemName: "eye.slash").font(.system(size: 9)).foregroundStyle(.secondary)
                                    .help("Hidden")
                                    .accessibilityLabel("Hidden")
                            }
                        }
                        RouteButton(symbol: routeSymbol, title: routeTitle, name: row.name) {
                            actions.popMenu(MixerMenus.routes(for: row, state: state), false)
                        }
                        .disabled(row.isBypassed)
                    }
                    Spacer(minLength: 4)
                    PanelRoundButton(symbol: "ellipsis", size: 26, help: "More for \(row.name)") {
                        actions.popMenu(MixerMenus.actions(for: row, state: state), false)
                    }
                    PanelRoundButton(symbol: row.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", size: 26,
                                     filled: row.muted, help: row.muted ? "Unmute \(row.name)" : "Mute \(row.name)") {
                        state.toggleMute(key: row.key)
                    }
                    .disabled(row.isBypassed)
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        VolumeBar(label: "\(row.name) volume", volume: row.volume, muted: row.muted,
                                  scale: .app) {
                            state.setVolume($0, key: row.key)
                        }
                        PercentLabel(volume: row.volume, muted: row.muted)
                    }
                    if row.tap?.isRunning == true {
                        LevelMeter(key: row.key, meters: state.meters)
                            .padding(.trailing, PercentLabel.width + 8)
                    }
                }
                .disabled(row.isBypassed)
                if row.muted, !row.isBypassed, let end = state.timedMutes[row.key] {
                    Text(end.text(now: Date()))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                if let status = state.status(for: row) {
                    // A problem is marked by the shared warning label; a plain state (switching,
                    // retrying, not controlled) keeps the same secondary caption with no icon.
                    Group {
                        if status.isProblem {
                            WarningLabel(status.text)
                        } else {
                            Text(status.text)
                        }
                    }
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .font(.system(size: 11))
                }
            }
        }
    }

    /// The chosen device's own transport symbol (Sound Devices' icon for it): "Default output"
    /// reads as a plain speaker, and so does a saved route whose device is away (its own line says
    /// so).
    private var routeSymbol: String {
        guard let uid = row.outputDeviceUID,
              let device = state.outputDevices.first(where: { $0.uid == uid }) else { return "hifispeaker.fill" }
        return device.symbolName
    }

    private var routeTitle: String {
        guard let uid = row.outputDeviceUID else { return "Default output" }
        return state.outputDevices.first(where: { $0.uid == uid })?.name
            ?? state.disconnectedRouteLabel(for: row)
            ?? "Default output"
    }
}

/// "⌁ MacBook Pro Speakers ⌃⌄": where the app plays, and the way to change it.
private struct RouteButton: View {
    let symbol: String
    let title: String
    let name: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 9, weight: .medium))
                Text(title).font(.system(size: 11)).lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 7, weight: .bold))
            }
            .foregroundStyle(isEnabled ? .secondary : .tertiary)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help("Choose where \(name) plays")
        .accessibilityLabel("\(name) output")
        .accessibilityValue(title)
    }
}

// MARK: - A device

private struct MixerDeviceRow: View {
    let device: AudioMixerState.DeviceRow
    @ObservedObject var state: AudioMixerState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: device.muted ? "speaker.slash.fill" : "hifispeaker.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(device.name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            HStack(spacing: 8) {
                VolumeBar(label: "\(device.name) volume", volume: device.volume, muted: device.muted,
                          scale: .device) {
                    state.setDeviceVolume($0, uid: device.uid)
                }
                PercentLabel(volume: device.volume, muted: device.muted)
            }
        }
    }
}

// MARK: - Menus

/// An app's two menus as the NSMenu items the panel pops (`TinkerPanelActions.popMenu`): the rows
/// of its "…" menu and of its output picker, acting on the `AudioMixerState`.
@MainActor
private enum MixerMenus {
    static func actions(for row: AudioMixerState.Row, state: AudioMixerState) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        // A timed mute ends with a plain unmute (or any other mute change) too.
        for choice in TimedMuteChoice.allCases {
            let item = MenuAction.item(title: choice.title) { state.mute(key: row.key, for: choice) }
            item.isEnabled = !(row.isBypassed || (choice == .untilQuit && state.runningPID(for: row.key) == nil))
            items.append(item)
        }
        items.append(.separator())
        items.append(MenuAction.item(title: row.isPinned ? "Unpin" : "Pin to Mixer") {
            state.setPinned(!row.isPinned, key: row.key)
        })
        items.append(MenuAction.item(title: row.isHidden ? "Unhide" : "Hide") {
            state.setHidden(!row.isHidden, key: row.key)
        })
        let reset = MenuAction.item(title: "Reset to Default") { state.reset(key: row.key) }
        reset.isEnabled = !row.settings.isDefault
        items.append(reset)
        items.append(.separator())
        // Settings lists these too (Per-App Audio › Never Controlled).
        items.append(MenuAction.item(title: row.isBypassed ? "Allow Control" : "Never Control") {
            state.setBypassed(!row.isBypassed, key: row.key)
        })
        return items
    }

    static func routes(for row: AudioMixerState.Row, state: AudioMixerState) -> [NSMenuItem] {
        func choice(_ title: String, symbol: String, uid: String?) -> NSMenuItem {
            let item = MenuAction.item(title: title) { state.setRoute(uid, key: row.key) }
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            if row.outputDeviceUID == uid { item.state = .on }
            return item
        }
        var items = [NSMenuItem.sectionHeader(title: "Play \(row.name) through")]
        items.append(choice("Default output", symbol: "hifispeaker.fill", uid: nil))
        items += state.outputDevices.map { choice($0.name, symbol: $0.symbolName, uid: $0.uid) }
        // A saved route whose device is away keeps its entry, so the choice that is made still shows.
        if let away = state.disconnectedRouteLabel(for: row) {
            items.append(choice(away, symbol: "exclamationmark.triangle", uid: row.outputDeviceUID))
        }
        return items
    }
}
