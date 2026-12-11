import Foundation
@testable import TinkerCore

final class InMemoryStore: KeyValueStore {
    var bools: [String: Bool] = [:]
    var floats: [String: Float] = [:]
    var strings: [String: String] = [:]
    func bool(forKey key: String) -> Bool? { bools[key] }
    func setBool(_ value: Bool, forKey key: String) { bools[key] = value }
    func float(forKey key: String) -> Float? { floats[key] }
    func setFloat(_ value: Float, forKey key: String) { floats[key] = value }
    func string(forKey key: String) -> String? { strings[key] }
    func setString(_ value: String?, forKey key: String) { strings[key] = value }
}

/// A toy that records its lifecycle. A descriptor is static, so each test id is a subclass.
class SpyToy: Toy {
    class var descriptor: ToyDescriptor { .spy("spy") }
    var isEnabled = false
    private(set) var activations = 0
    private(set) var deactivations = 0
    private(set) var handledShortcuts: [String] = []
    private(set) var handledReleases: [String] = []
    /// Runs inside deactivate(), for re-entrancy checks.
    var onDeactivate: (() -> Void)?
    func activate() { activations += 1 }
    func deactivate() { deactivations += 1; onDeactivate?() }
    func handleShortcut(id: String) { handledShortcuts.append(id) }
    func handleShortcutRelease(id: String) { handledReleases.append(id) }
}

final class SpyA: SpyToy { override class var descriptor: ToyDescriptor { .spy("a") } }
final class SpyB: SpyToy { override class var descriptor: ToyDescriptor { .spy("b", cost: .periodic) } }
final class SpyAudio: SpyToy { override class var descriptor: ToyDescriptor { .spy("audio", cost: .audio) } }
/// One bound shortcut (⌥⌘T) and one declared without a key.
final class SpyKeys: SpyToy {
    static let toggleKey = KeyCombo(keyCode: 0x11, modifiers: [.option, .command])
    override class var descriptor: ToyDescriptor {
        .spy("keys", shortcuts: [ToyShortcutSpec(id: "toggle", title: "Toggle", defaultKey: toggleKey),
                                 ToyShortcutSpec(id: "unbound", title: "Unbound")])
    }
}

extension ToyDescriptor {
    static func spy(_ id: String, cost: RestCost = .idle, shortcuts: [ToyShortcutSpec] = []) -> ToyDescriptor {
        ToyDescriptor(metadata: ToyMetadata(id: id, name: id, symbol: "gear", summary: ""),
                      restCost: cost, shortcuts: shortcuts)
    }
}

/// Records what the manager claims and releases.
final class FakeHotkeys: HotkeyRegistrar {
    private(set) var bound: [String: KeyCombo] = [:]
    private(set) var log: [String] = []
    /// Ids register refuses, as when two toys declare the same key.
    var refused: Set<String> = []
    func register(globalId: String, key: KeyCombo) -> Bool {
        log.append("+\(globalId)")
        guard !refused.contains(globalId) else { return false }
        bound[globalId] = key
        return true
    }
    func unregister(globalId: String) {
        log.append("-\(globalId)")
        bound[globalId] = nil
    }
}

final class FakeTargeter: WindowTargeter {
    var next: TargetWindow?
    func focusedWindow() -> TargetWindow? { next }
}

final class FakePinController: PinController {
    var shouldThrow = false
    private(set) var pinned: [UInt32] = []
    private(set) var unpinned: [UInt32] = []
    struct Boom: Error {}
    func pin(_ target: TargetWindow) throws -> Pin {
        if shouldThrow { throw Boom() }
        pinned.append(target.windowID)
        return Pin(windowID: target.windowID, title: target.title, appName: target.appName)
    }
    func unpin(_ pin: Pin) { unpinned.append(pin.windowID) }
}

extension TargetWindow {
    static func stub(_ id: UInt32) -> TargetWindow {
        TargetWindow(windowID: id, pid: 1, frame: .zero, title: "t\(id)", appName: "App")
    }
}
