import Foundation

/// A live pin. Heavy resources (panel, capture stream) live in the app-layer
/// controller keyed by `windowID`; this is the pure identity the registry tracks.
public struct Pin: Equatable {
    public let windowID: UInt32
    public let title: String
    public let appName: String
    public init(windowID: UInt32, title: String, appName: String) {
        self.windowID = windowID; self.title = title; self.appName = appName
    }

    /// "App — Window title", for the mirror panel's hover overlay: just the one name when the
    /// other is empty (a window with no title, or a target with no resolvable app name).
    public var label: String {
        switch (appName.isEmpty, title.isEmpty) {
        case (false, false): return "\(appName) — \(title)"
        case (false, true): return appName
        case (true, false): return title
        case (true, true): return ""
        }
    }
}

/// Creates and tears down the floating mirror for a target window.
public protocol PinController: AnyObject {
    func pin(_ target: TargetWindow) throws -> Pin
    func unpin(_ pin: Pin)
}
