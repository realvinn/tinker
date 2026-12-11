import AppKit
import os
import SwiftUI
import TinkerCore

private let log = Logger(subsystem: "dev.tinker.app", category: "clipboard")

/// What the Clipboard History pages and the picker read: the list, whether recording is paused, and
/// what macOS lets Tinker read. Owned by the toy; the views hold this, never the toy, so a page left
/// open can't keep a switched-off toy alive.
@MainActor @Observable
final class ClipboardHistoryModel {
    var history: ClipboardHistory
    var isPaused = false
    var access: ClipboardAccessState = .notAsked
    var settings: ClipboardSettings

    init(settings: ClipboardSettings) {
        self.settings = settings
        history = ClipboardHistory(limit: settings.historyLimit)
    }
}

/// Clipboard History: remembers what you copy (text, files, pictures), lets you search it and paste
/// an earlier item from a picker opened by a shortcut, and lists the recent items in the Tinker menu.
///
/// How it watches: macOS has no pasteboard-changed notification, so a timer looks at
/// `NSPasteboard.changeCount` once a second (0.5 s tolerance, so the system can fold the wake-up
/// into others), only while the toy is on, recording isn't paused and someone is at the Mac
/// (`PresenceMonitor`: it stops while the screens are asleep, the Mac is asleep or locked, or the
/// session is switched away). Reading the count costs about 1 µs (measured: 20 000 reads on this
/// Mac, macOS 27.2), so the cost at rest is the wake-up itself, about one a second: that is why the
/// toy is `.periodic`, and why it is never switched on for you.
///
/// What it reads: only what the capture rules (TinkerCore) allow, and only when macOS says Tinker
/// may read the pasteboard (`ClipboardAccessState`). Otherwise it records nothing and the Settings
/// page says what to switch on; it never reads in a way that makes macOS ask on every copy.
///
/// Where it shows:
/// - the picker (`ClipboardPicker`), opened by "Show clipboard history" (unbound until you pick a key);
/// - the Tinker menu's Text section: "Show Clipboard History" with its key, and a "Recent Copies"
///   submenu with the ten latest items, pause and clear; while it is paused, or macOS won't let
///   Tinker read the clipboard, a row at the top of the menu says so and one click fixes it;
/// - the GlassHUD, for "Copied" when Tinker can't press ⌘V for you and for a paused/resumed switch;
/// - Settings, for limits, privacy and the ignore list.
@MainActor
final class ClipboardHistoryToy: NSObject, @preconcurrency Toy, @preconcurrency ToyMenuProviding,
                                 @preconcurrency ToyViewProviding {
    nonisolated static let descriptor = ToyDescriptor(
        metadata: ToyMetadata(id: "clipboard-history", name: "Clipboard History", symbol: "doc.on.clipboard",
                              summary: "Remember what you copy, then search and paste an earlier item."),
        restCost: .periodic,
        permissionRequirements: [.accessibility],
        shortcuts: [ToyShortcutSpec(id: ClipboardShortcuts.showID, title: "Show clipboard history")])
    var isEnabled = false

    /// Set by the shell; gates pressing ⌘V for you.
    var permissionGate: PermissionGate?
    /// Set by the shell: opens Settings on this toy's page (its Clipboard access section says what
    /// to allow), for the "can't read the clipboard — click to fix" status row.
    var openSettings: (() -> Void)?

    private let settingsStore = ClipboardSettingsStore(store: DefaultsStore())
    private(set) var model: ClipboardHistoryModel?
    private var storage: ClipboardStorage?
    private var timer: Timer?
    private var tracker = ClipboardChangeTracker(current: 0)
    private var userPresent = true
    private var presence: CancelHandle?
    private var activeObserver: NSObjectProtocol?
    private var transientObservers: [NSObjectProtocol] = []
    private var picker: ClipboardPickerController?
    /// Accessibility is asked for once per run, at the first paste that needs it.
    private var askedForAccessibility = false
    private lazy var menu = ClipboardMenu(toy: self)

    private var pasteboard: NSPasteboard { .general }

    // MARK: Lifecycle

    func activate() {
        let settings = settingsStore.load()
        let model = ClipboardHistoryModel(settings: settings)
        self.model = model
        let storage = ClipboardStorage(persist: settings.keepAfterRestart)
        self.storage = storage
        // Before refreshAccess, which starts the timer and takes a first look: otherwise that look
        // would still hold the tracker's initial count and record what was on the clipboard before
        // the toy was switched on.
        tracker = ClipboardChangeTracker(current: pasteboard.changeCount)
        refreshAccess()

        storage.load { [weak self] items in
            guard let self, let model = self.model, self.storage === storage else { return }
            // Copies made while the list loaded sit above what was saved.
            var merged = ClipboardHistory(items: items, limit: model.settings.historyLimit)
            for item in model.history.items.reversed() { merged.insert(item) }
            model.history = merged
        }

        // Back from System Settings after changing the answer: look again. A notification, not a poll.
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshAccess() }
        }
        presence = PresenceMonitor.shared.observe(\.userPresent) { [weak self] present in
            guard let self else { return }
            self.userPresent = present
            self.updateTimer()
        }
        // Quick Actions' Paste as Plain Text and Dictation's paste borrow the pasteboard for half
        // a second and put it back (`TransientPaste`). Neither write is a copy: the borrowed text
        // carries the transient mark the capture rules skip anyway, but the restore is the user's
        // own earlier copy and carries nothing, so both are taken out of the change count here.
        // Just before the borrow, one last look, so a copy made within the last second (copy, then
        // paste as plain text at once) is recorded and not lost under it. No queue: the blocks
        // must run inside the post, before and after the write, on the main thread that posts.
        transientObservers = [
            NotificationCenter.default.addObserver(forName: TransientPaste.willWrite, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.timer != nil else { return }
                    self.tick()
                }
            },
            NotificationCenter.default.addObserver(forName: TransientPaste.didWrite, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.tracker.noteOwnWrite(changeCount: self.pasteboard.changeCount)
                }
            },
        ]
    }

    func deactivate() {
        timer?.invalidate()
        timer = nil
        presence?.cancel()
        presence = nil
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        activeObserver = nil
        transientObservers.forEach(NotificationCenter.default.removeObserver)
        transientObservers = []
        picker?.close(returnFocus: false)
        picker = nil
        if let model, let storage {
            let keep = model.settings.keepAfterRestart && !model.settings.clearOnQuit
            storage.finish(items: model.history.items, keep: keep)
        }
        storage = nil
        model = nil
    }

    func handleShortcut(id: String) {
        guard id == ClipboardShortcuts.showID else { return }
        togglePicker()
    }

    // MARK: Watching

    private func updateTimer() {
        guard let model else { return }
        let poll = ClipboardPolling.shouldPoll(paused: model.isPaused, userPresent: userPresent)
        if poll {
            guard timer == nil else { return }
            let timer = Timer(timeInterval: ClipboardPolling.interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            timer.tolerance = ClipboardPolling.tolerance
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            tick()   // whatever arrived while it was off (a phone's Universal Clipboard, say) is caught now
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    private func tick() {
        guard tracker.observe(pasteboard.changeCount) else { return }
        refreshAccess()
        guard let model, model.access.canRead else { return }
        capture(model: model)
    }

    /// Re-reads macOS's answer and starts or stops the timer to match the toy's state.
    func refreshAccess() {
        guard let model else { return }
        let state = ClipboardAccessState.resolve(behavior: pasteboard.accessBehavior.rawValue,
                                                 readsWithoutAsking: model.settings.readsWithoutAsking)
        if state != model.access {
            model.access = state
            log.notice("pasteboard access: \(state.summary, privacy: .public)")
            ToyMenuState.changed()   // the menu's "can't read the clipboard" row comes or goes
        }
        updateTimer()
    }

    /// The pasteboard changed and Tinker may read it: decide from the types, read only what the
    /// plan needs, and add it to the list.
    private func capture(model: ClipboardHistoryModel) {
        let types = (pasteboard.types ?? []).map(\.rawValue)
        let front = NSWorkspace.shared.frontmostApplication
        let plan = ClipboardCapture.plan(types: types, sourceBundleID: front?.bundleIdentifier, rules: model.settings.rules)
        let bundleID = front?.bundleIdentifier?.lowercased()
        let appName = front?.localizedName
        let now = Date()
        switch plan {
        case .skip(let reason):
            log.debug("skipped a copy: \(String(describing: reason), privacy: .public)")
        case .text(let wantsRich):
            guard let text = ClipboardCapture.acceptableText(pasteboard.string(forType: .string)) else { return }
            var rtfName: String?
            if wantsRich, let rich = pasteboard.data(forType: .rtf), rich.count <= ClipboardCapture.maxRichBytes {
                rtfName = "\(UUID().uuidString).rtf"
                storage?.writeRich(rich, name: rtfName!)
            }
            record(.text(text, rtfFile: rtfName, at: now, bundleID: bundleID, app: appName))
        case .files:
            let urls = (pasteboard.readObjects(forClasses: [NSURL.self],
                                               options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
            let paths = urls.prefix(200).map(\.path)
            guard !paths.isEmpty else { return }
            record(.files(paths, at: now, bundleID: bundleID, app: appName))
        case .image(let type):
            // The read is a copy of up to the cap (12 MB) out of the pasteboard server, a few ms;
            // hashing, decoding and the files go off the main thread.
            guard let data = pasteboard.data(forType: NSPasteboard.PasteboardType(type)),
                  data.count <= ClipboardCapture.maxImageBytes, let storage else { return }
            Task { [weak self] in
                guard let image = await storage.storeImage(data, type: type) else { return }
                guard let self, self.storage === storage else {
                    storage.deleteBlobs([image.file, image.thumbnail])
                    return
                }
                self.record(.image(image, at: now, bundleID: bundleID, app: appName))
            }
        }
    }

    private func record(_ item: ClipboardItem) {
        guard let model, let storage else { return }
        let result = model.history.insert(item)
        storage.deleteBlobs(result.discardedFiles)
        storage.scheduleSave(model.history.items)
    }

    // MARK: Pausing, clearing, settings

    var isPaused: Bool { model?.isPaused ?? false }

    func setPaused(_ paused: Bool, announce: Bool = true) {
        guard let model, model.isPaused != paused else { return }
        model.isPaused = paused
        // What was copied while paused is not history.
        tracker.resync(pasteboard.changeCount)
        updateTimer()
        ToyMenuState.changed()   // the menu's "paused" row comes or goes
        if announce {
            let hud = paused ? ClipboardText.paused : ClipboardText.resumed
            GlassHUD.shared.show(symbol: hud.symbol, title: hud.title, subtitle: hud.subtitle)
        }
    }

    func togglePaused() { setPaused(!isPaused) }

    /// Clear History…: confirms first, since it can't be undone.
    func confirmClear() {
        guard let model, !model.history.isEmpty else { return }
        let prompt = ClipboardText.clearPrompt(count: model.history.count, pinned: model.history.pinnedCount)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = prompt.title
        alert.informativeText = prompt.message
        alert.addButton(withTitle: "Clear History").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        // Tinker comes forward for the alert, then hands the keyboard back to the app the user was in
        // (the menu click that got here is the only reason Tinker was asked to appear).
        let previous = NSWorkspace.shared.frontmostApplication
        ActivationPolicyCoordinator.shared.activate()
        let response = alert.runModal()
        if let previous, previous != NSRunningApplication.current, !previous.isTerminated {
            NSApp.yieldActivation(to: previous)
            previous.activate(from: .current)
        }
        guard response == .alertFirstButtonReturn else { return }
        clearAll()
    }

    func clearAll() {
        guard let model else { return }
        let count = model.history.count
        model.history.removeAll()
        storage?.clearAll()
        let hud = ClipboardText.cleared(count: count)
        GlassHUD.shared.show(symbol: hud.symbol, title: hud.title, subtitle: hud.subtitle)
    }

    /// Settings changed on disk: apply what a running toy can apply at once.
    func settingsChanged() {
        guard let model, let storage else { return }
        let new = settingsStore.load()
        let old = model.settings
        model.settings = new
        if new.historyLimit != old.historyLimit {
            storage.deleteBlobs(model.history.setLimit(new.historyLimit))
        }
        if new.keepAfterRestart != old.keepAfterRestart {
            storage.setPersist(new.keepAfterRestart, items: model.history.items)
        } else if new.keepAfterRestart {
            storage.scheduleSave(model.history.items)
        }
        refreshAccess()
    }

    /// Settings' "Allow Access": one deliberate read of the pasteboard, which makes macOS ask (and
    /// list Tinker under Paste from Other Apps). If macOS stays on "default" afterwards it showed no
    /// alert, so it isn't asking on this Mac and Tinker may read freely.
    func requestAccess() {
        guard let model else { return }
        _ = pasteboard.string(forType: .string)
        let behavior = pasteboard.accessBehavior.rawValue
        if ClipboardAccessState.readsWithoutAsking(afterProbeBehavior: behavior), !model.settings.readsWithoutAsking {
            var settings = settingsStore.load()
            settings.readsWithoutAsking = true
            settingsStore.save(settings)
            model.settings = settings
        }
        refreshAccess()
        tracker.resync(pasteboard.changeCount)
    }

    // MARK: The picker

    func togglePicker() {
        if let picker, picker.isShown {
            picker.close(returnFocus: true)
            return
        }
        showPicker()
    }

    func showPicker() {
        guard let model, let storage else { return }
        refreshAccess()
        let picker = self.picker ?? ClipboardPickerController(model: model, storage: storage)
        self.picker = picker
        picker.onPaste = { [weak self] item, plain in self?.paste(item, plain: plain) }
        picker.onTogglePin = { [weak self] id in self?.togglePin(id) }
        picker.onDelete = { [weak self] id in self?.delete(id) }
        picker.onClosed = { [weak self] in self?.picker = nil }
        picker.show()
    }

    func togglePin(_ id: UUID) {
        guard let model, let storage, let result = model.history.togglePin(id: id) else { return }
        storage.deleteBlobs(result.discardedFiles)
        storage.scheduleSave(model.history.items)
    }

    func delete(_ id: UUID) {
        guard let model, let storage, let files = model.history.remove(id: id) else { return }
        storage.deleteBlobs(files)
        storage.scheduleSave(model.history.items)
    }

    // MARK: Pasting

    /// Puts the item on the pasteboard and, when Tinker may press keys, presses ⌘V in whatever app
    /// is in front. The picker is closed first so that app gets the keyboard back; the keystroke
    /// follows after a beat.
    func paste(_ item: ClipboardItem, plain: Bool) {
        picker?.close(returnFocus: true)
        let canPressKeys = permissionGate?.isGranted(.accessibility) ?? false
        if !canPressKeys, !askedForAccessibility {
            askedForAccessibility = true
            _ = permissionGate?.ensure([.accessibility])   // the system prompt, once
        }
        write(item, plain: plain) { [weak self] in
            guard self != nil else { return }
            if canPressKeys {
                // Long enough for the app's own window to be key again after the picker closed.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { TransientPaste.postCommandV() }
            } else {
                let hud = ClipboardText.copiedNeedsPaste
                GlassHUD.shared.show(symbol: hud.symbol, title: hud.title, subtitle: hud.subtitle)
            }
        }
    }

    /// The menu's click: copy only, and say so.
    func copy(id: UUID) {
        guard let item = model?.history.item(id: id) else { return }
        write(item, plain: false) {
            let hud = ClipboardText.copied
            GlassHUD.shared.show(symbol: hud.symbol, title: hud.title, subtitle: hud.subtitle)
        }
    }

    /// Writes `item` to the pasteboard (its rich or picture file is read off the main thread first),
    /// tells the change tracker that bump is Tinker's own, and moves the item to the top of the list.
    private func write(_ item: ClipboardItem, plain: Bool, then done: @escaping () -> Void) {
        guard let storage else { return }
        Task { [weak self] in
            var rich: Data?
            var picture: Data?
            if !plain, item.kind == .text, let name = item.rtfFile { rich = await storage.readBlob(name) }
            if item.kind == .image, let name = item.image?.file { picture = await storage.readBlob(name) }
            guard let self, self.storage === storage, let model = self.model else { return }
            guard self.put(item, plain: plain, rich: rich, picture: picture) else {
                let hud = ClipboardText.couldNotCopy
                GlassHUD.shared.show(symbol: hud.symbol, title: hud.title, subtitle: hud.subtitle)
                return
            }
            self.tracker.noteOwnWrite(changeCount: self.pasteboard.changeCount)
            if model.history.touch(id: item.id, at: Date()) { storage.scheduleSave(model.history.items) }
            done()
        }
    }

    private func put(_ item: ClipboardItem, plain: Bool, rich: Data?, picture: Data?) -> Bool {
        if item.kind == .image, picture == nil { return false }   // before clearing what is there
        pasteboard.clearContents()
        switch item.kind {
        case .text:
            let entry = NSPasteboardItem()
            entry.setString(item.text ?? "", forType: .string)
            if let rich { entry.setData(rich, forType: .rtf) }
            return pasteboard.writeObjects([entry])
        case .files:
            if plain { return pasteboard.setString(item.plainText ?? "", forType: .string) }
            return pasteboard.writeObjects(item.paths.map { URL(fileURLWithPath: $0) as NSURL })
        case .image:
            guard let picture, let file = item.image?.file else { return false }
            let type = NSPasteboard.PasteboardType(ClipboardImageEncoder.pasteboardType(forFile: file))
            return pasteboard.setData(picture, forType: type)
        }
    }

    // MARK: ToyMenuProviding

    var menuGroup: MenuGroup { .text }

    /// "Show Clipboard History" as its own row, so it can show the shortcut's key (a row that opens
    /// a submenu cannot), then the recent items, Pause and Clear a level down. The submenu is a
    /// fresh menu per opening of the Tinker menu and fills itself as it opens.
    func menuRows(_ context: ToyMenuContext) -> [NSMenuItem] {
        // macOS's answer may have changed in System Settings since the last copy; one property
        // read, the same the timer makes, so the status row above is right when the menu shows.
        refreshAccess()
        return [
            context.item("Show Clipboard History", shortcut: ClipboardShortcuts.showID) { [weak self] in self?.showPicker() },
            context.submenu("Recent Copies", menu: menu.makeMenu()),
        ]
    }

    /// While the toy is on but recording nothing: blocked by macOS, or paused. From what the model
    /// already holds, since the menu-bar icon asks too.
    func menuStatuses(_ context: ToyMenuContext) -> [ToyMenuStatus] {
        guard let model, let status = ClipboardText.menuStatus(access: model.access, paused: model.isPaused) else { return [] }
        switch status {
        case .blocked:
            return [context.status(status.title) { [weak self] in self?.openSettings?() }]
        case .paused:
            return [context.status(status.title) { [weak self] in self?.setPaused(false) }]
        }
    }

    // MARK: ToyViewProviding

    func makeSettingsView() -> AnyView { AnyView(ClipboardSettingsView(model: model)) }
}

// MARK: ToyStoredSettingsProviding

extension ClipboardHistoryToy: ToyStoredSettingsProviding {
    /// The limits and privacy choices live in defaults, so they stay editable while the toy is off.
    static func makeStoredSettingsView() -> AnyView { AnyView(ClipboardSettingsView(model: nil)) }
}
