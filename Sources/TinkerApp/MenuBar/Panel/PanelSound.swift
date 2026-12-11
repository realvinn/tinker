import AppKit
import SwiftUI
import TinkerCore

// MARK: - Sound card

/// The panel's Sound card, Control Center's Sound module in Tinker's panel: a title with the level
/// and the way into the Mixer, a tall volume slider with the speaker beside it (a tap on that
/// mutes), and the output and input as chips that pop their device menus.
struct SoundCard: View {
    let sound: TinkerPanelModel.Sound
    let model: TinkerPanelModel
    let actions: TinkerPanelActions

    var body: some View {
        PanelCard(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("Sound").font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 4)
                    // For VoiceOver the slider carries the value; this is the same number, drawn.
                    Text(PanelText.volumeText(level: model.volume.level, muted: model.volume.muted))
                        .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    if sound.hasMixer { MixerPill { model.openMixer() } }
                }
                VolumeControl(volume: model.volume)
                if sound.hasSoundDevices {
                    HStack(spacing: 6) {
                        DeviceChip(symbol: sound.outputSymbol, title: sound.outputName ?? model.volume.deviceName,
                                   help: "Choose the output") {
                            actions.popMenu(model.soundMenu(0), false)
                        }
                        DeviceChip(symbol: sound.micsMuted ? "mic.slash.fill" : "mic.fill",
                                   title: sound.inputName ?? "Input", help: "Choose the microphone") {
                            actions.popMenu(model.soundMenu(1), false)
                        }
                        MicMuteButton(muted: sound.micsMuted) { model.toggleMicrophones() }
                    }
                }
            }
        }
    }
}

/// Control Center's volume slider: a tall capsule whose white fill is the level, with the speaker
/// beside it, which mutes. A click or drag sets the level under the pointer, as the system's does;
/// nothing resets it to a fixed level. The speaker is a button of its own, outside the track, so a
/// click can never mean both. For VoiceOver the track is one slider (`AccessibleSlider`).
private struct VolumeControl: View {
    let volume: PanelOutputVolume
    private static let height: CGFloat = 34

    var body: some View {
        let level = Double(volume.level ?? 0)
        let shown = volume.muted ? 0 : level
        HStack(spacing: 8) {
            Button { volume.toggleMute() } label: {
                Image(systemName: PanelText.volumeSymbol(level: level, muted: volume.muted))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(volume.muted ? Color.white : Color.primary)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: Self.height, height: Self.height)
                    .background(Circle().fill(volume.muted ? AnyShapeStyle(PanelPalette.critical)
                                                           : AnyShapeStyle(PanelInk.well)))
            }
            .buttonStyle(PressStyle())
            .help(volume.muted ? "Unmute" : "Mute")
            .accessibilityLabel(volume.muted ? "Unmute output" : "Mute output")

            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(PanelInk.sliderTrack)
                    if volume.level != nil, shown > 0 {
                        Capsule().fill(PanelInk.sliderFill)
                            .overlay(Capsule().fill(LinearGradient(colors: [Color.white.opacity(0.45), .clear],
                                                                   startPoint: .top, endPoint: .center)))
                            .frame(width: min(w, max(Self.height, w * shown)))
                            .shadow(color: .black.opacity(0.16), radius: 2, y: 1)
                    }
                }
                .contentShape(Capsule())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    guard w > 0, volume.level != nil else { return }
                    volume.set(Float(g.location.x / w))
                })
            }
            .frame(height: Self.height)
            .accessibilityHidden(true)
            .overlay {
                AccessibleSlider(label: "Volume", value: shown * 100, range: 0...100,
                                 valueText: volume.muted ? "Muted" : "\(Int((shown * 100).rounded())) percent",
                                 isEnabled: volume.level != nil) { up in
                    let next = min(1, max(0, level + (up ? 0.0625 : -0.0625)))
                    volume.set(Float(next))
                }
                .allowsHitTesting(false)
            }
        }
    }
}

/// "Mixer ›": the way into per-app volume and output, a page of this panel.
private struct MixerPill: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "slider.vertical.3").font(.system(size: 10, weight: .semibold))
                Text("Mixer").font(.system(size: 11, weight: .semibold))
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(Capsule().fill(PanelInk.well))
        }
        .buttonStyle(PressStyle())
        .help("Mixer: per-app volume and output")
        .accessibilityLabel("Open the Mixer")
    }
}

private struct DeviceChip: View {
    let symbol: String
    let title: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // The name takes what the icon and the arrows leave and is cut with an ellipsis only
            // when it must be; both chips share the row's width equally.
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 11, weight: .medium)).frame(width: 13)
                Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 7, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 7)
            .frame(height: 28)
            .background(Capsule().fill(PanelInk.well))
        }
        .buttonStyle(PressStyle())
        .help(help)
        .accessibilityLabel(help)
        .accessibilityValue(title)
    }
}

private struct MicMuteButton: View {
    let muted: Bool
    let action: () -> Void

    var body: some View {
        PanelRoundButton(symbol: muted ? "mic.slash.fill" : "mic.fill", size: 28, filled: muted,
                         help: muted ? "Unmute all microphones" : "Mute all microphones", action: action)
    }
}

/// A small round button on a well, or filled red with a white glyph when `filled` (a mute that is
/// on). The panel's one button shape for header, mute and menu buttons.
struct PanelRoundButton: View {
    let symbol: String
    var size: CGFloat = 26
    var filled = false
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size > 28 ? 12 : 11, weight: .semibold))
                .foregroundStyle(filled ? Color.white : Color.primary)
                .frame(width: size, height: size)
                .background(Circle().fill(filled ? AnyShapeStyle(PanelPalette.critical) : AnyShapeStyle(PanelInk.well)))
        }
        .buttonStyle(PressStyle())
        .help(help)
        .accessibilityLabel(help)
    }
}
