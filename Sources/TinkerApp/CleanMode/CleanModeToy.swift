import AppKit
import os
import SwiftUI
import TinkerCore

/// Clean Mode toy: hands the keyboard/trackpad over to the cleaner. Menu
/// command opens a small picker window (duration or ♾ until-unlocked) and
/// launches the standalone `cleanmode` helper (bundled in Contents/Helpers by
/// `make app`), which blocks input system-wide, freezes the Touch Bar
/// renderers, and releases on Touch ID or Esc-hold.
///
/// The helper is a separate process on purpose: it owns the event tap and its
/// own crash-safety (signal handlers thaw the Touch Bar if it's terminated).
/// It is told to spare Tinker (`--spare-pid`): a frozen Tinker would keep every
/// app the mixer controls muted for the whole session, since a muted tap mutes
/// its app until the aggregate goes, whether or not the IO runs. Tinker covers
/// its own Touch Bar with an inert item instead, until the helper exits.
@MainActor
final class CleanModeToy: NSObject, @preconcurrency Toy, @preconcurrency ToyMenuCommand, NSWindowDelegate {
    nonisolated static let descriptor = ToyDescriptor(
        metadata: ToyMetadata(id: "clean-mode", name: "Clean Mode", symbol: "hand.raised",
                              summary: "Block keyboard & trackpad while cleaning. Touch ID unlocks."),
        restCost: .idle)
    private nonisolated static let log = Logger(subsystem: "dev.tinker.app", category: "clean-mode")
    var isEnabled = false

    private var window: NSWindow?
    private var holdsRegular = false

    func activate() {}
    func deactivate() { window?.close() }
    func handleShortcut(id: String) {}

    var menuCommandTitle: String { "Clean Mode…" }

    func runMenuCommand() {
        if window == nil {
            let hosting = NSHostingController(
                rootView: CleanModeDurationView(onStart: { [weak self] seconds in
                    self?.launch(seconds: seconds)
                })
            )
            // Hug the SwiftUI content's ideal size instead of a fixed frame —
            // a fixed size is what produced the dead space under the controls.
            hosting.sizingOptions = [.preferredContentSize]
            let w = CleanModePickerWindow(contentViewController: hosting)
            w.title = "Clean Mode"
            // Chromeless panel: the title bar stays for the close button but is transparent
            // and untitled, with the content running up underneath it.
            w.styleMask = [.titled, .closable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.isReleasedWhenClosed = false
            w.delegate = self
            window = w
        }
        if !holdsRegular {
            holdsRegular = true
            ActivationPolicyCoordinator.shared.acquireRegular()
        } else {
            ActivationPolicyCoordinator.shared.activate()
        }
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if holdsRegular {
            holdsRegular = false
            ActivationPolicyCoordinator.shared.releaseRegular()
        }
    }

    // MARK: launching the helper

    /// The copy `make app` bundles into Contents/Helpers, signed with the app. A bare
    /// `.build/release/TinkerApp` has no bundle around it, so it goes straight to the installed ones.
    private static var bundledHelper: String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/cleanmode").path
    }

    /// Where a hand-built helper may be installed, in priority order after the bundled copy.
    private static let installedHelpers = [
        "~/bin/cleanmode",
        "/usr/local/bin/cleanmode",
        "/opt/homebrew/bin/cleanmode",
    ]

    private static func resolveHelper() -> String? {
        let candidates = [bundledHelper] + installedHelpers.map { NSString(string: $0).expandingTildeInPath }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func launch(seconds: Int?) {
        guard let helper = Self.resolveHelper() else {
            Self.log.error("no cleanmode helper at \(Self.bundledHelper, privacy: .public) or \(Self.installedHelpers.joined(separator: ", "), privacy: .public)")
            presentMissingHelper()
            return
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: helper)
        // One-shot mode: the helper starts the session immediately and quits
        // when it ends. `inf` = open-ended, unlocked via Touch ID / Esc-hold.
        // `--spare-pid`: freeze the Touch Bar's renderers, but not this Tinker (an
        // older helper ignores the flag and freezes it, as before).
        proc.arguments = [seconds.map(String.init) ?? "inf", "--spare-pid", String(getpid())]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        proc.terminationHandler = { finished in
            let crashed = finished.terminationReason == .uncaughtSignal
            let status = finished.terminationStatus
            DispatchQueue.main.async { Self.sessionEnded(crashed: crashed, status: status) }
        }
        // Before the helper starts: Tinker's own bar is inert from the first wipe.
        TouchBarController.shared.lockForCleanMode()
        do {
            try proc.run()
        } catch {
            TouchBarController.shared.unlockAfterCleanMode()
            Self.log.error("launching \(helper, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            presentLaunchFailure(helper: helper, error: error)
            return
        }
        Self.log.notice("session started through \(helper, privacy: .public) (pid \(proc.processIdentifier, privacy: .public))")
        NSSound.beep()
        window?.close()
    }

    /// The helper has exited, however it ended. A clean exit has already thawed what it froze; one
    /// killed by a signal it doesn't catch (SIGKILL, a crash) never ran its thaw, so the Touch Bar's
    /// renderers would stay stopped. SIGCONT is harmless to a process that isn't stopped, so they
    /// get one either way that exit happens.
    private static func sessionEnded(crashed: Bool, status: Int32) {
        TouchBarController.shared.unlockAfterCleanMode()
        guard crashed else {
            log.notice("session ended (helper exit status \(status, privacy: .public))")
            return
        }
        log.error("the helper died from signal \(status, privacy: .public): thawing the Touch Bar renderers")
        for name in ["ControlStrip", "NowPlayingTouchUI"] {
            let pkill = Process()
            pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
            pkill.arguments = ["-CONT", "-U", String(getuid()), "-x", name]
            pkill.standardOutput = FileHandle.nullDevice
            pkill.standardError = FileHandle.nullDevice
            try? pkill.run()
        }
    }

    // MARK: failures

    // Both used to be a bare beep, so a click on a duration card looked like it did nothing. The
    // picker stays open under the alert, ready for another try once the helper is in place.

    private func presentMissingHelper() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Clean Mode’s helper is missing"
        alert.informativeText = """
            The keyboard and trackpad lock runs in a small separate program, cleanmode, and \
            Tinker couldn’t find it inside Tinker.app (Contents/Helpers) or at \
            \(Self.installedHelpers.joined(separator: ", ")).

            To fix it, rebuild Tinker with “make app CLEANMODE_SRC=<cleanmode source folder>”, \
            which bundles the helper. Or build cleanmode yourself and copy it to ~/bin/cleanmode.
            """
        present(alert)
    }

    private func presentLaunchFailure(helper: String, error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Clean Mode couldn’t start"
        alert.informativeText = """
            Tinker found its helper at \(helper) but couldn’t run it: \(error.localizedDescription)

            Rebuild Tinker with “make app” to bundle a fresh helper, or replace that file with a \
            working cleanmode build, then try again.
            """
        present(alert)
    }

    private func present(_ alert: NSAlert) {
        if let window, window.isVisible {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}

/// Duration picker shown in the popup window. `nil` = until unlocked (∞).
/// Esc closes the picker (and ⌘W, through the main menu), as it would a sheet: a chromeless
/// window's only other way out is its small close button.
private final class CleanModePickerWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { performClose(sender) }
}

private struct CleanModeDurationView: View {
    let onStart: (Int?) -> Void

    /// Two equal columns: the four cards sit 2 × 2. An adaptive column fitted three across the
    /// 340 pt panel and left "Until I unlock" alone on a second row.
    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 17))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Clean Mode")
                        .font(.system(size: 14, weight: .semibold))
                    Text("Keyboard & trackpad locked · Touch Bar inert · Touch ID stays live")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 2)

            // One container for all four glass cards, so they share a single backdrop pass
            // instead of one each (measured on 27: one glass backdrop for the grid; the window's
            // only other one is the titlebar's). Spacing matches the grid gap, so the cards stay
            // separate shapes.
            GlassEffectContainer(spacing: 10) {
                LazyVGrid(columns: columns, spacing: 10) {
                    durationCard("30", unit: "seconds", seconds: 30)
                    durationCard("1", unit: "minute", seconds: 60)
                    durationCard("2", unit: "minutes", seconds: 120)
                    infiniteCard
                }
            }

            // Secondary, not tertiary: the way out has to be readable before the input locks
            // (tertiary measured light grey on white in light mode).
            Text("Failsafe: hold Esc for about 2 seconds to unlock at any time.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
        }
        .padding(16)
        .frame(width: 340)
    }

    /// The number over its unit ("30" / "seconds"). A click locks the keyboard and trackpad at
    /// once, so the accessible name says that rather than reading the two lines out.
    private func durationCard(_ value: String, unit: String, seconds: Int) -> some View {
        glassButton {
            onStart(seconds)
        } label: {
            VStack(spacing: 2) {
                Text(value).font(.system(size: 15, weight: .semibold))
                Text(unit).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }
        .accessibilityLabel("Lock keyboard and trackpad for \(value) \(unit)")
    }

    private var infiniteCard: some View {
        glassButton {
            onStart(nil)
        } label: {
            VStack(spacing: 2) {
                Image(systemName: "infinity")
                    .font(.system(size: 15, weight: .semibold))
                Text("Until I unlock").font(.caption2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }
        .symbolRenderingMode(.hierarchical)
        .accessibilityLabel("Lock keyboard and trackpad until you unlock with Touch ID or Esc")
    }

    /// Large Liquid Glass button for one duration card. Untinted: colour stays with the accent
    /// symbol in the header, and the system adapts the glass for Reduce Transparency and
    /// Increase Contrast.
    private func glassButton<Label: View>(
        action: @escaping () -> Void,
        @ViewBuilder label: () -> Label
    ) -> some View {
        Button(action: action) { label() }
            .buttonStyle(.glass)
            .controlSize(.large)
    }
}
