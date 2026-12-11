import Foundation
import os

/// Debug log of gesture events, so touch behaviour on the physical Touch Bar (which can't be
/// simulated) can be inspected after the fact. Enabled only when the marker file
/// `~/.config/mytouchbar/gesture-debug` exists, checked once at launch.
///
/// Lines go to the unified log (subsystem `dev.tinker.app`, category `gesture`) at the default
/// level, which the system persists and rotates for us. The old hand-rolled
/// `~/.config/mytouchbar/gesture.log` opened, appended to and closed a file per line, was fed from
/// the audio thread, and grew without bound (218 MB); nothing writes it any more. To read:
///
///     log show --last 1h --predicate 'subsystem == "dev.tinker.app" && category == "gesture"'
///     log stream --predicate 'subsystem == "dev.tinker.app" && category == "gesture"'
///
/// Main-thread callers only in practice, but `Logger` is thread-safe. Never call it from a
/// real-time audio thread: building the message allocates.
enum GestureLog {
    private static let enabled: Bool = {
        let marker = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/mytouchbar/gesture-debug")
        return FileManager.default.fileExists(atPath: marker.path)
    }()

    private static let logger = Logger(subsystem: "dev.tinker.app", category: "gesture")

    /// @autoclosure so the (interpolated) message is never built when logging is disabled —
    /// this is called on every touch event, so eager string construction would be wasteful.
    static func log(_ message: @autoclosure () -> String) {
        guard enabled else { return }
        let text = message()
        logger.notice("\(text, privacy: .public)")
    }
}
