// swift-tools-version: 6.0
import PackageDescription

// Dependency-free by design: the app builds under Command Line Tools (no full
// Xcode). Hotkeys use Carbon RegisterEventHotKey, persistence uses UserDefaults,
// launch-at-login uses SMAppService — all first-party, no #Preview macro plugins.
// CLT ship only the Observation, Swift and swift-testing macro plugins: from the
// macOS 27 SDK on, SwiftUI's `@State` is a macro too, so views write `@StateBox`
// (Support/StateBox.swift) and `make lint` rejects the macro spelling.
// macOS 26 floor; 27-only APIs sit behind `#available(macOS 27, *)`. The string form
// is deliberate: `.v26` needs swift-tools-version 6.2.
let package = Package(
    name: "Tinker",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "TinkerCore", targets: ["TinkerCore"]),
        .executable(name: "TinkerApp", targets: ["TinkerApp"]),
        .library(name: "TouchBarCore", targets: ["TouchBarCore"]),
    ],
    targets: [
        .target(name: "TinkerCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(
            name: "TinkerApp",
            dependencies: ["TinkerCore", "CPrivateTouchBar", "TouchBarCore"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
            ]
        ),
        .testTarget(name: "TinkerCoreTests", dependencies: ["TinkerCore"],
                    swiftSettings: [.swiftLanguageMode(.v5)]),
        // The private frameworks are linked weakly (DisplayServices through its weak_import
        // functions), so a macOS that drops one still launches Tinker: only what needs it is
        // missing (SystemModal.isAvailable keeps the Touch Bar toy off). A strong link failed at
        // dyld, before any toy could start.
        .target(
            name: "CPrivateTouchBar",
            linkerSettings: [
                .unsafeFlags(["-F/System/Library/PrivateFrameworks",
                              "-Xlinker", "-weak_framework", "-Xlinker", "DFRFoundation",
                              "-Xlinker", "-weak_framework", "-Xlinker", "CoreBrightness"]),
                .linkedFramework("DisplayServices"),
                .linkedFramework("IOKit"),
            ]
        ),
        .target(name: "TouchBarCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "TouchBarCoreTests", dependencies: ["TouchBarCore"],
                          swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
