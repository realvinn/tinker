import AppKit
import CoreGraphics
import TinkerCore

/// The displays macOS has online, as the matcher wants them. `CoreDisplay_DisplayCreateInfoDictionary`
/// is private (resolved with `dlsym`, so a macOS without it only loses the registry path and the
/// matcher falls back to the EDID); it is the one call that says which framebuffer a
/// `CGDirectDisplayID` is on, which is what tells two identical monitors apart.
enum DisplayRegistry {
    private typealias InfoFn = @convention(c) (UInt32) -> Unmanaged<CFDictionary>?
    private static let info: InfoFn? = {
        guard let image = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY),
              let address = dlsym(image, "CoreDisplay_DisplayCreateInfoDictionary") else { return nil }
        return unsafeBitCast(address, to: InfoFn.self)
    }()

    /// Online displays: the members of a mirror set are each a physical monitor with its own DDC, so
    /// they all count, and so does one that is asleep (its reads fail and say so).
    /// `names` comes from `NSScreen.localizedName`, which AppKit wants on the main thread, so the
    /// caller passes it in.
    static func current(names: [UInt32: String]) -> [DisplayFacts] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).compactMap { id in
            let location = (info?(id)?.takeRetainedValue() as? [String: Any])?["IODisplayLocation"] as? String
            return DisplayFacts(
                id: id, name: names[id] ?? "Display \(id)", isBuiltIn: CGDisplayIsBuiltin(id) != 0,
                vendor: UInt16(truncatingIfNeeded: CGDisplayVendorNumber(id)),
                product: UInt16(truncatingIfNeeded: CGDisplayModelNumber(id)),
                serial: CGDisplaySerialNumber(id), registryPath: location)
        }
    }

    /// Each screen's frame in global AppKit coordinates, by display id. Main thread.
    @MainActor
    static func screenFrames() -> [DisplayFrame] {
        NSScreen.screens.compactMap { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
                .map { DisplayFrame(id: $0.uint32Value, frame: screen.frame) }
        }
    }

    /// `NSScreen.localizedName` by display id. Main thread.
    @MainActor
    static func screenNames() -> [UInt32: String] {
        var names: [UInt32: String] = [:]
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            names[number.uint32Value] = screen.localizedName
        }
        return names
    }
}
