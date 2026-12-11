import Foundation
import os
import ServiceManagement

private let log = Logger(subsystem: "dev.tinker.app", category: "settings")

/// Thin wrapper over `SMAppService.mainApp` (replaces the LaunchAtLogin package).
enum LaunchAtLoginService {
    /// `.requiresApproval`: registered, but off under System Settings › General › Login Items, so
    /// it won't launch until allowed there.
    static var status: SMAppService.Status { SMAppService.mainApp.status }

    static var isEnabled: Bool { status == .enabled }

    static func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }

    static func set(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            log.error("launch at login \(enabled ? "on" : "off", privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
