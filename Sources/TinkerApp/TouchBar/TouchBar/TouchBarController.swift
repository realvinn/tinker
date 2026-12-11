import AppKit
import Observation
import TinkerCore
import TouchBarCore

/// Owns the one custom Touch Bar: builds it from a config, presents it over the Control Strip,
/// and decides when its widgets exist, run or pause.
///
/// Widgets run only while the bar is live: the toy on and someone able to see the Touch Bar
/// (`PresenceMonitor.touchBarVisible`). Toy off, every widget is torn down and only the last
/// config is kept, so nothing of ours runs; out of sight, the widgets are suspended in place.
/// `BarLifecycle` (TouchBarCore) holds the rules. There is no "minimize": see
/// `installControlStripIcon`.
@MainActor
final class TouchBarController: NSObject, NSTouchBarDelegate {
    static let shared = TouchBarController()

    /// One bar for the app's lifetime. Building a fresh NSTouchBar per reload leaks:
    /// AppKit's system-modal presentation retains the bar it was handed, so the old one
    /// (and all its items) is never released. We swap this bar's identifiers instead.
    private let touchBar = NSTouchBar()
    /// The single full-width container currently shown; keyed by its identifier.
    private var containerItem: NSTouchBarItem?
    /// Strong references to the widgets inside the container, so we can tear them down on
    /// the next reload (the container holds their views, not them).
    private var widgets: [NSTouchBarItem] = []
    private var trayItem: NSCustomTouchBarItem?
    /// Runs only while the bar is live (see `updateWatchdog`).
    private var watchdog: Timer?
    /// Bumped per reload so identifiers are unique and AppKit cannot serve a stale cached
    /// item for an identifier whose content has changed.
    private var generation = 0

    /// The last config handed to `reload`, kept so the bar can be rebuilt after a teardown (toy
    /// off) or once a config that arrived while nobody could see the bar is seen.
    private var lastConfig: BarConfig?
    /// Whether the widgets should exist, run or pause. Every transition goes through it.
    private var lifecycle = BarLifecycle()
    /// Follows `touchBarVisible` while the toy is on.
    private var presenceObservation: CancelHandle?

    /// True while the bar is presented and can be seen: the only time its widgets run.
    var isLive: Bool { lifecycle.isLive }

    /// While active, `cleaningItem` (not `containerItem`) is the bar's sole item — see
    /// toggleCleaning(). The normal widgets pause underneath (`widgetsCovered`).
    private(set) var isCleaning = false
    private var cleaningItem: CleaningModeItem?
    private var cleaningTimer: Timer?
    private let cleaningDuration = 15

    /// Set while an overlay (a sub-menu, cleaning mode, Clean Mode's lock) covers the main
    /// container and its widgets were suspended for it, so a hidden marquee, carousel, clock or
    /// now-playing subscription doesn't keep running under it. Only ever set while the bar is
    /// live: going out of sight hands the widgets to presence (`suspendWidgets`).
    private var widgetsCovered = false

    /// Shown instead of everything else while a Clean Mode session runs (see
    /// `lockForCleanMode`). Nil otherwise.
    private var cleanModeLockItem: CleanModeLockItem?

    /// The Terminal sub-menu (native items: back, the theme swatches, claude shortcut, keep-awake)
    /// shown when the Terminal control is tapped. Nil when the menu isn't up.
    private var terminalMenuItems: [NSTouchBarItem.Identifier: NSTouchBarItem] = [:]
    private var isTerminalMenu = false
    private let terminalBackId = NSTouchBarItem.Identifier("dev.tinker.touchbar.term.back")
    private let terminalClaudeId = NSTouchBarItem.Identifier("dev.tinker.touchbar.term.claude")
    private let terminalAwakeId = NSTouchBarItem.Identifier("dev.tinker.touchbar.term.awake")

    /// The live keep-awake button, so `toggleAwake()` can restyle it in place.
    private weak var awakeButton: NSButton?
    /// Bumped per keep-awake button built, so only the newest one's observation re-arms itself.
    private var awakeObservation = 0

    /// The Zed sub-menu (native items: a back button + one NSButton per ZedCommands.python entry)
    /// shown when the Zed control is tapped. Nil when the menu isn't up. Mirrors the Terminal-menu.
    private var zedMenuItems: [NSTouchBarItem.Identifier: NSTouchBarItem] = [:]
    private var isZedMenu = false
    private let zedBackId = NSTouchBarItem.Identifier("dev.tinker.touchbar.zed.back")

    private override init() {
        super.init()
        touchBar.delegate = self
        observeSystemEvents()
    }

    // MARK: - Toy on/off

    /// The toy's switch. On: installs our Control Strip icon, follows presence, and shows the bar
    /// once a config has been loaded. Off: retires every widget (the last config is kept),
    /// collapses the bar and hides our Control Strip icon, so the system bar comes back and
    /// nothing of ours keeps running.
    func setEnabled(_ enabled: Bool) {
        if enabled {
            installControlStripIcon()
            if presenceObservation == nil {
                // Called at once with the current value, then only when it flips.
                presenceObservation = PresenceMonitor.shared.observe(\.touchBarVisible) { [weak self] visible in
                    self?.presenceChanged(visible: visible)
                }
            }
            run(lifecycle.setEnabled(true))
        } else {
            run(lifecycle.setEnabled(false))
            presenceObservation?.cancel()
            presenceObservation = nil
            SystemModal.setControlStripPresence(false)
        }
    }

    /// Screens or Mac asleep, session switched away, screen locked, lid closed: nobody can see
    /// the bar, so its widgets pause in place (and resume, re-presented, when it can be seen).
    private func presenceChanged(visible: Bool) {
        run(lifecycle.setVisible(visible))
    }

    // MARK: - Control Strip

    /// Installs our icon in the Control Strip (once) and suppresses the system-modal close box.
    ///
    /// Why the bar can't be minimized to this icon, and so has no "minimize": on macOS 27 the icon
    /// only shows beside a bar presented at placement 0, and ours takes over the whole strip
    /// (placement 1, see `presentBar`). Minimizing a placement-1 bar brought the system bar back
    /// without our icon (a /tmp probe, 2026-09-23), or left the Touch Bar black with no way back
    /// but switching the toy off and on (Tinker itself in integration, and the probe's first run).
    /// A probe that re-presented at placement 0 right before minimizing also went black on
    /// 2026-09-25, though with Tinker's own bar underneath, so not conclusively. Nothing called
    /// `minimize()`, so it was removed rather than left as a trap: the toy switch is the way to
    /// hand the Touch Bar back, and switching it off is verified to restore the system bar (it
    /// still collapses the bar through `.minimize`, then hides this icon). The icon stays
    /// registered because the presentation SPI is keyed by its identifier; should a later macOS
    /// show it, a tap re-presents the bar.
    private func installControlStripIcon() {
        if trayItem == nil {
            SystemModal.setCloseBoxVisible(false)
            let item = NSCustomTouchBarItem(identifier: .controlStripItem)
            let button = NSButton(title: "▤", target: self, action: #selector(trayIconTapped))
            item.view = button
            SystemModal.addTrayItem(item)
            trayItem = item
        }
        SystemModal.setControlStripPresence(true)
    }

    @objc private func trayIconTapped() {
        present()
    }

    // MARK: - Bar assembly

    /// Convenience for callers that only have items and want default gestures.
    func reload(items definitions: [Item]) {
        reload(BarConfig(items: definitions))
    }

    /// Takes a new config. While the bar is live it is rebuilt and presented at once; otherwise
    /// the config is kept and the bar is built when it is next seen.
    func reload(_ config: BarConfig) {
        lastConfig = config
        run(lifecycle.configChanged())
    }

    /// Runs the lifecycle's steps in order, then starts or stops the watchdog to match.
    private func run(_ steps: [BarLifecycle.Step]) {
        for step in steps {
            switch step {
            case .build: buildWidgets()
            case .tearDown: tearDownWidgets()
            case .suspend: suspendWidgets()
            case .resume: resumeWidgets()
            case .present: presentBar()
            case .minimize: SystemModal.minimize(touchBar)
            }
        }
        updateWatchdog()
    }

    /// Builds the whole bar from the last config.
    ///
    /// The bar is one full-width container item (so pan gestures work anywhere), holding
    /// the widgets' views.
    private func buildWidgets() {
        guard let config = lastConfig else { return }
        closeOverlays(restoringBar: false)

        var left: [NSTouchBarItem] = []
        var center: [NSTouchBarItem] = []
        var right: [NSTouchBarItem] = []

        generation += 1
        for (index, definition) in config.items.enumerated() {
            let identifier = WidgetFactory.identifier(for: definition, index: index, generation: generation)
            let widget = WidgetFactory.make(definition, identifier: identifier)
            switch definition.align {
            case .left: left.append(widget)
            case .center: center.append(widget)
            case .right: right.append(widget)
            }
        }
        widgets = left + center + right

        let containerIdentifier = NSTouchBarItem.Identifier("dev.tinker.touchbar.container.\(generation)")
        let container = BarContainerItem(
            identifier: containerIdentifier,
            left: left, center: center, right: right,
            gestures: config.gestures
        )
        containerItem = container

        // Clear first so AppKit releases the outgoing container before we repopulate.
        touchBar.defaultItemIdentifiers = []
        if let cleanModeLockItem {
            // A config arrived (or the toy came on) mid-session: the fresh widgets wait under the lock.
            coverWidgets()
            touchBar.defaultItemIdentifiers = [cleanModeLockItem.identifier]
        } else {
            touchBar.defaultItemIdentifiers = [containerIdentifier]
        }
    }

    /// Retires every widget and empties the bar. Each widget releases its own timers, CoreAudio
    /// listeners and now-playing subscription: the old container still references their views
    /// (and AppKit's presentation stack may keep it alive), so they can outlive this call, and
    /// their work would otherwise pile up on every reload — the editor reloads on every keystroke.
    private func tearDownWidgets() {
        widgetsCovered = false
        closeOverlays(restoringBar: false)
        for widget in widgets {
            (widget as? WidgetLifecycle)?.tearDown()
        }
        widgets = []
        containerItem = nil
        touchBar.defaultItemIdentifiers = []
    }

    /// Nobody can see the bar: pause every widget in place. Cleaning mode (with its animation)
    /// and the sub-menus end, so the main bar is what comes back. Widgets already paused under
    /// an overlay stay as they are (`suspend()` only follows a running widget); presence holds
    /// them from here.
    private func suspendWidgets() {
        let covered = widgetsCovered
        widgetsCovered = false
        closeOverlays(restoringBar: true)
        guard !covered else { return }
        for widget in widgets {
            (widget as? WidgetLifecycle)?.suspend()
        }
    }

    /// Back in sight. Under Clean Mode's lock the widgets stay paused, the lock being what shows.
    private func resumeWidgets() {
        if cleanModeLockItem != nil {
            widgetsCovered = true
            return
        }
        for widget in widgets {
            (widget as? WidgetLifecycle)?.resume()
        }
    }

    /// An overlay is about to cover the main container: pause its widgets in place.
    private func coverWidgets() {
        guard isLive, !widgetsCovered else { return }
        widgetsCovered = true
        for widget in widgets {
            (widget as? WidgetLifecycle)?.suspend()
        }
    }

    /// The main container is back on a live bar: restart what `coverWidgets` paused.
    private func uncoverWidgets() {
        guard widgetsCovered, isLive, cleanModeLockItem == nil else { return }
        widgetsCovered = false
        for widget in widgets {
            (widget as? WidgetLifecycle)?.resume()
        }
    }

    /// Ends cleaning mode and closes the Terminal/Zed sub-menus without presenting anything. With
    /// `restoringBar`, the main container goes back on the bar if one of them was covering it.
    private func closeOverlays(restoringBar: Bool) {
        let covered = isCleaning || isTerminalMenu || isZedMenu
        if isCleaning {
            isCleaning = false
            cleaningTimer?.invalidate()
            cleaningTimer = nil
            cleaningItem?.tearDown()
            cleaningItem = nil
        }
        if isTerminalMenu {
            isTerminalMenu = false
            terminalMenuItems = [:]
            awakeButton = nil
        }
        if isZedMenu {
            isZedMenu = false
            zedMenuItems = [:]
        }
        guard covered, restoringBar else { return }
        uncoverWidgets()
        guard let containerItem else { return }
        touchBar.defaultItemIdentifiers = []
        touchBar.defaultItemIdentifiers = [containerItem.identifier]
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        if containerItem?.identifier == identifier { return containerItem }
        if cleaningItem?.identifier == identifier { return cleaningItem }
        if cleanModeLockItem?.identifier == identifier { return cleanModeLockItem }
        if let item = terminalMenuItems[identifier] { return item }
        if let item = zedMenuItems[identifier] { return item }
        return nil
    }

    // MARK: - Terminal menu

    /// Opens the Terminal sub-menu: the theme swatches, the claude command shortcut, and the
    /// keep-awake toggle, with a back button. Built from NATIVE Touch Bar items (not our custom
    /// full-width container) so the swatches handle their own touches instead of fighting the
    /// bar's pan gestures. The main widgets pause underneath until the menu closes.
    func showTerminalMenu() {
        guard !isCleaning, isLive, !isTerminalMenu, cleanModeLockItem == nil else { return }
        isTerminalMenu = true
        coverWidgets()

        // Reset per-open refs so a stale button from a previous open is never restyled.
        awakeButton = nil

        var items: [NSTouchBarItem.Identifier: NSTouchBarItem] = [:]
        var order: [NSTouchBarItem.Identifier] = []

        let back = NSCustomTouchBarItem(identifier: terminalBackId)
        back.view = NSButton(title: "‹ Back", target: self, action: #selector(closeTerminalMenu))
        items[terminalBackId] = back; order.append(terminalBackId)

        buildSwatchesSection(into: &items, order: &order)

        // Tail: claude shortcut + keep-awake toggle.
        let claude = NSCustomTouchBarItem(identifier: terminalClaudeId)
        let claudeButton = NSButton(title: "⚡", target: self, action: #selector(runClaudeShortcut))
        // Pinned narrower than its intrinsic width. The title is a single glyph, but an NSButton
        // sizes itself for a word — that bezel padding was spending strip the swatch row wants.
        claudeButton.translatesAutoresizingMaskIntoConstraints = false
        claudeButton.widthAnchor.constraint(equalToConstant: 30).isActive = true
        claude.view = claudeButton
        items[terminalClaudeId] = claude; order.append(terminalClaudeId)

        let awake = NSButton(title: awakeTitle(), target: self, action: #selector(toggleAwake))
        awake.bezelColor = WakeLock.shared.isActive ? .systemYellow : nil
        awakeButton = awake
        awakeObservation += 1
        followWakeLock(awakeObservation)
        let awakeItem = NSCustomTouchBarItem(identifier: terminalAwakeId)
        awakeItem.view = awake
        items[terminalAwakeId] = awakeItem; order.append(terminalAwakeId)
        // `isActive` is only a cache of the last `pmset -g` read; refresh it now in case
        // lid-close-sleep was changed elsewhere (another tool, a previous launch) since. Corrects
        // the button in place if the cache was stale — never blocks this synchronous build.
        WakeLock.shared.refresh { [weak self] _ in self?.refreshAwakeButtonAppearance() }

        terminalMenuItems = items

        touchBar.defaultItemIdentifiers = []
        touchBar.defaultItemIdentifiers = order
        presentBar()
    }

    /// Builds the Terminal menu's middle: one row of tappable curated-theme chips. Tapping applies the
    /// theme's bg + text to Terminal at once. One NSTouchBarItem per chip — mirroring showZedMenu's
    /// per-button items — because a chip nested inside a shared NSStackView item never receives Touch
    /// Bar touches; only the view that IS an item's view does.
    private func buildSwatchesSection(into items: inout [NSTouchBarItem.Identifier: NSTouchBarItem],
                                      order: inout [NSTouchBarItem.Identifier]) {
        for (index, theme) in TerminalThemes.all.enumerated() {
            let id = NSTouchBarItem.Identifier("dev.tinker.touchbar.term.swatch.\(index)")
            // 34, not the original 42: the row carries 16 schemes now that the Colours page and its
            // mode control are gone. Still comfortably above a fingertip's precision on this strip.
            let chip = TerminalThemeSwatchView(theme: theme, width: 34)
            chip.onTap = {
                TerminalColor.applyTheme(background: theme.backgroundColor, text: theme.textColor)
            }
            let item = NSCustomTouchBarItem(identifier: id)
            item.view = chip
            items[id] = item; order.append(id)
        }
    }

    @objc private func closeTerminalMenu() {
        guard isTerminalMenu else { return }
        isTerminalMenu = false
        terminalMenuItems = [:]
        uncoverWidgets()

        guard let containerItem else { return }
        touchBar.defaultItemIdentifiers = []
        touchBar.defaultItemIdentifiers = [containerItem.identifier]
        guard isLive else { return }
        presentBar()
    }

    /// Toggles lid-close-sleep behavior (via a privileged `pmset` shell-out — see `WakeLock`) and
    /// restyles the button once the real, re-read state comes back. The auth dialog `toggle` may
    /// trigger can sit indefinitely, so the button is left as-is until the completion fires —
    /// never assume the toggle worked before hearing back.
    @objc private func toggleAwake() {
        WakeLock.shared.toggle { [weak self] _ in self?.refreshAwakeButtonAppearance() }
    }

    /// Restyles the keep-awake button whenever `WakeLock.shared.isActive` changes while it shows,
    /// so a switch made in Keep Awake's Settings reaches it at once rather than at the next build of
    /// this menu. Observation, not polling: one tracking closure, re-armed after each change and let
    /// go once the button is gone or a newer build's has taken over.
    private func followWakeLock(_ generation: Int) {
        guard generation == awakeObservation, awakeButton != nil else { return }
        withObservationTracking {
            _ = WakeLock.shared.isActive
        } onChange: { [weak self] in
            // Called as the value is about to change: restyle once it has, on the main actor.
            Task { @MainActor in
                guard let self, generation == self.awakeObservation, self.awakeButton != nil else { return }
                self.refreshAwakeButtonAppearance()
                self.followWakeLock(generation)
            }
        }
    }

    /// Restyles `awakeButton` to match `WakeLock.shared`'s current cached state.
    private func refreshAwakeButtonAppearance() {
        awakeButton?.title = awakeTitle()
        awakeButton?.bezelColor = WakeLock.shared.isActive ? .systemYellow : nil
    }

    private func awakeTitle() -> String {
        WakeLock.shared.isActive ? "☀︎ Awake" : "☾ Sleep"
    }

    @objc private func runClaudeShortcut() {
        TerminalColor.runCommand("claude --dangerously-skip-permissions")
    }

    // MARK: - Zed menu

    /// Opens the Zed sub-menu: one native NSButton per ZedCommands.python entry, with a back button.
    /// Built like showTerminalMenu (native Touch Bar items, not the custom full-width container) so
    /// each button owns its own touches. The main widgets pause underneath until the menu closes.
    /// Every button acts through KeyPress (CGEvent) and so needs Accessibility.
    func showZedMenu() {
        guard !isCleaning, isLive, !isZedMenu, !isTerminalMenu, cleanModeLockItem == nil else { return }
        isZedMenu = true
        coverWidgets()

        let back = NSCustomTouchBarItem(identifier: zedBackId)
        back.view = NSButton(title: "‹ Back", target: self, action: #selector(closeZedMenu))
        var items: [NSTouchBarItem.Identifier: NSTouchBarItem] = [zedBackId: back]
        var order: [NSTouchBarItem.Identifier] = [zedBackId]

        for (index, command) in ZedCommands.python.enumerated() {
            let id = NSTouchBarItem.Identifier("dev.tinker.touchbar.zed.cmd.\(index)")
            let item = NSCustomTouchBarItem(identifier: id)
            let button = NSButton(title: command.label, target: self, action: #selector(zedButtonTapped(_:)))
            button.tag = index   // index into ZedCommands.python, read back in zedButtonTapped
            item.view = button
            items[id] = item
            order.append(id)
        }

        zedMenuItems = items
        touchBar.defaultItemIdentifiers = []
        touchBar.defaultItemIdentifiers = order
        presentBar()
    }

    @objc private func closeZedMenu() {
        guard isZedMenu else { return }
        isZedMenu = false
        zedMenuItems = [:]
        uncoverWidgets()

        guard let containerItem else { return }
        touchBar.defaultItemIdentifiers = []
        touchBar.defaultItemIdentifiers = [containerItem.identifier]
        guard isLive else { return }
        presentBar()
    }

    /// Runs the tapped button's command. The button's `tag` is its index into ZedCommands.python.
    @objc private func zedButtonTapped(_ sender: NSButton) {
        let commands = ZedCommands.python
        guard commands.indices.contains(sender.tag) else { return }
        ZedCommands.run(commands[sender.tag].action)
    }

    // MARK: - Cleaning mode

    /// Hold-down on the clock/battery widget calls this to lock; the same gesture on the
    /// cleaning display itself (see CleaningModeItem) calls `endCleaning()` directly to unlock
    /// early, so this toggle is only ever reached from the "currently unlocked" side.
    func toggleCleaning() {
        isCleaning ? endCleaning() : beginCleaning()
    }

    private func beginCleaning() {
        guard !isCleaning, isLive, containerItem != nil, cleanModeLockItem == nil else { return }
        isCleaning = true
        coverWidgets()

        generation += 1
        let identifier = NSTouchBarItem.Identifier("dev.tinker.touchbar.cleaning.\(generation)")
        let item = CleaningModeItem(identifier: identifier, duration: cleaningDuration) { [weak self] in
            self?.endCleaning()
        }
        cleaningItem = item

        touchBar.defaultItemIdentifiers = []
        touchBar.defaultItemIdentifiers = [identifier]

        let timer = Timer(timeInterval: TimeInterval(cleaningDuration), repeats: false) { [weak self] _ in
            Task { @MainActor in self?.endCleaning() }
        }
        // Small: the countdown on the bar reads 0 when this is due.
        timer.tolerance = 0.25
        RunLoop.main.add(timer, forMode: .common)
        cleaningTimer = timer
    }

    private func endCleaning() {
        guard isCleaning else { return }
        closeOverlays(restoringBar: true)
        guard isLive else { return }
        presentBar()
    }

    // MARK: - Clean Mode

    /// Covers the bar with an inert item (`CleanModeLockItem`) for a Clean Mode session. The
    /// `cleanmode` helper freezes the system's Touch Bar renderers but spares Tinker, whose audio
    /// taps must keep running (a frozen Tinker left every app the mixer controls muted for the
    /// whole session), so Tinker makes its own bar untouchable instead: the widgets pause, the
    /// sub-menus and the Touch Bar's own cleaning mode close, and nothing under the wipe acts.
    /// Safe with the toy off or the bar out of sight: the lock is what shows once the bar does.
    func lockForCleanMode() {
        guard cleanModeLockItem == nil else { return }
        generation += 1
        let item = CleanModeLockItem(identifier: .init("dev.tinker.touchbar.cleanmode-lock.\(generation)"))
        cleanModeLockItem = item
        guard isLive, containerItem != nil else { return }
        closeOverlays(restoringBar: false)
        coverWidgets()
        touchBar.defaultItemIdentifiers = []
        touchBar.defaultItemIdentifiers = [item.identifier]
        presentBar()
    }

    /// The helper has exited: the main bar comes back and its widgets pick up where they were.
    func unlockAfterCleanMode() {
        guard cleanModeLockItem != nil else { return }
        cleanModeLockItem = nil
        guard let containerItem else { return }
        touchBar.defaultItemIdentifiers = []
        touchBar.defaultItemIdentifiers = [containerItem.identifier]
        guard isLive else { return }
        uncoverWidgets()
        presentBar()
    }

    // MARK: - Presentation

    /// The Control Strip icon's tap: re-asserts the live bar. Does nothing while the toy is off.
    private func present() {
        run(lifecycle.requestPresent())
    }

    private func presentBar() {
        // placement 1 ("replace the Control Strip"): OUR bar takes over the Touch Bar — Apple's
        // control strip is gone and this is the user's own bar (the MTMR-style takeover), which
        // is the whole point of the app. Our widgets fill the ~814pt the OS allocates a
        // third-party item on macOS 26; the right ~190pt it reserves can't be filled (that hard
        // cap defeats every MTMR/Pock full-width technique — all measured to still yield 814),
        // so it renders dark. That's the accepted trade for a real takeover vs. coexisting as a
        // mere extension of Apple's strip (placement 0).
        SystemModal.present(touchBar, replacingControlStrip: true)
        SystemModal.setControlStripPresence(true)
    }

    // MARK: - Staying on top

    private func observeSystemEvents() {
        let workspace = NSWorkspace.shared.notificationCenter
        for name: NSNotification.Name in [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification,
        ] {
            workspace.addObserver(self, selector: #selector(rePresent), name: name, object: nil)
        }

        // Screen unlock is only delivered on the distributed centre.
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(rePresent),
            name: NSNotification.Name("com.apple.screenIsUnlocked"),
            object: nil
        )
    }

    /// Insurance against the macOS 26.0 bug where TouchBarServer stops redrawing, which no
    /// notification reports: re-present once a minute. Runs only while the bar is live (nothing
    /// to redraw otherwise); the 10 s tolerance lets the wake-up ride along with others.
    private func updateWatchdog() {
        guard isLive else {
            watchdog?.invalidate()
            watchdog = nil
            return
        }
        guard watchdog == nil else { return }
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.rePresent() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    /// Re-assert ownership of the strip, only while the bar is live: never resurrect a bar the
    /// user hid, and don't touch it on every app switch while nobody can see it (screens asleep,
    /// locked, lid closed). Coming back into view re-presents through `presenceChanged`.
    @objc private func rePresent() {
        guard isLive else { return }
        // The Terminal menu is Terminal-specific: if the user switches away from Terminal, close
        // it so the main bar (and its context-swapped left control) comes back.
        if isTerminalMenu, NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "com.apple.Terminal" {
            closeTerminalMenu()
            return
        }
        // The Zed menu is Zed-specific: leaving Zed closes it so the main bar returns.
        if isZedMenu, NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "dev.zed.Zed" {
            closeZedMenu()
            return
        }
        presentBar()
    }

    deinit {
        watchdog?.invalidate()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }
}
