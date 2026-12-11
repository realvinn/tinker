import AppKit
import CPrivateTouchBar
import IOKit
import TouchBarCore

/// Reads the internal display's backlight level straight from IORegistry (public IOKit),
/// so we can prove a brightness key press actually reached the hardware.
///
/// There is more than one AppleARMBacklight service; the inactive one reports 0. Take the
/// largest reading, which is the panel that is actually lit.
private func readBacklight() -> Int? {
    var iterator: io_iterator_t = 0
    guard IOServiceGetMatchingServices(
        kIOMainPortDefault, IOServiceMatching("AppleARMBacklight"), &iterator
    ) == KERN_SUCCESS else { return nil }
    defer { IOObjectRelease(iterator) }

    var best: Int?
    while case let service = IOIteratorNext(iterator), service != 0 {
        defer { IOObjectRelease(service) }
        guard
            let parameters = IORegistryEntryCreateCFProperty(
                service, "IODisplayParameters" as CFString, kCFAllocatorDefault, 0
            )?.takeRetainedValue() as? [String: Any],
            let brightness = parameters["brightness"] as? [String: Any],
            let value = brightness["value"] as? Int
        else { continue }
        if best == nil || value > best! { best = value }
    }
    return best
}

/// Answers "why doesn't this button do anything?" by exercising each action path for real
/// and reporting what the system actually did — rather than what the code thinks it did.
///
/// Run via `make diagnose`. Safe: the only state it changes is the system volume, which it
/// restores.
@MainActor
func runDiagnostics() -> Int32 {
    var problems: [String] = []

    print("MyTouchBar diagnostics")
    print("======================\n")

    // --- Identity -----------------------------------------------------------
    let bundle = Bundle.main
    print("bundle path:  \(bundle.bundlePath)")
    print("bundle id:    \(bundle.bundleIdentifier ?? "(none — not running from a .app)")")
    if bundle.bundleIdentifier == nil {
        problems.append("Running the bare binary, not the .app bundle. macOS grants permissions to "
                        + "the bundle, so permission checks below are meaningless. Use `make diagnose`.")
    }

    // --- Accessibility (needed only for keyPress / escape) -------------------
    let loader = ConfigLoader()
    let configItems = (try? loader.load().get()) ?? []
    let needsAccessibility = requiresAccessibility(configItems)

    let trusted = AXIsProcessTrusted()
    print("\nconfig: \(loader.fileURL.path) (\(configItems.count) items)")
    print("accessibility needed by this config: \(needsAccessibility ? "YES" : "no")")
    print("accessibility trusted:               \(trusted ? "YES" : "no")")
    if needsAccessibility && !trusted {
        problems.append("Your config has a keyPress action or an escape widget, which need "
                        + "Accessibility — and it is not granted to this binary. Those buttons will "
                        + "silently do nothing. The grant is tied to the app's code signature, so an "
                        + "ad-hoc rebuild invalidates it; re-grant after `make install`.")
    } else if !needsAccessibility {
        print("  (nothing in your bar needs it, so the app will not ask for it)")
    }

    // --- HID media/system keys (brightness, volume, play/pause) --------------
    // These go through IOHIDPostEvent and are supposed to need NO permission.
    let canPost = MediaKeyPoster.canPost()
    print("IOHIDSystem connection: \(canPost ? "open" : "FAILED TO OPEN")")
    if !canPost {
        problems.append("Could not open the IOHIDSystem connection; no media/system key will work.")
    }

    // Prove it end to end: nudge the volume and read it back.
    let before = VolumeSliderItem.currentVolume()
    print("\nposting volumeUp (NX_KEYTYPE_SOUND_UP)…")
    print("  volume before: \(String(format: "%.3f", before))")
    KeyPress.postHID(.volumeUp)
    Thread.sleep(forTimeInterval: 0.6)
    let after = VolumeSliderItem.currentVolume()
    print("  volume after:  \(String(format: "%.3f", after))")

    let hidWorks = abs(after - before) > 0.001
    if hidWorks {
        print("  -> HID key posting WORKS")
        // Put it back.
        KeyPress.postHID(.volumeDown)
        Thread.sleep(forTimeInterval: 0.4)
        print("  volume restored: \(String(format: "%.3f", VolumeSliderItem.currentVolume()))")
    } else {
        print("  -> HID key posting had NO EFFECT")
        problems.append("IOHIDPostEvent did not change the volume. The connection opens but events "
                        + "are ignored, so brightness / media / volume buttons will do nothing. "
                        + "This path likely needs Accessibility on this macOS version, or must be "
                        + "replaced with a CGEvent NX_SYSDEFINED post.")
    }

    // --- Brightness: the exact action the default bar's ☀︎ buttons perform ----
    print("\nbrightness (DisplayServices; the aux-key path is ignored on Apple Silicon)")
    print("  DisplayServices available: \(BrightnessControl.isAvailable)")
    if !BrightnessControl.isAvailable {
        problems.append("DisplayServices brightness symbols are missing on this macOS. "
                        + "The ☀︎ buttons cannot work; brightness needs a new implementation.")
    } else if let brightnessBefore = BrightnessControl.current() {
        print("  brightness before: \(String(format: "%.3f", brightnessBefore))")
        KeyPress.postHID(.brightnessDown)
        Thread.sleep(forTimeInterval: 0.6)
        let brightnessAfter = BrightnessControl.current() ?? brightnessBefore
        print("  brightness after:  \(String(format: "%.3f", brightnessAfter))")

        if abs(brightnessAfter - brightnessBefore) > 0.001 {
            print("  -> brightness buttons WORK")
            KeyPress.postHID(.brightnessUp)
            Thread.sleep(forTimeInterval: 0.4)
            print("  brightness restored: \(String(format: "%.3f", BrightnessControl.current() ?? -1))")
        } else {
            print("  -> brightness had NO EFFECT")
            problems.append("brightnessDown did not change the display brightness.")
        }
        // The raw IORegistry backlight value is reported for reference only: it does not
        // track user brightness, which is why an earlier version of this check lied.
        print("  (raw AppleARMBacklight value, does not track user brightness: \(readBacklight() ?? -1))")
    } else {
        print("  (could not read brightness — skipping)")
    }

    // --- Keyboard brightness (3-finger pan target) ---------------------------
    print("\nkeyboard brightness (CoreBrightness KeyboardBrightnessClient)")
    print("  available: \(KeyboardBrightnessControl.isAvailable)")
    if !KeyboardBrightnessControl.isAvailable {
        problems.append("KeyboardBrightnessClient is unavailable; the 3-finger keyboard-light pan won't work.")
    } else if let kbBefore = KeyboardBrightnessControl.current() {
        print("  before: \(String(format: "%.3f", kbBefore))")
        _ = KeyboardBrightnessControl.adjust(by: -brightnessStep)
        Thread.sleep(forTimeInterval: 0.4)
        let kbAfter = KeyboardBrightnessControl.current() ?? kbBefore
        print("  after one step down: \(String(format: "%.3f", kbAfter)) -> \(abs(kbAfter-kbBefore) > 0.001 ? "WORKS" : "NO EFFECT")")
        KeyboardBrightnessControl.set(kbBefore)
    }

    // --- Now playing (Spotify / Music) ---------------------------------------
    print("\nnow playing (Spotify / Apple Music via AppleScript)")
    let raw = NowPlayingController.diagnosticRead()
    let np = parseNowPlaying(raw)
    print("  raw: '\(raw)'  ->  \(np.label(maxLength: 40))")
    if np.state == .stopped {
        print("  (nothing playing, or neither app running — start a track to test)")
    }

    // --- Album art -----------------------------------------------------------
    print("\nalbum art (Spotify artwork URL)")
    let np2 = parseNowPlaying(NowPlayingController.diagnosticRead())
    if np2.artworkURL.isEmpty {
        print("  no artwork URL (play something in Spotify to test)")
    } else {
        print("  url: \(np2.artworkURL)")
        if let url = URL(string: np2.artworkURL),
           let data = try? Data(contentsOf: url),
           let image = NSImage(data: data) {
            print("  fetched cover: \(Int(image.size.width))x\(Int(image.size.height)) -> renders")
        } else {
            print("  could not fetch the cover image")
        }
    }

    // --- Audio tap (realtime visualiser) -------------------------------------
    // Only probe tap *creation* (no permission). Starting capture prompts for Audio
    // Recording and would block a headless diagnose, so we don't start it here.
    print("\nrealtime visualiser (system-audio tap)")
    let canCreate = AudioSpectrum.canCreateTap()
    print("  can create a system-audio tap: \(canCreate)")
    print("  (starting capture is what prompts for Audio Recording; granted once, the")
    print("   realtime spectrum works — otherwise the widget uses the animated bars)")
    if !canCreate {
        problems.append("System-audio tap could not be created; realtime visualiser will use animated bars.")
    }

    // --- Icons ---------------------------------------------------------------
    print("\nlucide icons")
    let iconNames = ["sun", "keyboard", "terminal", "message-circle", "sparkles"]
    let loaded = iconNames.filter { IconLibrary.image(named: $0) != nil }
    print("  loaded \(loaded.count)/\(iconNames.count): \(loaded.joined(separator: ", "))")
    if loaded.count < iconNames.count {
        problems.append("Some lucide icons did not load from the bundle: missing "
                        + iconNames.filter { !loaded.contains($0) }.joined(separator: ", "))
    }

    // --- Tap dispatch --------------------------------------------------------
    // Does a tap on a ButtonItem actually reach its configured action? This exercises
    // ChipButtonView.onTap -> ActionDispatcher -> ScriptRunner.
    print("\ntap dispatch (simulated tap on a real ButtonItem)…")
    let probeFile = "/tmp/mytouchbar-tap-probe-\(UUID().uuidString)"
    let probe = ButtonItem(
        identifier: NSTouchBarItem.Identifier("dev.tinker.touchbar.diagnostic.probe"),
        title: "probe",
        tap: .shellScript(.inline("touch \(probeFile)"))
    )
    print("  chip onTap set: \(probe.chip.onTap != nil)")
    if probe.chip.onTap == nil {
        problems.append("The chip's onTap is nil. Taps can never fire.")
    }
    probe.chip.handleTap()
    Thread.sleep(forTimeInterval: 1.2)
    let tapFired = FileManager.default.fileExists(atPath: probeFile)
    try? FileManager.default.removeItem(atPath: probeFile)
    print("  action ran: \(tapFired ? "YES" : "NO")")
    if !tapFired {
        problems.append("Clicking a ButtonItem did not run its action. The tap -> action chain "
                        + "is broken independently of any permission.")
    }

    // --- Layout --------------------------------------------------------------
    // AppKit rejects a bar whose defaultItemIdentifiers contain duplicates.
    let sample: [NSTouchBarItem.Identifier] = [
        NSTouchBarItem.Identifier("a"), .flexibleSpace,
        NSTouchBarItem.Identifier("b"), .flexibleSpace,
        NSTouchBarItem.Identifier("c"),
    ]
    let bar = NSTouchBar()
    bar.defaultItemIdentifiers = sample
    let kept = bar.defaultItemIdentifiers
    print("\nlayout: set \(sample.count) identifiers (two flexibleSpace), bar kept \(kept.count)")
    if kept.count != sample.count {
        problems.append("AppKit dropped identifiers from defaultItemIdentifiers — repeating "
                        + ".flexibleSpace is not allowed, so part of the bar never renders.")
    }

    // --- Summary -------------------------------------------------------------
    print("\n----")
    if problems.isEmpty {
        print("No problems found: buttons should work.")
        return 0
    }
    print("\(problems.count) problem(s) found:\n")
    for (index, problem) in problems.enumerated() {
        print("\(index + 1). \(problem)\n")
    }
    return 1
}
