import AppKit
import TouchBarCore

enum WidgetFactory {
    /// Identifiers must be unique within a bar and stable across a single build of it.
    /// Index-prefixed so two identical items (e.g. two spacers) don't collide, and
    /// generation-stamped so a reused NSTouchBar can't serve a cached item for an
    /// identifier whose content has since changed.
    static func identifier(for item: Item, index: Int, generation: Int) -> NSTouchBarItem.Identifier {
        NSTouchBarItem.Identifier("dev.tinker.touchbar.item.\(generation).\(index).\(item.type.identifierSuffix)")
    }

    static func make(_ item: Item, identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem {
        switch item.type {
        case .escape:
            return escapeItem(identifier: identifier, width: item.width)

        case .button(let title):
            return ButtonItem(
                identifier: identifier,
                title: title,
                icon: item.icon,
                width: item.width,
                background: item.background,
                tap: item.tap,
                longTap: item.longTap,
                weight: item.width == nil ? item.effectiveWeight : nil,
                holdSlide: item.slidesOnHold ? item.holdSlideTarget : nil
            )

        case .shellButton(let script, let interval):
            return ShellButtonItem(
                identifier: identifier,
                script: script,
                interval: interval,
                width: item.width,
                background: item.background,
                tap: item.tap,
                longTap: item.longTap,
                weight: item.width == nil ? item.effectiveWeight : nil
            )

        case .nowPlaying(let maxLength, let controls):
            return NowPlayingItem(identifier: identifier, maxLength: maxLength, controls: controls,
                                  weight: item.effectiveWeight)

        case .albumArt(let sourcePin, let swapGesture):
            return AlbumArtItem(identifier: identifier, sourcePin: sourcePin, swapGesture: swapGesture)

        case .visualizer(let bars, let realtime, let sensitivity):
            return VisualizerItem(identifier: identifier, bars: bars, realtime: realtime,
                                  sensitivity: sensitivity, weight: item.effectiveWeight)

        case .clockBattery(let format):
            return ClockBatteryItem(identifier: identifier, format: format)

        case .muteToggle:
            return MuteToggleItem(identifier: identifier)

        case .chromeControl:
            return ChromeControlItem(identifier: identifier)

        case .desktopControl:
            return DesktopControlItem(identifier: identifier)

        case .terminalColor:
            return TerminalColorItem(identifier: identifier)

        case .zedControl:
            return ZedControlItem(identifier: identifier)

        case .appSwap(let apps):
            return AppSwapButtonItem(identifier: identifier, apps: apps)

        case .clock(let format):
            return ClockItem(
                identifier: identifier,
                format: format,
                width: item.width,
                background: item.background,
                tap: item.tap,
                longTap: item.longTap
            )

        case .battery:
            return BatteryItem(
                identifier: identifier,
                width: item.width,
                background: item.background,
                tap: item.tap,
                longTap: item.longTap
            )

        case .volumeSlider:
            return VolumeSliderItem(identifier: identifier, width: item.width,
                                    weight: item.width == nil ? item.effectiveWeight : nil)

        case .mediaControls:
            return MediaControlsItem(identifier: identifier)

        case .spacer(let size):
            return SpacerItem(identifier: identifier, size: size)

        case .outputDevice(let showName):
            return OutputDeviceItem(identifier: identifier, showName: showName)

        case .micMute:
            return MicMuteItem(identifier: identifier)

        case .keepAwake:
            return KeepAwakeItem(identifier: identifier)

        case .frontAppVolume:
            return FrontAppVolumeItem(identifier: identifier)

        case .systemStats(let readings, let interval):
            return SystemStatsItem(identifier: identifier, readings: readings, interval: interval)

        case .agentUsage(let agent):
            return AgentUsageItem(identifier: identifier, agent: agent)

        case .dictation:
            return DictationItem(identifier: identifier)

        case .unknown(let typeName):
            return unknownItem(identifier: identifier, typeName: typeName)
        }
    }
}
