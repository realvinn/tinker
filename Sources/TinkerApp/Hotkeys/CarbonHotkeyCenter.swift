import AppKit
import Carbon.HIToolbox
import os
import TinkerCore

private let log = Logger(subsystem: "dev.tinker.app", category: "hotkeys")

/// Registers system-wide hotkeys via Carbon `RegisterEventHotKey` (works
/// regardless of which app is focused, and needs no Accessibility permission)
/// and reports presses by global id (`"<toyId>/<shortcutId>"`) through `onPress`, and the key coming
/// back up through `onRelease` (hold-to-talk: Dictation).
///
/// Holds no binding of its own: `ToyManager` registers each toy's shortcuts
/// (the user's binding from Settings, else the declared default) when the toy is
/// enabled, re-registers one when it is rebound, and unregisters them when the
/// toy is disabled, so a switched-off toy keeps no key from other apps.
final class CarbonHotkeyCenter: HotkeyRegistrar {
    /// Called on the main thread with the global id of the pressed hotkey.
    var onPress: ((String) -> Void)?
    /// Called on the main thread with the global id of a hotkey whose key came back up
    /// (`kEventHotKeyReleased`). Not checked: whether it arrives when the modifiers are let go before
    /// the key; a hold-to-talk toy also needs its own time limit.
    var onRelease: ((String) -> Void)?

    private var handlerRef: EventHandlerRef?
    private var hotKeys: [String: (id: UInt32, ref: EventHotKeyRef)] = [:]
    // Carbon id → global id. Ids are never reused, and never 0: a failed event
    // read leaves the id zeroed, so 0 must not name a live binding.
    private var globalIds: [UInt32: String] = [:]
    private var nextID: UInt32 = 1

    init() {
        installHandler()
    }

    deinit {
        for (_, hotKey) in hotKeys { UnregisterEventHotKey(hotKey.ref) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }

    @discardableResult
    func register(globalId: String, key: KeyCombo) -> Bool {
        unregister(globalId: globalId)
        let id = nextID
        nextID += 1
        let hotKeyID = EventHotKeyID(signature: OSType(0x746E_6B72), id: id) // 'tnkr'
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(key.keyCode), Self.carbonModifiers(key.modifiers), hotKeyID,
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            // eventHotKeyExistsErr: this process already registered the combination (two toys
            // declaring the same key). Other apps don't make it fail: Carbon lets several
            // processes register one combination, so there is no "taken" answer to report.
            log.error("""
                RegisterEventHotKey \(globalId, privacy: .public) (\(key.modifierSymbols, privacy: .public) \
                key \(key.keyCode)) failed (\(status))
                """)
            return false
        }
        hotKeys[globalId] = (id, ref)
        globalIds[id] = globalId
        log.debug("claimed \(key.modifierSymbols, privacy: .public)\(key.keyCode) for \(globalId, privacy: .public)")
        return true
    }

    func unregister(globalId: String) {
        guard let hotKey = hotKeys.removeValue(forKey: globalId) else { return }
        UnregisterEventHotKey(hotKey.ref)
        globalIds[hotKey.id] = nil
        log.debug("released \(globalId, privacy: .public)")
    }

    private static func carbonModifiers(_ modifiers: KeyCombo.Modifiers) -> UInt32 {
        var flags = 0
        if modifiers.contains(.command) { flags |= cmdKey }
        if modifiers.contains(.option) { flags |= optionKey }
        if modifiers.contains(.control) { flags |= controlKey }
        if modifiers.contains(.shift) { flags |= shiftKey }
        return UInt32(flags)
    }

    fileprivate func handle(id: UInt32, released: Bool) {
        guard let globalId = globalIds[id] else { return }
        if released { onRelease?(globalId) } else { onPress?(globalId) }
    }

    private func installHandler() {
        var specs = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        let callback: EventHandlerUPP = { _, event, userData in
            guard let userData, let event else { return noErr }
            let center = Unmanaged<CarbonHotkeyCenter>.fromOpaque(userData).takeUnretainedValue()
            var hkID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hkID)
            // A failed read leaves hkID zeroed; without this guard a bogus id 0 would be
            // routed (and any future binding registered as 0 would misfire).
            guard status == noErr else {
                log.error("hotkey GetEventParameter failed (\(status))")
                return noErr
            }
            center.handle(id: hkID.id, released: GetEventKind(event) == UInt32(kEventHotKeyReleased))
            return noErr
        }
        let status = InstallEventHandler(GetApplicationEventTarget(), callback, specs.count, &specs,
                                         Unmanaged.passUnretained(self).toOpaque(), &handlerRef)
        if status != noErr { log.error("InstallEventHandler failed (\(status))") }
    }
}
