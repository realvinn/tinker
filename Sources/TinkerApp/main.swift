import AppKit

// `--terminal-probe` sends the very Apple Event the Terminal colour controls use, reports what
// macOS said, and exits without starting the app. Automation permission is granted per
// (app, target app) — so when the sliders and swatches "do nothing", this is the authoritative
// answer as to whether the event is being refused. Run the binary INSIDE the built .app bundle
// (`Tinker.app/Contents/MacOS/Tinker --terminal-probe`); the bare build product has no bundle
// identity, so TCC would judge it as a different client and the result would be meaningless.
if CommandLine.arguments.contains("--terminal-probe") {
    TerminalColor.probe()
    exit(0)
}

// `--diagnose` exercises each action path for real and reports what the system actually did;
// `--selfcheck` verifies every private symbol we depend on still resolves. Both exit without
// starting the app. Run them INSIDE the built .app bundle for the same TCC-identity reason as
// `--terminal-probe` above — `make diagnose` and `make selfcheck` do that for you.
if CommandLine.arguments.contains("--diagnose") {
    exit(MainActor.assumeIsolated { runDiagnostics() })
}
if CommandLine.arguments.contains("--selfcheck") {
    exit(runSelfCheck())
}

let delegate = AppDelegate()
let app = NSApplication.shared
app.delegate = delegate
app.run()
