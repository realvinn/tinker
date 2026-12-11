import AppKit
import SwiftUI
import TinkerCore
import UniformTypeIdentifiers

/// What the Eject Helper sidebar has selected.
enum EjectHelperSection: Hashable {
    /// A volume, by `EjectableVolume.id` (its mount path).
    case volume(String)
    /// The Port Manager.
    case ports
}

/// Backing model for the Eject Helper window: lists ejectable volumes, attempts
/// to eject the selected one, and — on failure — scans + lets the user kill
/// whatever process is holding it open.
@MainActor
final class EjectHelperModel: ObservableObject {
    @Published var volumes: [EjectableVolume] = []
    @Published var selection: EjectHelperSection? {
        didSet {
            guard oldValue != selection else { return }
            blockers = []
            hasScanned = false
            refuser = nil
            status = ""
            // A scan still running belongs to the volume left behind: drop its result.
            scanGeneration += 1
            isScanning = false
        }
    }
    @Published var blockers: [BlockingProcess] = []
    @Published var isScanning = false
    @Published var isEjecting = false
    /// A scan finished for the selected volume, so an empty `blockers` means "none found".
    @Published var hasScanned = false
    @Published var status: String = ""

    private let enumerator = VolumeEnumerator()
    private let scanner = ProcessBlockerScanner()
    /// The process DiskArbitration named on the last failed eject. Rescans after a kill run
    /// lsof only, so it is carried over while it is still the same process.
    private var refuser: BlockingProcess?
    /// Bumped by every scan and selection change; a scan's result is shown only while it is
    /// still the latest, so a slow lsof can't overwrite a newer answer or another volume's pane.
    private var scanGeneration = 0
    private var volumeIcons: [String: NSImage] = [:]
    private var blockerIcons: [Int32: NSImage] = [:]

    var selectedVolumeID: String? {
        if case .volume(let id)? = selection { return id }
        return nil
    }

    func refreshVolumes() {
        volumes = enumerator.ejectableVolumes()
        volumeIcons = Dictionary(uniqueKeysWithValues: volumes.map {
            ($0.id, NSWorkspace.shared.icon(forFile: $0.mountURL.path))
        })
        switch selection {
        case .volume(let id)? where !volumes.contains(where: { $0.id == id }):
            selection = volumes.first.map { .volume($0.id) }
        case nil:
            selection = volumes.first.map { .volume($0.id) }
        default:
            break
        }
    }

    func icon(for volume: EjectableVolume) -> NSImage {
        volumeIcons[volume.id] ?? NSWorkspace.shared.icon(forFile: volume.mountURL.path)
    }

    func icon(for blocker: BlockingProcess) -> NSImage {
        blockerIcons[blocker.pid] ?? NSWorkspace.shared.icon(for: .unixExecutable)
    }

    /// Ejects `volume`, the one the user asked for, whatever is selected by the time macOS answers.
    func tryEject(_ volume: EjectableVolume) {
        guard !isEjecting else { return }
        isEjecting = true
        status = ""
        Ejector.eject(volume.mountURL) { [weak self] outcome in
            guard let self else { return }
            self.isEjecting = false
            switch outcome {
            case .ejected:
                self.finishEject(message: "Ejected \(volume.name).")
            case .unmountedOnly(_, let remainder):
                self.finishEject(message: EjectAdvice.unmountedOnlyMessage(
                    volume: volume.name, otherVolumes: remainder.otherVolumes, isDiskImage: remainder.isDiskImage))
            case .failed(let error, let refusal):
                // The user may have moved on while macOS was deciding; the blockers of a drive
                // no longer shown would only confuse.
                guard self.selectedVolumeID == volume.id else { return }
                // DiskArbitration's reason reads better than NSWorkspace's ("OSStatus error -47").
                var message = refusal.map { "Couldn't eject \(volume.name): \($0.statusDescription)." }
                    ?? "Couldn't eject \(volume.name): \(error.localizedDescription)"
                if let refusal, refusal.pid == nil, let reason = refusal.message {
                    message += "\n\(reason)"
                }
                self.status = message
                self.scanBlockers(volume, refusal: refusal)
            }
        }
    }

    private func finishEject(message: String) {
        blockers = []
        refreshVolumes()
        // Set last: refreshVolumes() may change the selection (clearing status as a side
        // effect), and this message should win.
        status = message
    }

    /// Lists what holds `volume` open, when it is the selected one. `refusal` comes from a failed
    /// eject: the process DiskArbitration named is looked up and listed first. `completion` gets
    /// true only when this scan's result is what `blockers` now shows: false when `volume`
    /// isn't selected (any more), or a newer scan or selection change superseded it.
    func scanBlockers(_ volume: EjectableVolume, refusal: UnmountRefusal? = nil,
                      completion: ((Bool) -> Void)? = nil) {
        guard selectedVolumeID == volume.id else {
            completion?(false)
            return
        }
        scanGeneration += 1
        let generation = scanGeneration
        isScanning = true
        scanner.blockers(forMountPath: volume.mountURL.path, refusing: refusal) { [weak self] found in
            guard let self else { return }
            // A slow lsof can outlive the user's selection, or a newer scan: these blockers then
            // belong to a drive no longer shown, or are older than what is.
            guard generation == self.scanGeneration, self.selectedVolumeID == volume.id else {
                completion?(false)
                return
            }
            self.isScanning = false
            if refusal != nil {
                self.refuser = found.first(where: \.refusedUnmount)
                self.show(found)
            } else {
                self.show(BlockerList.merge(refusing: self.liveRefuser(), scanned: found))
            }
            completion?(true)
        }
    }

    /// The last refusing process, while it is still the process that refused.
    private func liveRefuser() -> BlockingProcess? {
        guard let refuser, ProcessKiller.targetsSameProcess(pid: refuser.pid, startedAt: refuser.startedAt) else {
            refuser = nil
            return nil
        }
        return refuser
    }

    private func show(_ found: [BlockingProcess]) {
        hasScanned = true
        blockers = found
        blockerIcons = Dictionary(found.map { blocker in
            let icon = NSRunningApplication(processIdentifier: blocker.pid)?.icon
                ?? ProcessLookup.executablePath(blocker.pid).map { NSWorkspace.shared.icon(forFile: $0) }
                ?? NSWorkspace.shared.icon(for: .unixExecutable)
            return (blocker.pid, icon)
        }, uniquingKeysWith: { first, _ in first })
    }

    func quit(_ blocker: BlockingProcess, on volume: EjectableVolume) {
        kill(.term, blocker: blocker, on: volume, verb: "quit")
    }

    func forceQuit(_ blocker: BlockingProcess, on volume: EjectableVolume) {
        kill(.kill, blocker: blocker, on: volume, verb: "force quit")
    }

    /// Why a blocker was skipped, phrased for the status line. A missing scan-time stamp is
    /// not the same as "gone" — it means we cannot prove this PID is still the process we
    /// scanned, so we decline rather than guess.
    private func skipReason(_ blocker: BlockingProcess) -> String {
        blocker.startedAt == nil
            ? "\(blocker.name) couldn't be verified — rescanning."
            : "\(blocker.name) already exited."
    }

    /// Sends Quit to every blocker of `volume` Tinker may signal (other users' processes, Tinker
    /// itself and macOS services are skipped), then retries ejecting `volume` once none of those is left. The retry needs the
    /// rescan to have been shown for `volume`: after the user moved to another volume, or a
    /// newer scan took over, nothing is ejected on their behalf.
    func quitAll(on volume: EjectableVolume) {
        // `blockers` is the selected volume's list; it only describes `volume` while selected.
        guard selectedVolumeID == volume.id else { return }
        for blocker in BlockerList.signallable(blockers) {
            guard ProcessKiller.targetsSameProcess(pid: blocker.pid, startedAt: blocker.startedAt) else {
                appendStatus(skipReason(blocker))
                continue
            }
            if !ProcessKiller.send(.term, to: blocker.pid) {
                appendStatus("Couldn't quit \(blocker.name) (needs admin)")
            }
        }
        rescanAfterKill(volume) { [weak self] shown in
            guard let self, shown, BlockerList.signallable(self.blockers).isEmpty else { return }
            self.tryEject(volume)
        }
    }

    /// Signals one scanned blocker of `volume`. The scan that produced it can be minutes old; a
    /// dead process's PID may have been recycled by an unrelated one by now, and
    /// SIGKILL would kill it without ever asking — so verify identity first.
    private func kill(_ sig: ProcessKiller.Sig, blocker: BlockingProcess, on volume: EjectableVolume, verb: String) {
        guard blocker.canSignal else { return }
        guard ProcessKiller.targetsSameProcess(pid: blocker.pid, startedAt: blocker.startedAt) else {
            appendStatus(skipReason(blocker))
            rescanAfterKill(volume)
            return
        }
        if !ProcessKiller.send(sig, to: blocker.pid) { noteCouldNotKill(pid: blocker.pid, verb: verb) }
        rescanAfterKill(volume)
    }

    /// Blocking processes often take a beat to actually release the file handle
    /// after the signal is delivered; give them a moment before re-scanning `volume` (skipped,
    /// with `completion(false)`, if the user has moved to another one by then).
    private func rescanAfterKill(_ volume: EjectableVolume, completion: ((Bool) -> Void)? = nil) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.scanBlockers(volume, completion: completion)
        }
    }

    private func noteCouldNotKill(pid: Int32, verb: String) {
        let name = blockers.first(where: { $0.pid == pid })?.name ?? "process \(pid)"
        appendStatus("Couldn't \(verb) \(name) (needs admin)")
    }

    private func appendStatus(_ message: String) {
        status = status.isEmpty ? message : status + "\n" + message
    }
}

/// The Eject Helper window: volumes and the Port Manager in a sidebar, the selection's
/// detail on the right. Refresh sits in the toolbar for every pane; each detail adds its own
/// actions (Eject, or the port filter and Quit).
struct EjectHelperView: View {
    @ObservedObject var model: EjectHelperModel
    @ObservedObject var ports: PortManagerModel

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .toolbar(removing: .sidebarToggle)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button {
                    model.refreshVolumes()
                    if model.selection == .ports { ports.userRefresh() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help(model.selection == .ports ? "Refresh volumes and ports" : "Refresh volumes")
            }
        }
        .navigationTitle("Eject Helper")
        .frame(minWidth: 720, minHeight: 420)
        .onAppear { model.refreshVolumes() }
    }

    private var sidebar: some View {
        List(selection: $model.selection) {
            Section("Volumes") {
                ForEach(model.volumes) { volume in
                    Label {
                        Text(volume.name)
                    } icon: {
                        Image(nsImage: model.icon(for: volume)).resizable().frame(width: 16, height: 16)
                    }
                    .help(volume.mountURL.path)
                    .tag(EjectHelperSection.volume(volume.id))
                }
                if model.volumes.isEmpty {
                    Text("None connected").foregroundStyle(.secondary)
                }
            }
            Section("Processes") {
                Label("Listening Ports", systemImage: "network")
                    .tag(EjectHelperSection.ports)
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
    }

    @ViewBuilder
    private var detail: some View {
        switch model.selection {
        case .volume(let id)?:
            if let volume = model.volumes.first(where: { $0.id == id }) {
                VolumeDetailView(model: model, volume: volume)
                    .id(volume.id)
            } else {
                noVolumes
            }
        case .ports?:
            PortManagerView(model: ports)
        case nil:
            noVolumes
        }
    }

    private var noVolumes: some View {
        ContentUnavailableView {
            Label(model.volumes.isEmpty ? "No Ejectable Volumes" : "Select a Volume", systemImage: "externaldrive")
        } description: {
            if model.volumes.isEmpty {
                // After the last volume ejects, its "Ejected …" message lands here.
                Text(model.status.isEmpty ? "Connect a USB drive, SD card or disk image to see it here." : model.status)
            } else {
                Text("Choose a volume in the sidebar.")
            }
        }
    }
}
