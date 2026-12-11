import AppKit
import SwiftUI
import TinkerCore
import UniformTypeIdentifiers

/// Backing model for the Port Manager: which of the user's processes listen on which ports.
/// Scans only when asked (the pane appearing, Refresh, or a follow-up after Quit); nothing
/// polls, so it costs nothing while the pane is hidden or the window closed.
@MainActor
final class PortManagerModel: ObservableObject {
    enum ProtocolFilter: String, CaseIterable, Identifiable {
        case tcp = "TCP"
        case udp = "UDP"
        case all = "All"
        var id: Self { self }
        var protocols: Set<PortProtocol> {
            switch self {
            case .tcp: return [.tcp]
            case .udp: return [.udp]
            case .all: return Set(PortProtocol.allCases)
            }
        }
    }

    @Published private(set) var rows: [PortRow] = []
    @Published private(set) var isScanning = false
    @Published private(set) var hasScanned = false
    @Published private(set) var skippedProcesses = 0
    @Published var query = ""
    @Published var protocolFilter: ProtocolFilter = .tcp
    @Published var selection: Set<PortRow.ID> = []
    /// The last Quit's outcome, shown beside the socket count for a few seconds.
    @Published private(set) var status = ""

    private let scanner = PortScanner()
    /// A refresh asked for while a scan runs: that scan may predate what prompted it (a Quit),
    /// so one more follows.
    private var rescanQueued = false
    /// Completions waiting for the next scan to start and finish.
    private var waiting: [() -> Void] = []
    private var icons: [Int32: NSImage] = [:]
    /// Counts status messages, so an expiring one never clears a newer one.
    private var statusSerial = 0
    private static let statusLifetime: TimeInterval = 6

    var visibleRows: [PortRow] {
        PortTable.filter(rows, query: query, protocols: protocolFilter.protocols)
    }

    /// The one selected row the table shows (see `PortTable.soleSelection`): a row the search
    /// or protocol filter hides can't be quit from the toolbar.
    var selectedRow: PortRow? {
        PortTable.soleSelection(in: visibleRows, selection: selection)
    }

    /// A refresh the user asked for (Refresh, the pane appearing): the last Quit's message is
    /// old news by then.
    func userRefresh() {
        clearStatus()
        refresh()
    }

    /// Scans now, or right after the scan in progress; `completion` runs once a scan that started
    /// after this call has been applied.
    func refresh(completion: (() -> Void)? = nil) {
        if let completion { waiting.append(completion) }
        guard !isScanning else {
            rescanQueued = true
            return
        }
        isScanning = true
        let completions = waiting
        waiting = []
        scanner.scan { [weak self] result in
            guard let self else { return }
            self.isScanning = false
            self.apply(result)
            completions.forEach { $0() }
            if self.rescanQueued {
                self.rescanQueued = false
                self.refresh()
            }
        }
    }

    private func apply(_ result: PortScanResult) {
        rows = result.rows
        skippedProcesses = result.skippedProcesses
        hasScanned = true
        let ids = Set(rows.map(\.id))
        selection = selection.intersection(ids)
        var icons: [Int32: NSImage] = [:]
        for row in rows where icons[row.pid] == nil {
            icons[row.pid] = row.process.owner.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.icon }
                ?? row.process.path.map { NSWorkspace.shared.icon(forFile: $0) }
        }
        self.icons = icons
    }

    func icon(for row: PortRow) -> NSImage {
        icons[row.pid] ?? NSWorkspace.shared.icon(for: .unixExecutable)
    }

    /// Quit (SIGTERM) or Force Quit (SIGKILL) the process behind `row`, after checking it is
    /// still the process that was scanned (the list can be minutes old and its PID recycled).
    func quit(_ row: PortRow, force: Bool) {
        let name = row.process.name
        guard row.pid != getpid() else { return }
        guard ProcessKiller.targetsSameProcess(pid: row.pid, startedAt: row.process.startedAt) else {
            show(status: row.process.startedAt == nil
                ? "\(name) couldn't be verified — rescanning."
                : "\(name) already exited.")
            refresh()
            return
        }
        guard ProcessKiller.send(force ? .kill : .term, to: row.pid) else {
            show(status: "Couldn't \(force ? "force quit" : "quit") \(name) (needs admin).")
            return
        }
        show(status: "\(force ? "Force quit" : "Asked") \(name) (PID \(row.pid))\(force ? "." : " to quit.")")
        followUp(pid: row.pid, name: name, forced: force, delays: [0.4, 2])
    }

    /// One-shot rescans after a signal, until the process's sockets are gone: a server often
    /// needs a moment to close them, and a slow one a little longer. If it still holds them
    /// after the last, the footer says so.
    private func followUp(pid: Int32, name: String, forced: Bool, delays: [TimeInterval]) {
        guard let delay = delays.first else {
            show(status: forced ? "\(name) is still listening." : "\(name) is still listening; try Force Quit.")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.refresh {
                guard let self, self.rows.contains(where: { $0.pid == pid }) else { return }
                self.followUp(pid: pid, name: name, forced: forced, delays: Array(delays.dropFirst()))
            }
        }
    }

    /// Shows `message` in the footer until a newer one, a user refresh, or a few seconds pass.
    private func show(status message: String) {
        statusSerial += 1
        let serial = statusSerial
        status = message
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.statusLifetime) { [weak self] in
            guard let self, self.statusSerial == serial else { return }
            self.status = ""
        }
    }

    private func clearStatus() {
        statusSerial += 1
        status = ""
    }
}

/// The Port Manager pane: listening sockets of the user's processes, filterable, with Quit.
struct PortManagerView: View {
    @ObservedObject var model: PortManagerModel
    @StateBox private var pendingQuit: PortRow?

    var body: some View {
        let rows = model.visibleRows
        Table(rows, selection: $model.selection) {
            TableColumn("Port") { row in
                Text(verbatim: String(row.port)).monospacedDigit()
            }
            .width(min: 48, ideal: 60, max: 80)
            TableColumn("Protocol") { row in
                Text(verbatim: "\(row.proto.rawValue) \(row.families.shortLabel)")
                    .foregroundStyle(.secondary)
                    .help(row.families.label)
            }
            .width(min: 80, ideal: 92, max: 120)
            TableColumn("Process") { row in
                HStack(spacing: 6) {
                    Image(nsImage: model.icon(for: row)).resizable().frame(width: 16, height: 16)
                    Text(row.process.name)
                    Text(verbatim: String(row.pid)).foregroundStyle(.secondary).monospacedDigit()
                }
                .help(row.process.path ?? "")
            }
            .width(min: 120, ideal: 180)
            TableColumn("App") { row in
                Text(row.process.owner?.name ?? "—")
                    .foregroundStyle(row.process.owner == nil ? .secondary : .primary)
            }
            .width(min: 70, ideal: 110)
            TableColumn("Address") { row in
                Label {
                    Text(row.endpointLabel).lineLimit(1).truncationMode(.middle)
                } icon: {
                    Image(systemName: exposureSymbol(row.exposure))
                }
                .help("\(row.endpointLabel)\n\(exposureHelp(row.exposure))")
            }
            .width(min: 100, ideal: 160)
            TableColumn("Working Folder") { row in
                // Which project a dev server was started in. Apps mostly run from `/`, dimmed.
                let folder = row.process.workingDirectory
                Text(folder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "—")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(folder == nil || folder == "/" ? .secondary : .primary)
                    .help(folder ?? "")
            }
            .width(min: 90, ideal: 140)
        }
        .contextMenu(forSelectionType: PortRow.ID.self) { ids in
            if ids.count == 1, let id = ids.first, let row = model.rows.first(where: { $0.id == id }) {
                rowMenu(row)
            }
        }
        // No stripes behind the empty state: "No Results" drawn across a column of empty
        // alternating rows read as overlapping placeholder rows.
        .alternatingRowBackgrounds(rows.isEmpty ? .disabled : .enabled)
        .overlay { emptyState(rows) }
        .safeAreaBar(edge: .bottom) { footer(shown: rows.count) }
        .searchable(text: $model.query, placement: .toolbar, prompt: "Port, process or app")
        .navigationSubtitle("Listening Ports")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Picker("Protocol", selection: $model.protocolFilter) {
                    ForEach(PortManagerModel.ProtocolFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .help("Show TCP listeners, bound UDP sockets, or both")
            }
            ToolbarItem(placement: .primaryAction) {
                Button(role: .destructive) {
                    pendingQuit = model.selectedRow
                } label: {
                    Label("Quit Process", systemImage: "xmark.circle")
                }
                .disabled(model.selectedRow == nil)
                .help("Quit the process listening on the selected port")
            }
        }
        .confirmationDialog(pendingQuit.map { "Quit \($0.process.name)?" } ?? "",
                            isPresented: quitDialogShown, titleVisibility: .visible,
                            presenting: pendingQuit) { row in
            Button("Quit", role: .destructive) { model.quit(row, force: false) }
            Button("Force Quit", role: .destructive) { model.quit(row, force: true) }
            Button("Cancel", role: .cancel) {}
        } message: { row in
            Text(verbatim: "PID \(row.pid) is listening on \(row.proto.rawValue) \(row.endpointLabel). "
                + "Unsaved work in it may be lost.")
        }
        .onAppear { model.userRefresh() }
    }

    private var quitDialogShown: Binding<Bool> {
        Binding(get: { pendingQuit != nil }, set: { if !$0 { pendingQuit = nil } })
    }

    @ViewBuilder
    private func rowMenu(_ row: PortRow) -> some View {
        Button("Quit…", role: .destructive) { pendingQuit = row }
            .disabled(row.pid == getpid())
        Divider()
        if row.proto == .tcp, let url = URL(string: "http://localhost:\(row.port)") {
            Button("Open \(url.absoluteString)") { NSWorkspace.shared.open(url) }
        }
        if let folder = row.process.workingDirectory {
            Button("Show Working Folder in Finder") {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder)
            }
        }
        if let path = row.process.path {
            Button("Show Executable in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            }
        }
        Divider()
        Button("Copy Port") { copy(String(row.port)) }
        Button("Copy PID") { copy(String(row.pid)) }
    }

    @ViewBuilder
    private func emptyState(_ rows: [PortRow]) -> some View {
        if rows.isEmpty {
            if !model.hasScanned {
                ProgressView()
            } else if !model.query.trimmingCharacters(in: .whitespaces).isEmpty {
                ContentUnavailableView.search(text: model.query)
            } else {
                ContentUnavailableView {
                    Label("No Listening Ports", systemImage: "network.slash")
                } description: {
                    Text(model.protocolFilter == .udp
                         ? "None of your processes has a bound UDP socket."
                         : "None of your processes is listening on a port.")
                }
            }
        }
    }

    private func footer(shown: Int) -> some View {
        HStack(spacing: 8) {
            if model.isScanning { ProgressView().controlSize(.mini) }
            Text("\(shown) of \(model.rows.count) sockets")
            if !model.status.isEmpty {
                Text(verbatim: "· \(model.status)")
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(model.status)
            }
            Spacer(minLength: 8)
            if model.skippedProcesses > 0 {
                Text("Your processes only")
                    .help("\(model.skippedProcesses) processes belong to other users (system services); "
                        + "inspecting them needs admin rights.")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func exposureSymbol(_ exposure: PortExposure) -> String {
        switch exposure {
        case .allInterfaces: return "globe"
        case .loopback: return "desktopcomputer"
        case .specific: return "point.3.connected.trianglepath.dotted"
        }
    }

    private func exposureHelp(_ exposure: PortExposure) -> String {
        switch exposure {
        case .allInterfaces: return "All interfaces: reachable from the network, firewall permitting"
        case .loopback: return "Loopback only: reachable from this Mac only"
        case .specific: return "Bound to specific addresses"
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
