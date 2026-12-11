/// Ref-counts how many "regular-activation" windows (Touch Bar editor, Settings, Eject Helper)
/// are open, so the app is `.regular` (Dock icon + focusable) exactly while ≥1 is open and returns
/// to `.accessory` when the last closes. Without a shared count each window owner flipped the app's
/// activation policy independently, so closing one window dropped the Dock icon while another window
/// was still open. Pure and UI-free; the app layer applies the real `NSApp` policy on the
/// transitions this reports.
public struct ActivationRefCount {
    public private(set) var count = 0
    public init() {}

    /// Increment. Returns `true` iff this was the 0→1 transition (app should become `.regular`).
    public mutating func acquire() -> Bool {
        count += 1
        return count == 1
    }

    /// Decrement (clamped at 0). Returns `true` iff this was the →0 transition (app → `.accessory`).
    public mutating func release() -> Bool {
        guard count > 0 else { return false }
        count -= 1
        return count == 0
    }
}
