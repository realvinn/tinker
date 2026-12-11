import Foundation
import os

private let log = Logger(subsystem: "dev.tinker.app", category: "screen-tools")

/// Runs `screencapture -i -x` (interactive selection, no camera shutter sound) to a temp PNG, for
/// "Copy Text from Screen" (read by the OCR server) and "Scan QR Code" (read with Vision).
///
/// The process runs asynchronously and `completion` fires on main from its `terminationHandler`:
/// never `waitUntilExit()`, which would block the toy's caller (a hotkey handler, a menu click) for
/// as long as the user takes to drag a selection. Esc during the selection makes `screencapture`
/// exit 0 having written nothing, which reads the same as any other failure to produce a file:
/// `completion(nil)`, so a cancelled capture does nothing rather than showing an empty result.
enum ScreenCapture {
    /// Returns the running process so a caller torn down mid-selection (the toy switched off, or
    /// Tinker quitting) can `.terminate()` it instead of leaving the interactive overlay running.
    @discardableResult
    static func captureSelection(completion: @escaping (URL?) -> Void) -> Process {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tinker-screen-tools-\(UUID().uuidString)")
            .appendingPathExtension("png")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-i", "-x", url.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { finished in
            let exists = FileManager.default.fileExists(atPath: url.path)
            if !exists {
                log.debug("screencapture exited \(finished.terminationStatus, privacy: .public) with no file (Esc, or nothing to select, or terminated)")
            }
            DispatchQueue.main.async { completion(exists ? url : nil) }
        }
        do {
            try process.run()
        } catch {
            log.error("couldn't launch screencapture: \(error.localizedDescription, privacy: .public)")
            DispatchQueue.main.async { completion(nil) }
        }
        return process
    }
}
