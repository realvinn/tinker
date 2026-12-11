import AppKit
import TinkerCore
import TouchBarCore

/// Lock Screen: calls the private `SACLockScreenImmediate` from login.framework — the same
/// function the Apple menu's own "Lock Screen" item calls — resolved weakly with `dlopen`/`dlsym`
/// (never linked), like `PermissionsManager`'s TCC preflight. If a future macOS drops it, falls
/// back to posting ⌃⌘Q, which needs Accessibility like every synthetic key Tinker posts —
/// requested (not just checked) at that point, the way AutoClicker and Always on Top do.
@MainActor
enum QuickActionsLockScreen {
    private typealias LockFunction = @convention(c) () -> Void

    private static let lock: LockFunction? = {
        guard let login = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/A/login", RTLD_NOW),
              let symbol = dlsym(login, "SACLockScreenImmediate") else { return nil }
        return unsafeBitCast(symbol, to: LockFunction.self)
    }()

    static func run(permissionGate: PermissionGate?) {
        if let lock {
            lock()
            return
        }
        guard let gate = permissionGate, gate.ensure([.accessibility]) else {
            QuickActionsHUDPresenter.show(.accessibilityNeeded(for: "lock the screen"))
            return
        }
        // ⌃⌘Q: the same shortcut as the Apple menu's "Lock Screen".
        KeyPress.postKeyCode(12, modifiers: [.command, .control])
    }
}
