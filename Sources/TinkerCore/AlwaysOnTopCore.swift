import Foundation

public enum ToggleResult: Equatable {
    case pinned(Pin)
    case unpinned(UInt32)
    case noTarget
    case failed
}

/// Orchestrates the pin/unpin toggle: resolve the focused window, then either
/// unpin it (if already pinned) or create a new pin.
public final class AlwaysOnTopEngine {
    private let targeter: WindowTargeter
    private let controller: PinController
    private let registry: PinRegistry

    public init(targeter: WindowTargeter, controller: PinController, registry: PinRegistry) {
        self.targeter = targeter
        self.controller = controller
        self.registry = registry
    }

    public var activePins: [Pin] { registry.pins }

    @discardableResult
    public func toggleFocused() -> ToggleResult {
        guard let target = targeter.focusedWindow() else { return .noTarget }
        if let existing = registry.pin(forWindow: target.windowID) {
            controller.unpin(existing)
            registry.remove(windowID: existing.windowID)
            return .unpinned(existing.windowID)
        }
        do {
            let pin = try controller.pin(target)
            registry.add(pin)
            return .pinned(pin)
        } catch {
            return .failed
        }
    }

    /// Unpin a specific window (used by the menu's per-pin "Unpin" action).
    public func unpin(windowID: UInt32) {
        guard let pin = registry.pin(forWindow: windowID) else { return }
        controller.unpin(pin)
        registry.remove(windowID: windowID)
    }

    public func unpinAll() {
        for pin in registry.pins {
            controller.unpin(pin)
            registry.remove(windowID: pin.windowID)
        }
    }
}
