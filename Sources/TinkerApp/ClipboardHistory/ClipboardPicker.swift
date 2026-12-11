import AppKit
import SwiftUI
import TinkerCore
import UniformTypeIdentifiers

/// The picker's selection and search text, shared by the view and the controller that turns keys
/// into moves. The rows themselves are never stored: both sides derive them from the model, so a
/// copy that arrives while the picker is open shows up without any bookkeeping.
@MainActor @Observable
final class ClipboardPickerState {
    var query = ""
    var selection: UUID?
    /// Folds each item's text once, so a keystroke is a byte search, not a Unicode fold of every
    /// item. A cache, not state the view reads: nothing observes it.
    let index = ClipboardSearchIndex()
    /// Bumped to ask the search field to take focus again (the panel became key after the view appeared).
    var focusRequest = 0
}

/// A borderless, non-activating panel that can still be the key window. `.nonactivatingPanel` is
/// what lets it take the keyboard (the search field types) without Tinker becoming the active app:
/// the app you were in stays frontmost, keeps its place in the menu bar, and is where ⌘V lands.
/// Keys are offered to `onCommand` first (`ClipboardPickerKeys`), so ↑ ↓ ↩ ⎋ and the ⌘ keys work
/// while the field has focus; everything else reaches the field.
private final class ClipboardPickerPanel: NSPanel {
    var onCommand: ((ClipboardPickerCommand) -> Void)?

    init(size: CGSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .statusBar   // over full-screen apps, like the HUD
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, !isComposing,
           let command = ClipboardPickerKeys.command(keyCode: event.keyCode, modifiers: KeyCombo.Modifiers(event.modifierFlags)) {
            onCommand?(command)
            return
        }
        // An editing key that was not offered as a key equivalent first (AppKit only does that
        // through the application's key window) must not reach the field as a plain key press,
        // which it would ignore. Handled once: a key taken in `performKeyEquivalent` never gets here.
        if event.type == .keyDown, !isComposing, EditKeyEquivalents.perform(event, in: self) { return }
        super.sendEvent(event)
    }

    /// ⌘C ⌘V ⌘X ⌘A ⌘Z ⇧⌘Z for the search field. The panel is up while Tinker is an accessory app
    /// with no Edit menu, which is where a text field normally gets them (`EditKeyEquivalents`).
    /// The picker's own ⌘ keys (⌘P, ⌘⌫, ⌘1–9) are none of these and still arrive in `sendEvent`.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        return EditKeyEquivalents.perform(event, in: self)
    }

    /// Return and arrows belong to an input method while it has marked text, not to the picker.
    private var isComposing: Bool {
        (firstResponder as? NSTextView)?.hasMarkedText() ?? false
    }

    override func cancelOperation(_ sender: Any?) { onCommand?(.close) }
}

/// Opens, runs and closes the picker. The panel and its view exist only while it is shown: closed,
/// it holds nothing.
///
/// Focus: the panel never activates Tinker (see `ClipboardPickerPanel`), so the app you were in is
/// still the active one throughout. On close it only needs the keyboard back, which the system
/// hands it when the panel resigns key; if something else took the front meanwhile (a click on
/// another app's window), nothing is forced. When the app you were in is no longer frontmost and
/// Tinker is, because a Tinker window came up, it gets the activation back, as the mixer does.
@MainActor
final class ClipboardPickerController {
    static let size = CGSize(width: 440, height: 400)

    private let model: ClipboardHistoryModel
    private let storage: ClipboardStorage
    private let state = ClipboardPickerState()
    private var panel: ClipboardPickerPanel?
    private var returnApp: NSRunningApplication?
    private var resignObserver: NSObjectProtocol?
    private var clickMonitor: Any?
    private var isClosing = false

    var onPaste: ((ClipboardItem, Bool) -> Void)?
    var onTogglePin: ((UUID) -> Void)?
    var onDelete: ((UUID) -> Void)?
    /// After the panel is gone, so the toy can drop the controller.
    var onClosed: (() -> Void)?

    init(model: ClipboardHistoryModel, storage: ClipboardStorage) {
        self.model = model
        self.storage = storage
    }

    var isShown: Bool { panel?.isVisible ?? false }

    private var rows: [ClipboardItem] { state.index.search(state.query, in: model.history) }

    // MARK: Show and close

    func show() {
        guard panel == nil else { return }
        isClosing = false
        let me = Bundle.main.bundleIdentifier
        let front = NSWorkspace.shared.frontmostApplication
        returnApp = front?.bundleIdentifier == me ? nil : front
        state.query = ""
        state.index.reset()
        state.selection = model.history.ordered.first?.id

        let panel = ClipboardPickerPanel(size: Self.size)
        panel.onCommand = { [weak self] command in self?.perform(command) }
        let view = ClipboardPickerView(
            model: model, state: state,
            choose: { [weak self] item in self?.onPaste?(item, false) },
            togglePin: { [weak self] id in self?.onTogglePin?(id) },
            delete: { [weak self] id in self?.deleteItem(id) },
            thumbnail: { [storage] name in
                guard let data = await storage.readBlob(name) else { return nil }
                return NSImage(data: data)
            })
        let host = NSHostingView(rootView: view)
        panel.contentView = host
        self.panel = panel

        let frames = NSScreen.screens.map(\.frame)
        let pointer = NSEvent.mouseLocation
        // The pointer's screen, else the main one: a pointer between displays must not leave the
        // panel at the origin of the global space.
        let screen = HUDLayout.screenIndex(containing: pointer, in: frames).map { NSScreen.screens[$0] } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            panel.setFrame(ClipboardPickerLayout.frame(size: Self.size, pointer: pointer, in: visible), display: false)
        }
        panel.makeKeyAndOrderFront(nil)
        // The view appeared before the panel was key; ask the field again now that it can type.
        DispatchQueue.main.async { [weak self] in self?.state.focusRequest += 1 }

        // Losing key status (a click in another app, a Space switch) closes it without a fuss.
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close(returnFocus: false) }
        }
        // A click on another app's window may not resign key (that app is already active): close on any outside click.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close(returnFocus: false) }
        }
    }

    func close(returnFocus: Bool) {
        guard !isClosing, let panel else { return }
        isClosing = true
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        panel.onCommand = nil
        panel.orderOut(nil)
        panel.contentView = nil   // frees the SwiftUI view
        self.panel = nil
        if returnFocus { handFocusBack() }
        returnApp = nil
        onClosed?()
    }

    private func handFocusBack() {
        guard let app = returnApp, !app.isTerminated, NSApp.isActive,
              NSWorkspace.shared.frontmostApplication != app else { return }
        NSApp.yieldActivation(to: app)
        app.activate(from: .current, options: [])
    }

    // MARK: Keys

    private func perform(_ command: ClipboardPickerCommand) {
        let rows = self.rows
        let index = rows.firstIndex { $0.id == state.selection }
        switch command {
        case .moveUp:
            state.selection = move(index, by: -1, in: rows)
        case .moveDown:
            state.selection = move(index, by: 1, in: rows)
        case .paste, .pastePlain:
            guard let index else { return }
            onPaste?(rows[index], command == .pastePlain)
        case .quickPaste(let position):
            guard rows.indices.contains(position) else { return }
            onPaste?(rows[position], false)
        case .togglePin:
            guard let index else { return }
            let id = rows[index].id
            onTogglePin?(id)
            // The row may move (pinned items float): keep the selection on the same item.
            state.selection = id
        case .delete:
            guard let index else { return }
            deleteItem(rows[index].id)
        case .close:
            close(returnFocus: true)
        }
    }

    private func move(_ index: Int?, by delta: Int, in rows: [ClipboardItem]) -> UUID? {
        guard let next = ClipboardPickerKeys.moved(index, by: delta, count: rows.count) else { return nil }
        return rows[next].id
    }

    private func deleteItem(_ id: UUID) {
        let rows = self.rows
        let neighbour = rows.firstIndex { $0.id == id }.flatMap { i in
            rows.indices.contains(i + 1) ? rows[i + 1].id : (i > 0 ? rows[i - 1].id : nil)
        }
        onDelete?(id)
        if state.selection == id { state.selection = neighbour }
    }
}

// MARK: - The view

/// The picker: a search field over a list, on one panel-sized Liquid Glass surface (untinted, one
/// layer; the rows and field are plain content on it, see Support/Glass.swift).
private struct ClipboardPickerView: View {
    let model: ClipboardHistoryModel
    let state: ClipboardPickerState
    let choose: (ClipboardItem) -> Void
    let togglePin: (UUID) -> Void
    let delete: (UUID) -> Void
    let thumbnail: (String) async -> NSImage?

    @FocusState private var searchFocused: Bool

    var body: some View {
        let rows = state.index.search(state.query, in: model.history)
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search clipboard history", text: Bindable(state).query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .focused($searchFocused)
                    .accessibilityLabel("Search clipboard history")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider().opacity(0.5)

            if rows.isEmpty {
                emptyState
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { position, item in
                                ClipboardPickerRow(item: item, position: position, selected: item.id == state.selection,
                                                   thumbnail: thumbnail)
                                    .id(item.id)
                                    .onTapGesture { choose(item) }
                                    .contextMenu {
                                        Button(item.pinned ? "Unpin" : "Pin") { togglePin(item.id) }
                                        Button("Delete", role: .destructive) { delete(item.id) }
                                    }
                            }
                        }
                        .padding(6)
                    }
                    .onChange(of: state.selection) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                }
            }

            Divider().opacity(0.5)
            footer
        }
        .frame(width: ClipboardPickerController.size.width, height: ClipboardPickerController.size.height)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .onAppear { searchFocused = true }
        .onChange(of: state.focusRequest) { searchFocused = true }
        // Typing narrows the list; keep the highlight on a row that is still there, else the first.
        .onChange(of: state.query) {
            let matches = state.index.search(state.query, in: model.history)
            if !matches.contains(where: { $0.id == state.selection }) { state.selection = matches.first?.id }
        }
    }

    private var emptyState: some View {
        let text = ClipboardText.emptyPicker(query: state.query, access: model.access, paused: model.isPaused)
        return VStack(spacing: 4) {
            Text(text.title).font(.headline)
            Text(text.detail).font(.callout).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private var footer: some View {
        Text("↩ Paste   ⌥↩ Plain text   ⌘P Pin   ⌘⌫ Delete   ⌘1–9 Quick paste")
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
    }
}

private struct ClipboardPickerRow: View {
    let item: ClipboardItem
    let position: Int
    let selected: Bool
    let thumbnail: (String) async -> NSImage?
    @StateBox private var picture: NSImage?

    var body: some View {
        HStack(spacing: 10) {
            icon
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title(limit: 90))
                    .font(.system(size: 13))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if item.pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Pinned")
            }
            if position < 9 {
                Text("⌘\(position + 1)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.14))
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .task(id: item.image?.thumbnail) {
            guard let name = item.image?.thumbnail else { return }
            picture = await thumbnail(name)
        }
    }

    private var subtitle: String {
        [item.detail, item.sourceName].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder private var icon: some View {
        switch item.kind {
        case .image:
            if let picture {
                Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else {
                symbol("photo")
            }
        case .files:
            // By extension, so building a row never touches the disk (a file on a slow volume
            // would stall the list).
            let type = item.paths.first.flatMap { UTType(filenameExtension: ($0 as NSString).pathExtension) } ?? .item
            Image(nsImage: NSWorkspace.shared.icon(for: type)).resizable()
        case .text:
            symbol("text.alignleft")
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 15))
            .foregroundStyle(.secondary)
            .frame(width: 32, height: 32)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.07)))
    }
}
