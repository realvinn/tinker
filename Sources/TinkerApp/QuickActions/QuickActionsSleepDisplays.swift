import Foundation
import TinkerCore

/// Sleep Displays: `pmset displaysleepnow` turns the displays off without affecting the Mac
/// itself, run off the main thread through `ScriptRunner`. No permission and no HUD: the screens
/// going dark is its own feedback.
enum QuickActionsSleepDisplays {
    static func run() {
        DispatchQueue.global(qos: .userInitiated).async {
            _ = ScriptRunner.runProgram("/usr/bin/pmset", ["displaysleepnow"])
        }
    }
}
