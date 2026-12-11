import SwiftUI
import TinkerCore

/// A toy's Settings page: one grouped `Form`, like a System Settings pane. It opens with
/// `ToyPaneHeader` (switch, cost line and permissions, all from the descriptor, so they are there
/// whether or not the toy exists); a toy's own sections say nothing more about permissions. Below
/// the header: the live instance's sections (`ToyViewProviding`), or else the type's sections for
/// settings kept on disk (`ToyStoredSettingsProviding`), which need no instance and so stay
/// editable while the toy is off. Last, for a toy that declares shortcuts, `ToyShortcutsSection`
/// (rebind, reset, clear; also while off), so a toy's own sections never show its keys. Toys
/// return sections only, never a `Form` of their own: a Form inside this one would lose the
/// grouped look. `ToyManager` is `@Observable`, so switching the toy or rebinding a key here or
/// from the menu redraws the page.
struct ToySettingsPane: View {
    let manager: ToyManager
    let descriptor: ToyDescriptor

    var body: some View {
        let id = descriptor.id
        let toy = manager.toy(id: id)
        Form {
            ToyPaneHeader(descriptor: descriptor,
                          isOn: Binding(get: { manager.isEnabled(id: id) },
                                        set: { manager.setEnabled($0, id: id) }))

            if let toy, let provider = toy as? ToyViewProviding {
                provider.makeSettingsView()
            } else if let stored = manager.toyType(id: id) as? ToyStoredSettingsProviding.Type {
                // Right under the switch: on a long page, below the toy's own sections, it was
                // off screen while the settings above it seemed to do nothing.
                if toy == nil {
                    Section {
                        Text("It's off, so it runs nothing. Changes here apply when you switch it on.")
                            .foregroundStyle(.secondary)
                    }
                }
                stored.makeStoredSettingsView()
            } else if toy == nil {
                Section {
                    Text("Switch it on to use it. While it's off it runs nothing.")
                        .foregroundStyle(.secondary)
                }
            } else if let command = toy as? ToyMenuCommand {
                Section {
                    // Looked up on click: a view holding the toy would keep it alive after it is
                    // switched off.
                    Button(command.menuCommandTitle) {
                        (manager.toy(id: id) as? ToyMenuCommand)?.runMenuCommand()
                    }
                } footer: {
                    // Where the menu puts it (`MenuPlacement`); a group with no header (Tinker's own
                    // tools) has no name to give.
                    if let group = MenuPlacement.group(forToyID: id).title {
                        Text("Also in the Tinker menu, under \(group).")
                    } else {
                        Text("Also in the Tinker menu.")
                    }
                }
            } else if descriptor.shortcuts.isEmpty {
                Section {
                    Text("Nothing to configure. Use it from the Tinker menu.")
                        .foregroundStyle(.secondary)
                }
            }

            if !descriptor.shortcuts.isEmpty {
                ToyShortcutsSection(manager: manager, descriptor: descriptor)
            }
        }
        .formStyle(.grouped)
        // A fresh instance after an off/on cycle gets fresh view state, and no two toys' pages
        // share any.
        .id(PaneIdentity(toyID: id, instance: toy.map { ObjectIdentifier($0) }))
    }
}

private struct PaneIdentity: Hashable {
    let toyID: String
    let instance: ObjectIdentifier?
}
