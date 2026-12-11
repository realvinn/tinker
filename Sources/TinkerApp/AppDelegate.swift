import AppKit
import CoreAudio
import IOKit
import os
import TinkerCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Toy switches at debug level (`log stream --level debug --predicate 'subsystem ==
    /// "dev.tinker.app"'`), leaks as errors.
    private static let log = Logger(subsystem: "dev.tinker.app", category: "toys")
    private var manager: ToyManager!
    private var status: StatusItemController!
    private var settings: SettingsWindowController!
    private var dashboard: DashboardWindowController!
    private var hotkeys: CarbonHotkeyCenter!
    private var toyChanges: CancelHandle?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        allowIdleSleepDuringAudioIO()

        // Cap every AX question this process asks. The default wait is ~1.5s PER attribute read,
        // and an unresponsive target app blocks the caller for the full duration — on the main
        // thread, that is a frozen Touch Bar. AppToggle reads a foreign app's window list several
        // times per tap, so the default turns one beachballing Electron app into a multi-second
        // stall. Set on the system-wide element, which every element created afterwards inherits.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.35)

        hotkeys = CarbonHotkeyCenter()
        manager = ToyManager(store: DefaultsStore(), hotkeys: hotkeys)
        // So a Touch Bar button's "Tinker shortcut" action (and its editor picker) can reach the
        // toy it names — see ActionDispatcher.toyManager.
        ActionDispatcher.toyManager = manager
        manager.onLeak = { id in
            Self.log.error("\(id, privacy: .public) is still alive after being switched off: its deactivate() leaves something holding it")
        }
        let router = HotkeyRouter(manager: manager)
        hotkeys.onPress = { router.route(globalId: $0) }
        hotkeys.onRelease = { router.routeRelease(globalId: $0) }
        registerToys()
        // Before bootstrap, so launch logs which toys start. The menu reads toy state when it
        // opens, so a switch needs nothing from it; only the menu-bar wrench, visible while the
        // menu is closed, has to notice that the toy reporting something active may be gone.
        toyChanges = manager.observe { [weak self] id in
            guard let self else { return }
            Self.log.debug("\(id, privacy: .public) \(self.manager.isEnabled(id: id) ? "on" : "off", privacy: .public)")
            self.status?.refreshIcon()
        }

        // First run (and any toy added since): only what costs nothing until used, plus the
        // Touch Bar on a Mac that has one. Saved choices are never overridden.
        manager.bootstrap(firstRun: .essentials(manager.descriptors,
                                                plus: Self.hasTouchBar ? [TouchBarToy.descriptor.id] : []))

        status = StatusItemController(manager: manager)
        settings = SettingsWindowController(manager: manager)
        status.onOpenSettings = { [weak self] in self?.settings.show() }
        dashboard = DashboardWindowController(manager: manager)
        status.onOpenDashboard = { [weak self] in self?.dashboard.show() }
        ActivationPolicyCoordinator.shared.mainMenu = MainMenu.make { [weak self] in self?.settings.show() }
    }

    /// Every toy Tinker ships. The order is the order they start in at launch, and the order
    /// within a group wherever toys are listed: the menu's sections, Settings' sidebar and the
    /// Toys switches all group them first (`MenuPlacement` in TinkerCore, where a new toy's id
    /// also needs its group). Registering costs nothing: a factory runs only when its toy is
    /// switched on, and the instance it returns is dropped when the toy is switched off.
    /// Callbacks wired here must not capture the toy.
    private func registerToys() {
        manager.register(AlwaysOnTopToy.self) {
            let toy = AlwaysOnTopToy()
            toy.permissionGate = PermissionsManager()
            return toy
        }
        manager.register(PerAppAudioToy.self) { PerAppAudioToy() }
        manager.register(SoundDevicesToy.self) { SoundDevicesToy() }
        manager.register(EjectHelperToy.self) { EjectHelperToy() }
        manager.register(ScreenToolsToy.self) {
            let toy = ScreenToolsToy()
            toy.permissionGate = PermissionsManager()
            return toy
        }
        manager.register(AutoClickerToy.self) {
            let toy = AutoClickerToy()
            toy.permissionGate = PermissionsManager()
            return toy
        }
        manager.register(TouchBarToy.self) {
            let toy = TouchBarToy()
            toy.permissionGate = PermissionsManager()
            return toy
        }
        manager.register(CleanModeToy.self) { CleanModeToy() }
        manager.register(KeepAwakeToy.self) { KeepAwakeToy() }
        manager.register(QuickActionsToy.self) {
            let toy = QuickActionsToy()
            toy.permissionGate = PermissionsManager()
            return toy
        }
        manager.register(WindowLayoutToy.self) {
            let toy = WindowLayoutToy()
            toy.permissionGate = PermissionsManager()
            return toy
        }
        manager.register(ClipboardHistoryToy.self) { [weak self] in
            let toy = ClipboardHistoryToy()
            toy.permissionGate = PermissionsManager()
            // Its "can't read the clipboard" status row: the toy's own page says what to allow.
            toy.openSettings = { [weak self] in self?.settings.show(toyID: ClipboardHistoryToy.descriptor.id) }
            return toy
        }
        manager.register(DictationToy.self) { [weak self] in
            let toy = DictationToy()
            toy.permissionGate = PermissionsManager()
            // Esc while a dictation runs: the manager owns the claim, so a shortcut recorder's
            // suspension releases it too.
            toy.holdKey = { [weak self] id, key in self?.manager.holdKey(key, globalId: id) }
            return toy
        }
        manager.register(QuitGuardToy.self) { [weak self] in
            let toy = QuitGuardToy()
            // Lets the toy hand ⌘Q back to an app that must see it (the manager owns the claim).
            let ref = ShortcutRef(toyId: QuitGuardToy.descriptor.id, shortcutId: QuitGuardToy.shortcutID)
            toy.pauseKey = { [weak self] paused in self?.manager.setShortcutPaused(paused, for: ref) }
            return toy
        }
        manager.register(BluetoothSleepToy.self) { BluetoothSleepToy() }
        manager.register(SystemMonitorToy.self) { [weak self] in
            let toy = SystemMonitorToy()
            // "Settings…" in the menu-bar readout's own menu: the page that configures the readout.
            toy.openSettings = { [weak self] in self?.settings.show(toyID: SystemMonitorToy.descriptor.id) }
            return toy
        }
        manager.register(AgentUsageToy.self) { AgentUsageToy() }
        manager.register(DisplaysToy.self) { DisplaysToy() }
    }

    /// True on a Mac with a Touch Bar. Apple Silicon models expose its display as the `dispdfr`
    /// device-tree node; TouchBarServer also publishes a `TouchBarUserDevice` HID device on every
    /// Touch Bar Mac. Two registry lookups, about 0.1 ms each; only asked on a first run.
    private static var hasTouchBar: Bool {
        func exists(_ matching: CFDictionary) -> Bool {
            let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
            guard service != 0 else { return false }
            IOObjectRelease(service)
            return true
        }
        if exists(IOServiceNameMatching("dispdfr")) { return true }
        let hid = IOServiceMatching("IOHIDUserDevice") as NSMutableDictionary
        hid["IOPropertyMatch"] = ["Product": "TouchBarUserDevice"]
        return exists(hid)
    }

    /// Lets the Mac idle-sleep while Tinker's own audio IO runs. By default coreaudiod holds a
    /// PreventUserIdleSystemSleep assertion for every running IO context, and the visualizer's
    /// system-audio tap runs one from launch, so the Mac could never idle-sleep while Tinker was
    /// open. The property is per client process: an app whose audio Tinker taps or routes keeps
    /// its own assertion, so music still holds the Mac awake. Set before any toy starts audio.
    private func allowIdleSleepDuringAudioIO() {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertySleepingIsAllowed,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var allowed: UInt32 = 1
        let status = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                0, nil, UInt32(MemoryLayout<UInt32>.size), &allowed)
        if status != noErr {
            audioLog.error("allowing idle sleep during audio IO failed (osstatus \(status, privacy: .public))")
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Tear down audio taps / mirror streams so nothing leaks on quit. The toys stay saved as
        // on, so the next launch brings the same set back.
        manager?.shutdown()
    }
}
