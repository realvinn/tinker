import AppKit
import TinkerCore

/// The Displays rows in the Tinker menu's Screen section: for each monitor DDC can drive, one row
/// that is a small view (its name, a brightness slider, and a volume slider with a mute button
/// where the monitor has them); for a monitor it can't drive, a greyed line that says so. Built
/// when the menu opens from what the manager already holds, so opening the menu never touches the
/// bus. A menu is glass already (Glass.swift), so the view draws plain controls and nothing of its
/// own behind them.
///
/// The sliders are live while the menu is open: each movement updates the cache at once and the
/// monitor's worker coalesces the writes. The view does not follow changes made elsewhere while
/// the menu is open (a shortcut pressed meanwhile); the next open shows them.
@MainActor
enum DisplaysMenu {
    static func rows(manager: DisplayManager, context: ToyMenuContext) -> [NSMenuItem] {
        var rows: [NSMenuItem] = []
        for entry in manager.entries where !entry.isBuiltIn {
            if entry.controlsBrightness || entry.controlsVolume {
                rows.append(controls(for: entry, manager: manager))
            } else if let note = entry.state.status.menuNote {
                rows.append(context.placeholder("\(MenuPlan.truncated(entry.name, limit: 32)) — \(note)"))
            }
        }
        return rows
    }

    private static func controls(for entry: DisplayManager.Entry, manager: DisplayManager) -> NSMenuItem {
        let id = entry.id
        let view = DisplayControlsView(
            name: entry.name,
            brightness: entry.controlsBrightness ? entry.state.brightness?.fraction : nil,
            volume: entry.controlsVolume ? entry.state.volume?.fraction : nil,
            muted: entry.controlsVolume ? entry.state.muted : nil,
            onBrightness: { [weak manager] in manager?.setLevel($0, .brightness, on: id) },
            onVolume: { [weak manager] in manager?.setLevel($0, .volume, on: id) },
            onMute: { [weak manager] in manager?.toggleMute(on: id) },
            isMuted: { [weak manager] in manager?.entry(id)?.state.muted })
        let item = NSMenuItem()
        item.view = view
        return item
    }
}

/// One monitor's controls as a menu item's view.
@MainActor
final class DisplayControlsView: NSView {
    private static let width: CGFloat = 264
    private static let inset: CGFloat = 14
    private static let topInset: CGFloat = 6
    private static let bottomInset: CGFloat = 7

    private let onBrightness: (Double) -> Void
    private let onVolume: (Double) -> Void
    private let onMute: () -> Bool?
    private let isMuted: () -> Bool?

    private var brightnessLabel: NSTextField?
    private var volumeLabel: NSTextField?
    private var muteButton: NSButton?
    private var volumeSlider: NSSlider?
    private var muted: Bool
    private let displayName: String

    init(name: String, brightness: Double?, volume: Double?, muted: Bool?,
         onBrightness: @escaping (Double) -> Void, onVolume: @escaping (Double) -> Void,
         onMute: @escaping () -> Bool?, isMuted: @escaping () -> Bool?) {
        self.onBrightness = onBrightness
        self.onVolume = onVolume
        self.onMute = onMute
        self.isMuted = isMuted
        self.muted = muted ?? false
        self.displayName = name
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 60))

        let title = NSTextField(labelWithString: MenuPlan.truncated(name, limit: 36))
        title.font = .systemFont(ofSize: 11, weight: .medium)
        title.textColor = .secondaryLabelColor
        title.lineBreakMode = .byTruncatingTail

        var rows: [NSView] = [title]
        if let brightness {
            let icon = Self.icon("sun.max", label: "Brightness")
            let (slider, label) = makeSlider(value: brightness, action: #selector(brightnessMoved(_:)),
                                             accessibility: "Brightness of \(name)")
            brightnessLabel = label
            rows.append(row(icon, slider, label))
        }
        if let volume {
            let button = NSButton(image: Self.speaker(volume: volume, muted: self.muted), target: self,
                                  action: #selector(muteClicked(_:)))
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.contentTintColor = .secondaryLabelColor
            button.isEnabled = muted != nil
            button.widthAnchor.constraint(equalToConstant: 18).isActive = true
            muteButton = button
            updateMuteAccessibility()
            let (slider, label) = makeSlider(value: volume, action: #selector(volumeMoved(_:)),
                                             accessibility: "Volume of \(name)")
            volumeSlider = slider
            volumeLabel = label
            rows.append(row(button, slider, label))
        }

        // Laid out by hand around the stack's own fitting height: a menu item's view is sized by
        // its frame, and auto layout pins on the view itself (a width, top and bottom constraints
        // against the frame the menu sets) can fight the menu over the height.
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        let contentWidth = Self.width - 2 * Self.inset
        stack.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        for case let row as NSStackView in rows {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        let content = stack.fittingSize
        let height = ceil(content.height) + Self.topInset + Self.bottomInset
        setFrameSize(NSSize(width: Self.width, height: height))
        stack.frame = NSRect(x: Self.inset, y: Self.bottomInset, width: contentWidth, height: ceil(content.height))
        addSubview(stack)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func row(_ icon: NSView, _ slider: NSSlider, _ label: NSTextField) -> NSStackView {
        let row = NSStackView(views: [icon, slider, label])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    private func makeSlider(value: Double, action: Selector, accessibility: String) -> (NSSlider, NSTextField) {
        let slider = NSSlider(value: value, minValue: 0, maxValue: 1, target: self, action: action)
        slider.isContinuous = true
        slider.controlSize = .small
        slider.setAccessibilityLabel(accessibility)
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let label = NSTextField(labelWithString: SystemFormat.percent(value))
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        label.textColor = .secondaryLabelColor
        label.alignment = .right
        label.widthAnchor.constraint(equalToConstant: 34).isActive = true
        return (slider, label)
    }

    private static func icon(_ symbol: String, label: String) -> NSImageView {
        let view = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage())
        view.contentTintColor = .secondaryLabelColor
        view.widthAnchor.constraint(equalToConstant: 18).isActive = true
        return view
    }

    private static func speaker(volume: Double, muted: Bool) -> NSImage {
        let hud = DisplayHUD.volume(level: volume, muted: muted, displayName: "")
        let symbol = hud.symbol.replacingOccurrences(of: ".fill", with: "")
        return NSImage(systemSymbolName: symbol, accessibilityDescription: muted ? "Muted" : "Volume") ?? NSImage()
    }

    @objc private func brightnessMoved(_ sender: NSSlider) {
        brightnessLabel?.stringValue = SystemFormat.percent(sender.doubleValue)
        onBrightness(sender.doubleValue)
    }

    @objc private func volumeMoved(_ sender: NSSlider) {
        volumeLabel?.stringValue = SystemFormat.percent(sender.doubleValue)
        onVolume(sender.doubleValue)
        // A louder volume unmutes, which the manager did; show what it holds now.
        muted = isMuted() ?? muted
        muteButton?.image = Self.speaker(volume: sender.doubleValue, muted: muted)
        updateMuteAccessibility()
    }

    @objc private func muteClicked(_ sender: NSButton) {
        guard let nowMuted = onMute() else { return }
        muted = nowMuted
        muteButton?.image = Self.speaker(volume: volumeSlider?.doubleValue ?? 0, muted: muted)
        updateMuteAccessibility()
    }

    /// The button's label says what activating it does now, so VoiceOver doesn't offer "Mute" for a
    /// display that already is.
    private func updateMuteAccessibility() {
        muteButton?.setAccessibilityLabel("\(muted ? "Unmute" : "Mute") \(displayName)")
    }
}
