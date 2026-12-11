/// The Python venv activate-or-create shell one-liner, typed into Zed's terminal by the `venv`
/// button of the Zed sub-menu (see ZedCommands.python / TouchBarController.showZedMenu). Kept as a
/// plain string — Zed exposes no AppleScript dictionary, so the command is delivered via
/// KeyPress.type (CGEvent), which needs Accessibility.
enum ZedVenv {
    /// Runs relative to whatever directory the shell is currently in — the command resolves the
    /// folder itself, so no external cwd detection is needed. `.venv` is checked before `venv`
    /// (modern default: uv, poetry, VS Code); a new venv is created with the stdlib `python3 -m venv`.
    static let command =
        "if [ -d .venv ]; then source .venv/bin/activate; elif [ -d venv ]; then source venv/bin/activate; else python3 -m venv .venv && source .venv/bin/activate; fi"
}
