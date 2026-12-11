// Liquid Glass rules for Tinker's own windows (macOS 26+). No code lives here on purpose: this
// replaces the old whole-window `TahoeGlass` wrapper, which laid a second glass under the Settings
// sidebar's own, gave Clean Mode five separate blur passes, and detached (so freed) each window's
// SwiftUI controller when it re-parented the content view.
//
// - Standard components are already glass: toolbars and titlebars, NavigationSplitView sidebars,
//   popovers, menus and sheets. Put nothing glass under or inside them.
// - Explicit glass (`.glassEffect`, `.buttonStyle(.glass)`, NSGlassEffectView) is for small
//   floating controls and overlays: the click indicator, the hotkey HUD (GlassHUD.swift: one
//   capsule, nothing glass inside it). Group neighbours in one GlassEffectContainer /
//   NSGlassEffectContainerView: each loose glass element is its own backdrop pass (8 → 1 measured).
// - Never tint window- or panel-sized glass. `tintColor` / `.tint()` is not an alpha overlay: the
//   glass pipeline saturates it, so even a 12% accent washed whole windows in the accent hue
//   (f6daaf6). Colour comes from system accents on controls (`.glassProminent`, `.tint` on a
//   control); only knob-sized glass may carry a tint.
// - SwiftUI windows keep `contentViewController = NSHostingController` (or an NSHostingView as
//   `contentView`) and draw any glass inside the SwiftUI root, never by swapping the content view.
// - A window whose `.toolbar` / `.navigationTitle` should reach the unified titlebar uses an
//   NSHostingView with `sceneBridgingOptions = [.toolbars, .title]` (Settings, Editor): on 27 an
//   NSHostingController as content view controller ignored the option, so no toolbar and a stale
//   title (measured). Toolbar buttons are already glass; `.glassProminent` marks the one primary
//   action, which renders as its own tinted capsule beside the shared toolbar glass (one extra
//   backdrop pass, measured) rather than on top of it.
// - Content stays content: the Touch Bar preview strip and the mirror panel are opaque, with
//   continuous corners; grouped Forms sit on the window background.
// - The Touch Bar strip can't take glass: TouchBarServer draws third-party items as flat pixels.
