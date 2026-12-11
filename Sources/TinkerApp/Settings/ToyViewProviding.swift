import SwiftUI

/// App-layer companion to `Toy`: supplies the SwiftUI settings view. Keeps
/// `TinkerCore.Toy` free of SwiftUI. Return `Section`s only: `ToySettingsPane` puts them in the
/// pane's grouped `Form` under `ToyPaneHeader`, which already shows the name, summary, switch and
/// permissions. It is only asked while the toy is on.
protocol ToyViewProviding {
    func makeSettingsView() -> AnyView
}

/// A toy whose settings live on disk, so they stay editable while it is off and no instance
/// exists. Settings shows this view whenever the live instance has no `ToyViewProviding` view,
/// including the whole time the toy is off. Like `ToyViewProviding`, it returns `Section`s only.
/// Declare the conformance in an extension, so only the view is main-actor, not the toy.
@MainActor
protocol ToyStoredSettingsProviding {
    static func makeStoredSettingsView() -> AnyView
}
