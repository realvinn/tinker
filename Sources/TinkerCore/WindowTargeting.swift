import Foundation
import CoreGraphics

/// A resolved on-screen window that a toy can act on. `windowID` is the
/// CGWindowID (a UInt32). Core imports only Foundation + CoreGraphics (types,
/// not UI) — no AppKit/SwiftUI/ScreenCaptureKit.
public struct TargetWindow: Equatable {
    public let windowID: UInt32
    public let pid: Int32
    public let frame: CGRect
    public let title: String
    public let appName: String
    public init(windowID: UInt32, pid: Int32, frame: CGRect, title: String, appName: String) {
        self.windowID = windowID; self.pid = pid; self.frame = frame
        self.title = title; self.appName = appName
    }
}

/// Resolves the window the user currently intends to act on.
public protocol WindowTargeter {
    func focusedWindow() -> TargetWindow?
}
