import AppKit
import SwiftUI
import TinkerCore

/// Settings ▸ Permissions: every macOS permission Tinker can use, on one page. For each: whether
/// it is allowed right now, what Tinker does with it in plain words, which toys use it (and which
/// of those are on), and a button to its page in System Settings ▸ Privacy & Security.
///
/// Automation is per app, so it gets a row for each app Tinker sends Apple Events to that is
/// installed; macOS only answers for apps that are running. Paste from Other Apps has more
/// answers than allowed-or-not and no toy is stopped by it, so it has a section of its own too.
///
/// The answers are read when the page appears and whenever its window becomes active again
/// (the way back from System Settings, or Settings reopened on this page), off the main thread:
/// the TCC and Apple Events lookups are synchronous round trips. Nothing polls, and nothing runs
/// while the window is closed. A standard grouped Form, no glass of its own.
struct PermissionsPane: View {
    let manager: ToyManager
    @StateBox private var status = PermissionsStatus()
    /// This page's window is key. Keyed to the window rather than to Tinker becoming active: the
    /// Settings window keeps its view while closed, and app activations (the mixer, Eject Helper,
    /// the editor) mustn't re-read a page nobody can see.
    @Environment(\.appearsActive) private var appearsActive

    /// Toys that use a permission their descriptor doesn't list, because they run without it:
    /// the Touch Bar's visualizer listens to system audio, and Clean Mode's helper, which Tinker
    /// starts, blocks the keyboard and trackpad on Tinker's Accessibility grant (listed here
    /// rather than in its descriptor, so switching it on doesn't ask).
    private static let alsoUsedBy: [Permission: Set<String>] = [
        .audioCapture: [TouchBarToy.descriptor.id],
        .accessibility: [CleanModeToy.descriptor.id],
    ]
    /// Toys that switch the Bluetooth controller (Bluetooth Sleep). Like the clipboard and Automation
    /// it is not a `Permission`: no descriptor needs it to start and Tinker has no way to ask for it
    /// or to read the answer, so the page only says what it is for and where to look.
    private static let bluetoothUsers: Set<String> = [BluetoothSleepToy.descriptor.id]
    /// Toys that send Apple Events (no descriptor declares Automation: it is asked per app, on
    /// first use, and never stops a toy from starting).
    private static let automationUsers: Set<String> = [TouchBarToy.descriptor.id, QuickActionsToy.descriptor.id]
    /// Toys that read what was copied in another app: Clipboard History to remember it, and the
    /// two that paste through the clipboard (`TransientPaste`) to put it back afterwards.
    private static let pasteboardUsers: Set<String> = [
        ClipboardHistoryToy.descriptor.id, QuickActionsToy.descriptor.id, DictationToy.descriptor.id,
    ]

    var body: some View {
        // "Used by" names toys in the sidebar's order.
        let toys = MenuPlacement.listOrder(manager.descriptors)
        Form {
            Section {
                Text("Tinker only asks for a permission when a toy that needs it is on. You can change each one in System Settings › Privacy & Security; this page shows what macOS says right now.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Permission.allCases, id: \.self) { permission in
                PermissionSection(
                    permission: permission,
                    status: status.status(of: permission),
                    uses: PermissionsOverview.uses(of: permission, also: Self.alsoUsedBy[permission] ?? [],
                                                   in: toys, isOn: manager.isEnabled(id:)))
            }
            PasteboardSection(
                access: status.pasteboard,
                uses: PermissionsOverview.uses(ofToys: Self.pasteboardUsers, in: toys, isOn: manager.isEnabled(id:)),
                recorderIsOn: manager.isEnabled(id: ClipboardHistoryToy.descriptor.id))
            BluetoothSection(
                uses: PermissionsOverview.uses(ofToys: Self.bluetoothUsers, in: toys, isOn: manager.isEnabled(id:)))
            AutomationSection(
                status: status,
                uses: PermissionsOverview.uses(ofToys: Self.automationUsers, in: toys,
                                               isOn: manager.isEnabled(id:)))
        }
        .formStyle(.grouped)
        // On appearing, and each time the window becomes key again: back from System Settings, or
        // Settings reopened on this page. A page that appears in a window that isn't key yet is
        // read anyway, so it never sits at "Checking…"; `refresh` folds the two into one reading.
        .onChange(of: appearsActive, initial: true) { _, active in
            if active || !status.hasReading { status.refresh() }
        }
    }
}

// MARK: - One permission

private struct PermissionSection: View {
    let permission: Permission
    let status: PermissionStatus
    let uses: [PermissionUse]

    var body: some View {
        let blocked = PermissionsOverview.blocked(uses, status: status)
        Section {
            PermissionHeader(title: permission.title, symbol: permission.symbol, reason: permission.reason) {
                StatusBadge(status: status, needed: !blocked.isEmpty)
            }
            LabeledContent("Used by", value: uses.isEmpty ? "No toy" : PermissionsOverview.usedBySummary(uses))
            HStack {
                Spacer()
                Button("Open System Settings") { PermissionsManager.openSettings(for: permission) }
                    // Several buttons share the title: say which page each one opens.
                    .accessibilityLabel("Open \(permission.title) in System Settings")
            }
        } footer: {
            if !blocked.isEmpty {
                WarningLabel("\(PermissionsOverview.usedBySummary(blocked)) \(blocked.count == 1 ? "is on and needs" : "are on and need") this.")
            } else if permission == .audioCapture, status == .notAsked {
                Text("macOS asks the first time a toy starts listening; there's nothing to allow in advance.")
            } else if permission == .microphone, status == .notAsked {
                Text("macOS asks the first time you dictate; there's nothing to allow in advance.")
            }
        }
    }
}

/// Symbol, name and the plain-language reason, with the status on the trailing edge.
private struct PermissionHeader<Trailing: View>: View {
    let title: String
    let symbol: String
    let reason: String
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 20))
                    .foregroundStyle(.tint)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(reason)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.vertical, 2)
    }
}

private struct StatusBadge: View {
    let status: PermissionStatus
    /// A toy that needs it is on, so "not allowed" is a problem rather than a fact.
    let needed: Bool

    var body: some View {
        switch status {
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Checking…").foregroundStyle(.secondary)
            }
        case .allowed:
            AllowedLabel()
        case .notAllowed:
            NotAllowedLabel(needed: needed)
        case .notAsked:
            Label("Not asked yet", systemImage: "circle.dashed").foregroundStyle(.secondary)
        }
    }
}

/// "Allowed": the check carries the green and the text keeps the label colour. Green text is about
/// 2:1 on the light form, fainter than the orange `WarningLabel` replaced.
private struct AllowedLabel: View {
    var body: some View {
        Label {
            Text("Allowed")
        } icon: {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        }
    }
}

/// "Not allowed". While a toy that needs it is on, the mark turns orange and the text takes the
/// primary colour: orange text itself is too faint on the light form (see `WarningLabel`).
private struct NotAllowedLabel: View {
    let needed: Bool

    var body: some View {
        Label {
            Text("Not allowed").foregroundStyle(needed ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
        } icon: {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(needed ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
        }
    }
}

private extension Permission {
    var symbol: String {
        switch self {
        case .accessibility: return "accessibility"
        case .screenRecording: return "rectangle.dashed.badge.record"
        case .audioCapture: return "waveform"
        case .microphone: return "mic"
        }
    }

    /// What Tinker does with it, in the words a person would use.
    var reason: String {
        switch self {
        case .accessibility:
            return "Lets Tinker act in other apps for you: Auto Clicker's clicks, Touch Bar buttons that press keys or type text, Always On Top finding the window you pin, Window Layout moving and resizing the focused window, Clean Mode locking the keyboard and trackpad while you clean, Quick Actions pasting plain text, Clipboard History pasting the item you pick, and Dictation typing what you say."
        case .screenRecording:
            return "Lets Always On Top show a live copy of the window you pin, and Screen Tools capture the area you drag over for its commands. Only what's pinned or dragged over; nothing is recorded or saved."
        case .audioCapture:
            return "Lets Per-App Audio change each app's volume, mute it or play it through another speaker, and the Touch Bar visualizer move with the music. The sound is changed as it plays; nothing is recorded."
        case .microphone:
            return "Lets Dictation hear you while you dictate, and only then. What it hears is streamed to the speech server you set in Dictation's settings, which turns it into text; Tinker records and keeps nothing."
        }
    }
}

// MARK: - Paste from Other Apps

/// macOS's say over reading what was copied in another app (`NSPasteboard.accessBehavior`). Not a
/// `Permission`: it has four answers, nothing can be requested up front, and it stops no toy from
/// starting; Clipboard History just records nothing until it is Allow.
private struct PasteboardSection: View {
    /// Nil until read.
    let access: ClipboardAccessState?
    let uses: [PermissionUse]
    /// Clipboard History is on: the one toy that does nothing at all without this.
    let recorderIsOn: Bool

    var body: some View {
        let blocked = recorderIsOn && access.map { !$0.canRead } == true
        Section {
            PermissionHeader(title: "Paste from Other Apps", symbol: "doc.on.clipboard",
                             reason: "Lets Clipboard History remember what you copy in other apps. Quick Actions' Paste as Plain Text and Dictation's pasting read the clipboard too, to put it back the way it was.") {
                badge(needed: blocked)
            }
            LabeledContent("Used by", value: uses.isEmpty ? "No toy" : PermissionsOverview.usedBySummary(uses))
            HStack {
                Spacer()
                Button("Open System Settings") { PermissionsManager.openPasteboardSettings() }
                    .accessibilityLabel("Open Paste from Other Apps in System Settings")
            }
        } footer: {
            if blocked {
                WarningLabel("Clipboard History is on and records nothing until this is set to Allow.\(access == .notAsked ? " macOS lists Tinker there once it has asked: use Allow Access on Clipboard History's page." : "")")
            } else if access == .notAsked {
                Text("macOS hasn't been asked for Tinker yet, and lists it there once it has. Clipboard History's page has the button that asks.")
            } else if access == .ask {
                Text("macOS asks each time Tinker reads the clipboard. Clipboard History reads nothing rather than interrupt every copy.")
            }
        }
    }

    @ViewBuilder private func badge(needed: Bool) -> some View {
        switch access {
        case nil:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Checking…").foregroundStyle(.secondary)
            }
        case .allowed:
            AllowedLabel()
        case .denied:
            NotAllowedLabel(needed: needed)
        case .ask:
            Label("Asks every time", systemImage: "questionmark.circle").foregroundStyle(.secondary)
        case .notAsked:
            Label("Not asked yet", systemImage: "circle.dashed").foregroundStyle(.secondary)
        }
    }
}

// MARK: - Bluetooth

/// Bluetooth Sleep switches the Bluetooth controller off at sleep and on at wake. Its Info.plist
/// carries a Bluetooth usage description, in case macOS asks the first time it acts. There is no
/// public way to read or request that answer for the calls it makes (they are IOBluetooth's power
/// switch, not CoreBluetooth), so this row has no status, only the reason and the way to the page.
private struct BluetoothSection: View {
    let uses: [PermissionUse]

    var body: some View {
        Section {
            PermissionHeader(title: "Bluetooth", symbol: "wave.3.right",
                             reason: "Lets Bluetooth Sleep switch Bluetooth off while the Mac sleeps and back on when it wakes. It doesn't connect to, scan for or read anything from your devices.") {
                EmptyView()
            }
            LabeledContent("Used by", value: uses.isEmpty ? "No toy" : PermissionsOverview.usedBySummary(uses))
            HStack {
                Spacer()
                Button("Open System Settings") { PermissionsManager.openBluetoothSettings() }
                    .accessibilityLabel("Open Bluetooth in System Settings")
            }
        } footer: {
            Text("macOS may ask the first time Bluetooth Sleep switches Bluetooth, and lists Tinker there once it has.")
        }
    }
}

// MARK: - Automation

/// One row per app Tinker sends Apple Events to, each with macOS's answer for it.
private struct AutomationSection: View {
    let status: PermissionsStatus
    let uses: [PermissionUse]

    var body: some View {
        let denied = status.automationTargets.filter { status.automation[$0.bundleID] == .denied }
        let blocked = denied.isEmpty ? [] : uses.filter(\.isOn)
        Section {
            PermissionHeader(title: "Automation", symbol: "applescript",
                             reason: "Lets the Touch Bar read and control other apps: what's playing in Spotify and Music, video in Safari and Chrome, Terminal's colours, and any AppleScript you put on a button. Quick Actions uses it for Dark Mode and Empty Trash. macOS asks once for each app, the first time.") {
                EmptyView()
            }
            if !status.hasReading {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Checking…").foregroundStyle(.secondary)
                }
            } else if status.automationTargets.isEmpty {
                Text("None of those apps is installed.").foregroundStyle(.secondary)
            }
            ForEach(status.automationTargets) { target in
                LabeledContent {
                    AutomationBadge(status: status.automation[target.bundleID] ?? .checking,
                                    needed: uses.contains(where: \.isOn))
                } label: {
                    HStack(spacing: 8) {
                        if let icon = status.icons[target.bundleID] {
                            Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                                .accessibilityHidden(true)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(target.name)
                            Text(target.purpose).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            LabeledContent("Used by", value: uses.isEmpty ? "No toy" : PermissionsOverview.usedBySummary(uses))
            HStack {
                Spacer()
                Button("Open System Settings") { PermissionsManager.openAutomationSettings() }
                    .accessibilityLabel("Open Automation in System Settings")
            }
        } footer: {
            if !blocked.isEmpty {
                WarningLabel("\(PermissionsOverview.usedBySummary(blocked)) can't control \(denied.map(\.name).joined(separator: " or ")) until you allow it.")
            } else {
                Text("macOS only answers for apps that are running. Buttons with your own AppleScripts may control other apps; they're listed in System Settings once asked.")
            }
        }
    }
}

private struct AutomationBadge: View {
    let status: AutomationStatus
    let needed: Bool

    var body: some View {
        switch status {
        case .checking:
            ProgressView().controlSize(.small)
        case .allowed:
            AllowedLabel()
        case .denied:
            NotAllowedLabel(needed: needed)
        case .notAsked:
            Label("Not asked yet", systemImage: "circle.dashed").foregroundStyle(.secondary)
        case .notRunning:
            Text("Open it to check").foregroundStyle(.secondary)
        case .unknown:
            Text("Unknown").foregroundStyle(.secondary)
        }
    }
}

/// An app Tinker sends Apple Events to.
struct AutomationTarget: Identifiable, Sendable, Equatable {
    let bundleID: String
    let name: String
    let purpose: String
    var id: String { bundleID }

    /// Every app a Tinker feature scripts, in the order the page lists them.
    static let all: [AutomationTarget] = [
        AutomationTarget(bundleID: "com.spotify.client", name: "Spotify", purpose: "What's playing, play/pause and skip"),
        AutomationTarget(bundleID: "com.apple.Music", name: "Music", purpose: "What's playing, play/pause and skip"),
        AutomationTarget(bundleID: "com.apple.Safari", name: "Safari", purpose: "Video playing in a tab"),
        AutomationTarget(bundleID: "com.google.Chrome", name: "Google Chrome", purpose: "Video playing in a tab, switching tabs"),
        AutomationTarget(bundleID: "com.apple.Terminal", name: "Terminal", purpose: "Colour themes and the commands on its menu"),
        AutomationTarget(bundleID: "com.apple.systemevents", name: "System Events", purpose: "Quick Actions' Dark Mode switch"),
        AutomationTarget(bundleID: "com.apple.finder", name: "Finder", purpose: "Quick Actions' Empty Trash count and emptying"),
    ]
}

// MARK: - Reading the answers

/// What macOS says about each permission, read off the main thread on demand. Only the page's
/// latest request lands: an older reading that finishes late is dropped.
@MainActor @Observable
final class PermissionsStatus {
    private(set) var accessibility: PermissionStatus = .checking
    private(set) var screenRecording: PermissionStatus = .checking
    private(set) var audioCapture: PermissionStatus = .checking
    private(set) var microphone: PermissionStatus = .checking
    /// Paste from Other Apps; nil until read.
    private(set) var pasteboard: ClipboardAccessState?
    /// The installed apps among `AutomationTarget.all`, and macOS's answer for each.
    private(set) var automationTargets: [AutomationTarget] = []
    private(set) var automation: [String: AutomationStatus] = [:]
    private(set) var icons: [String: NSImage] = [:]
    private(set) var hasReading = false

    @ObservationIgnored private var generation = 0
    /// When the reading in progress started; nil when none is.
    @ObservationIgnored private var readingSince: ContinuousClock.Instant?
    private static let queue = DispatchQueue(label: "tinker.permissions", qos: .userInitiated)

    func status(of permission: Permission) -> PermissionStatus {
        switch permission {
        case .accessibility: return accessibility
        case .screenRecording: return screenRecording
        case .audioCapture: return audioCapture
        case .microphone: return microphone
        }
    }

    func refresh() {
        // Two triggers at once (the page appearing as its window becomes key) get one reading:
        // one that started under a second ago answers for both. Later ones start afresh.
        if let since = readingSince, since.duration(to: .now) < .seconds(1) { return }
        generation += 1
        let token = generation
        readingSince = .now
        // A property and a defaults read, no round trip, so here on main rather than with the
        // TCC lookups: the same reading Clipboard History makes at every copy.
        let pasteboard = ClipboardAccessState.resolve(
            behavior: NSPasteboard.general.accessBehavior.rawValue,
            readsWithoutAsking: ClipboardSettingsStore(store: DefaultsStore()).load().readsWithoutAsking)
        if self.pasteboard != pasteboard { self.pasteboard = pasteboard }
        Self.queue.async { [weak self] in
            let reading = Reading.lookUp()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == token else { return }
                    self.readingSince = nil
                    self.apply(reading)
                }
            }
        }
    }

    private func apply(_ reading: Reading) {
        // Assign only what changed, so an unchanged answer doesn't redraw the page.
        if accessibility != reading.accessibility { accessibility = reading.accessibility }
        if screenRecording != reading.screenRecording { screenRecording = reading.screenRecording }
        if audioCapture != reading.audioCapture { audioCapture = reading.audioCapture }
        if microphone != reading.microphone { microphone = reading.microphone }
        let targets = reading.installed.map { $0.target }
        if automationTargets != targets { automationTargets = targets }
        if automation != reading.automation { automation = reading.automation }
        for (target, url) in reading.installed where icons[target.bundleID] == nil {
            icons[target.bundleID] = NSWorkspace.shared.icon(forFile: url.path)
        }
        if !hasReading { hasReading = true }
    }

    /// One pass over every lookup, on the background queue.
    private struct Reading: Sendable {
        var accessibility: PermissionStatus
        var screenRecording: PermissionStatus
        var audioCapture: PermissionStatus
        var microphone: PermissionStatus
        var installed: [(target: AutomationTarget, url: URL)]
        var automation: [String: AutomationStatus]

        static func lookUp() -> Reading {
            let installed = AutomationTarget.all.compactMap { target in
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: target.bundleID).map { (target: target, url: $0) }
            }
            var automation: [String: AutomationStatus] = [:]
            for (target, _) in installed {
                automation[target.bundleID] = PermissionsManager.lookUpAutomation(bundleID: target.bundleID)
            }
            return Reading(
                accessibility: AXIsProcessTrusted() ? .allowed : .notAllowed,
                screenRecording: CGPreflightScreenCaptureAccess() ? .allowed : .notAllowed,
                audioCapture: PermissionStatus(PermissionsManager.lookUpAudioCaptureState().access),
                microphone: PermissionsManager.microphoneAccess(),
                installed: installed,
                automation: automation)
        }
    }
}
