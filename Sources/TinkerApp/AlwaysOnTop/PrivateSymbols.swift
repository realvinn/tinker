import ApplicationServices

// The single private symbol Tinker relies on. Stable since ~10.10; used by
// AeroSpace, alt-tab, yabai. It is one exported function (not per-build memory
// offsets), so its fragility surface is minimal. Kept isolated here.
@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError
