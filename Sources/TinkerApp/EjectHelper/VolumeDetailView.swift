import AppKit
import SwiftUI
import TinkerCore

/// One volume's pane: its identity, the Eject action in the toolbar, the last eject's result,
/// and — once a scan ran — the processes keeping it busy.
struct VolumeDetailView: View {
    @ObservedObject var model: EjectHelperModel
    let volume: EjectableVolume
    @StateBox private var confirmQuitAll = false
    /// The row whose Force Quit waits for its confirmation.
    @StateBox private var pendingForceQuit: BlockingProcess?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            if model.isEjecting {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Ejecting…").foregroundStyle(.secondary)
                }
            }
            if !model.status.isEmpty {
                Text(model.status)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    // Not fixedSize(vertical:): inside the split view's sizing pass that reports a
                    // huge ideal height and pushes the whole window content off-screen (measured).
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            blockersSection
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationSubtitle(volume.name)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { model.tryEject(volume) } label: {
                    Label("Eject", systemImage: "eject.fill")
                }
                .labelStyle(.titleAndIcon)
                .buttonStyle(.glassProminent)
                .disabled(model.isEjecting)
                .help("Eject \(volume.name)")
            }
        }
        .confirmationDialog(quitAllTitle, isPresented: $confirmQuitAll, titleVisibility: .visible) {
            Button("Quit All", role: .destructive) { model.quitAll(on: volume) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Each one is asked to quit, then Tinker tries the eject again. Unsaved work in "
                + "those apps may be lost.")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: model.icon(for: volume))
                .resizable()
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(volume.name).font(.title2).bold()
                Text(volume.mountURL.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    @ViewBuilder
    private var blockersSection: some View {
        if !model.blockers.isEmpty {
            HStack(spacing: 8) {
                Text(blockersTitle).font(.headline)
                if model.isScanning { ProgressView().controlSize(.small) }
                Spacer()
                Button("Quit All", role: .destructive) { confirmQuitAll = true }
                    .disabled(signallableCount == 0)
                    .help("Ask every process of yours listed here to quit, then eject again")
            }
            List(model.blockers) { blocker in
                BlockerRow(model: model, volume: volume, blocker: blocker) { pendingForceQuit = blocker }
            }
            .listStyle(.inset)
            .alternatingRowBackgrounds()
            .frame(minHeight: 160)
            // SIGKILL gives the process no chance to save, so it asks first, as the Port Manager
            // does; Quit (SIGTERM) stays one click. On the list, not beside Quit All's dialog.
            .confirmationDialog(pendingForceQuit.map { "Force quit \($0.name)?" } ?? "Force quit?",
                                isPresented: Binding(get: { pendingForceQuit != nil },
                                                     set: { if !$0 { pendingForceQuit = nil } }),
                                titleVisibility: .visible, presenting: pendingForceQuit) { blocker in
                Button("Force Quit", role: .destructive) { model.forceQuit(blocker, on: volume) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("It gets no chance to save. Unsaved work in it will be lost.")
            }
        } else if model.isScanning {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Looking for processes using \(volume.name)…").foregroundStyle(.secondary)
            }
        } else if model.hasScanned {
            ContentUnavailableView {
                Label("Nothing of Yours Is Using It", systemImage: "checkmark.circle")
            } description: {
                Text("No process of yours has files open on \(volume.name). A system service may "
                    + "still be finishing; try the eject again in a moment.")
            } actions: {
                Button("Check Again") { model.scanBlockers(volume) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView {
                Label("Ready to Eject", systemImage: "eject")
            } description: {
                Text("If macOS refuses, Tinker lists what is keeping the volume busy so you can quit it.")
            } actions: {
                Button("Find What's Using It") { model.scanBlockers(volume) }
            }
            // Fill the pane below the header and centre in it: sized to its content, the view sat
            // in the leading half of the 920-wide window, beside a blank right half.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var signallableCount: Int { BlockerList.signallable(model.blockers).count }

    private var blockersTitle: String {
        model.blockers.count == 1 ? "1 process is using this volume"
            : "\(model.blockers.count) processes are using this volume"
    }

    private var quitAllTitle: String {
        signallableCount == 1 ? "Quit the process using \(volume.name)?"
            : "Quit the \(signallableCount) processes using \(volume.name)?"
    }
}

/// A blocking process: who it is, how it uses the volume, and Quit / Force Quit — or, for
/// another user's process, Tinker itself or a macOS service, why Tinker doesn't stop it.
private struct BlockerRow: View {
    @ObservedObject var model: EjectHelperModel
    let volume: EjectableVolume
    let blocker: BlockingProcess
    /// Asks before a Force Quit (the pane shows the confirmation).
    let onForceQuit: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(nsImage: model.icon(for: blocker))
                .resizable()
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(blocker.name).fontWeight(.medium)
                    Text("PID \(String(blocker.pid))").font(.caption).foregroundStyle(.secondary)
                    if blocker.refusedUnmount {
                        // The triangle carries the warning: orange caption text is about 2.3:1.
                        WarningLabel("Refused the unmount").font(.caption)
                    }
                }
                // A process only DiskArbitration named has no lsof record to describe: its badge
                // says it all.
                if blocker.usage != nil {
                    Text(usageLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(blocker.openPath)
                }
                if let message = blocker.refusalMessage, !message.isEmpty {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
                if let note = BlockerAdvice.note(for: blocker) {
                    Label(note, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if blocker.canSignal {
                Button("Quit") { model.quit(blocker, on: volume) }
                    .accessibilityLabel("Quit \(blocker.name)")
                Button("Force Quit…", role: .destructive, action: onForceQuit)
                    .accessibilityLabel("Force quit \(blocker.name)")
            } else if blocker.isOtherUser {
                Text("Needs admin").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }

    private var usageLine: String {
        var line = BlockerAdvice.usageLabel(for: blocker)
        if !blocker.openPath.isEmpty { line += ": " + blocker.openPath }
        if blocker.fileCount > 1 { line += " (+\(blocker.fileCount - 1) more)" }
        return line
    }
}
