import SwiftUI

/// SwiftUI's `State` property wrapper under a name the compiler won't expand as a macro.
///
/// From the macOS 27 SDK on, `@State` resolves to an attached macro
/// (`SwiftUIMacros.StateMacro`) whose compiler plugin ships only with Xcode. Command Line
/// Tools don't have it, so every `@State` fails with "plugin for module 'SwiftUIMacros' not
/// found". Spelling it `@SwiftUI.State` still hits the macro; a typealias doesn't, and it is
/// the very same wrapper type, so runtime behaviour is unchanged. `make lint` rejects any
/// plain `@State` that creeps back in.
typealias StateBox = SwiftUI.State
