import AppKit

/// The simple way for a toy to contribute one always-the-same command to the status-bar menu: a
/// title and what it runs. Clean Mode, Eject Helper and the Touch Bar editor use it; each opens a
/// window and has nothing else to say. The menu places the row in the group `MenuPlacement`
/// (TinkerCore) lists for the toy's id, and a toy with no Settings page of its own gets the same
/// command as a button on its page (`ToySettingsPane`).
///
/// Anything more (a key shown beside the row, a submenu, several rows, a status row while
/// something runs) is `ToyMenuProviding`; that file says how to move over. A toy that adopts both
/// is shown through `ToyMenuProviding` only.
protocol ToyMenuCommand {
    /// The row's title, named for what it does or after the toy.
    var menuCommandTitle: String { get }
    func runMenuCommand()
}
