import AppKit
import TouchBarCore

/// One action a Zed menu button performs. `.type` types a shell line into the focused terminal and
/// presses Return; `.keychord` posts a keycode + modifiers (e.g. Ctrl+` to toggle Zed's terminal
/// panel). Both go through KeyPress (CGEvent), so both need Accessibility — Zed exposes no
/// AppleScript path.
enum ZedAction {
    case type(String)
    case keychord(UInt16, [KeyModifier])
}

/// A labelled Zed menu button: what it says on the bar, and what it does.
struct ZedCommand {
    let label: String
    let action: ZedAction
}

enum ZedCommands {
    /// Runs a menu action via KeyPress. `.type` types the line + Enter; `.keychord` posts the keycode.
    static func run(_ action: ZedAction) {
        switch action {
        case .type(let line):
            KeyPress.type(line, pressEnter: true)
        case .keychord(let keyCode, let modifiers):
            KeyPress.postKeyCode(keyCode, modifiers: modifiers)
        }
    }

    /// Keycode 50 (kVK_ANSI_Grave) is the ` / ~ key; Ctrl+` toggles Zed's integrated terminal panel.
    private static let graveKeyCode: UInt16 = 50

    /// v1 Python-dev command set. `venv` reuses `ZedVenv.command` (the activate-or-create one-liner).
    /// A future language-swap adds sibling lists (`javascript`, `rust`, …) and repoints which one the
    /// menu renders — the model and menu builder don't change.
    static let python: [ZedCommand] = [
        ZedCommand(label: "venv", action: .type(ZedVenv.command)),
        ZedCommand(label: "⌨ term", action: .keychord(graveKeyCode, [.control])),
        ZedCommand(label: "pytest", action: .type("python3 -m pytest")),
        ZedCommand(label: "pip -r", action: .type("pip install -r requirements.txt")),
        ZedCommand(label: "py", action: .type("python3")),
    ]
}
