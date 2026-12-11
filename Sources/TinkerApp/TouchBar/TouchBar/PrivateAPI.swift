import AppKit
import CPrivateTouchBar

extension NSTouchBarItem.Identifier {
    /// Our icon in the system Control Strip; tapping it re-presents the bar. On macOS 27 it only
    /// shows beside a bar at placement 0, so never beside ours (see
    /// `TouchBarController.installControlStripIcon`).
    static let controlStripItem = NSTouchBarItem.Identifier("dev.tinker.touchbar.controlStrip")
}

/// Thin, single-purpose wrappers over the private Touch Bar SPI.
///
/// These selectors are undocumented. Apple renamed them once already
/// (`presentSystemModalFunctionBar` -> `presentSystemModalTouchBar`, 10.13 -> 10.14).
/// Only the modern spelling exists on macOS 26, so that is all we declare.
/// Every private call in the app funnels through here, so there is exactly one
/// place to fix if Apple renames a selector again.
enum SystemModal {
    /// Placement 1 = full width: our bar replaces the Control Strip entirely.
    /// Placement 0 = coexist with the Control Strip.
    private static let fullWidthPlacement: Int64 = 1
    private static let besideControlStripPlacement: Int64 = 0

    static func present(_ bar: NSTouchBar, replacingControlStrip: Bool = true) {
        NSTouchBar.presentSystemModalTouchBar(
            bar,
            placement: replacingControlStrip ? fullWidthPlacement : besideControlStripPlacement,
            systemTrayItemIdentifier: .controlStripItem
        )
    }

    /// Collapses the bar and gives the Touch Bar back to the system. Only for the toy being
    /// switched off: Tinker has no "minimize" of its own (see `TouchBarController`).
    static func minimize(_ bar: NSTouchBar) {
        NSTouchBar.minimizeSystemModalTouchBar(bar)
    }

    /// The four private AppKit selectors, with the label the self-check prints. One list for both
    /// the availability test and `--selfcheck`, so they cannot drift apart. `#selector` resolves
    /// through the category declarations in CPrivateTouchBar.h.
    static let appKitSelectors: [(owner: AnyClass, selector: Selector, label: String)] = [
        (NSTouchBarItem.self, #selector(NSTouchBarItem.addSystemTrayItem(_:)),
         "NSTouchBarItem +addSystemTrayItem:"),
        (NSTouchBarItem.self, #selector(NSTouchBarItem.removeSystemTrayItem(_:)),
         "NSTouchBarItem +removeSystemTrayItem:"),
        (NSTouchBar.self, #selector(NSTouchBar.presentSystemModalTouchBar(_:placement:systemTrayItemIdentifier:)),
         "NSTouchBar +presentSystemModalTouchBar:placement:systemTrayItemIdentifier:"),
        (NSTouchBar.self, #selector(NSTouchBar.minimizeSystemModalTouchBar(_:)),
         "NSTouchBar +minimizeSystemModalTouchBar:"),
    ]

    /// Every private call here exists on this macOS: the four AppKit selectors and the two
    /// DFRFoundation functions (weakly linked, so a missing one is nil rather than a launch
    /// failure). Without them the Touch Bar toy stays off, and the rest of Tinker runs.
    static var isAvailable: Bool {
        MyDFRFunctionsAvailable()
            && appKitSelectors.allSatisfy { $0.owner.responds(to: $0.selector) }
    }

    /// Hides the "(x)" close box that a system-modal bar otherwise draws at its left edge.
    static func setCloseBoxVisible(_ visible: Bool) {
        guard MyDFRFunctionsAvailable() else { return }
        DFRSystemModalShowsCloseBoxWhenFrontMost(visible)
    }

    /// Shows or hides *our* icon within the system Control Strip.
    static func setControlStripPresence(_ present: Bool) {
        guard MyDFRFunctionsAvailable() else { return }
        DFRElementSetControlStripPresenceForIdentifier(.controlStripItem, present)
    }

    static func addTrayItem(_ item: NSTouchBarItem) {
        NSTouchBarItem.addSystemTrayItem(item)
    }
}

/// Verifies every private symbol we depend on still exists, without presenting anything.
/// Run via `MyTouchBar --selfcheck` (or `make selfcheck`) after a macOS update.
func runSelfCheck() -> Int32 {
    var allPassed = true

    func check(_ condition: Bool, _ label: String) {
        print("\(condition ? "ok  " : "FAIL") - \(label)")
        if !condition { allPassed = false }
    }

    // Weakly linked: a DFRFoundation without these functions no longer stops the launch.
    check(MyDFRFunctionsAvailable(), "DFRFoundation functions resolve")
    SystemModal.setCloseBoxVisible(false)

    for entry in SystemModal.appKitSelectors {
        check(entry.owner.responds(to: entry.selector), entry.label)
    }
    check(MediaKeyPoster.canPost(), "IOHIDSystem connection opens")
    check(MyTouchBarHasBrightnessAPI(), "DisplayServices brightness symbols resolve")
    check(MyKeyboardBrightness.isAvailable(), "CoreBrightness keyboard client resolves")
    // Eject Helper's pid-reuse guard: a gone pid must read as no start time, not as 0.
    let gonePID = (90_000..<99_999).first { Darwin.kill($0, 0) != 0 && errno == ESRCH }
    check(ProcessKiller.processStartTime(getpid()) != nil
              && gonePID.map { ProcessKiller.processStartTime($0) == nil } ?? true,
          "process start time: this process has one, a gone pid has none")

    print(allPassed ? "\nselfcheck passed" : "\nselfcheck FAILED")
    return allPassed ? 0 : 1
}
