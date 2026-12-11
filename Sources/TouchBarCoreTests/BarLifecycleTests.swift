import TouchBarCore

/// The Touch Bar lifecycle: off or minimized means no widgets at all, out of sight means paused
/// widgets, and a config always rebuilds the bar only when someone can see it.
func runBarLifecycleTests() {
    suite("BarLifecycle")

    // A live bar: enabled, a config arrived, visible.
    func liveBar() -> BarLifecycle {
        var bar = BarLifecycle()
        _ = bar.setEnabled(true)
        _ = bar.configChanged()
        return bar
    }

    var bar = BarLifecycle()
    expect(bar.phase == .dormant, "starts dormant (toy off)")
    expect(bar.setEnabled(true).isEmpty, "enabling before any config builds nothing")
    expect(bar.phase == .live, "enabled + visible + not minimized is live")
    expect(bar.configChanged() == [.build, .present], "first config while live builds and presents")
    expect(bar.widgets == .running, "widgets run after the build")
    expect(bar.configChanged() == [.tearDown, .build, .present],
           "a new config while live retires the old widgets, then rebuilds")

    // The toy's own order: config handed over while still off, then enabled — one build.
    bar = BarLifecycle()
    expect(bar.configChanged().isEmpty, "a config while the toy is off is only kept")
    expect(bar.setEnabled(true) == [.build, .present], "enabling then builds it, once")

    // Toy off: everything is torn down, and the bar goes back to the system.
    bar = liveBar()
    expect(bar.setEnabled(false) == [.tearDown, .minimize], "disabling tears down and minimizes")
    expect(bar.widgets == .none, "no widgets exist while the toy is off")
    expect(bar.hasConfig, "the last config is kept")
    expect(bar.setEnabled(true) == [.build, .present], "re-enabling rebuilds from the kept config")

    // Minimize: same teardown; the Control Strip icon brings it back.
    bar = liveBar()
    expect(bar.setMinimized(true) == [.tearDown, .minimize], "minimizing tears the widgets down")
    expect(bar.phase == .dormant, "minimized is dormant")
    expect(bar.requestPresent() == [.build, .present], "the tray icon rebuilds and presents")
    expect(bar.requestPresent() == [.present], "asking again while live only re-presents")
    _ = bar.setMinimized(true)
    expect(bar.setEnabled(true).isEmpty, "enabling an already-enabled toy changes nothing")

    // Enabling clears a minimize: turning the toy on shows the bar.
    bar = liveBar()
    _ = bar.setMinimized(true)
    _ = bar.setEnabled(false)
    expect(bar.setEnabled(true) == [.build, .present], "re-enabling after a minimize shows the bar")

    // Out of sight: paused in place, resumed on return.
    bar = liveBar()
    expect(bar.setVisible(false) == [.suspend], "losing sight of the bar suspends the widgets")
    expect(bar.phase == .suspended && bar.widgets == .suspended, "suspended phase, suspended widgets")
    expect(bar.setVisible(false).isEmpty, "a repeated presence value does nothing")
    expect(bar.setVisible(true) == [.resume, .present], "coming back resumes and re-presents")
    expect(bar.widgets == .running, "widgets run again")

    // A config arriving while out of sight builds nothing until the bar is seen.
    bar = liveBar()
    _ = bar.setVisible(false)
    expect(bar.configChanged() == [.tearDown], "config while suspended retires the stale widgets only")
    expect(bar.widgets == .none, "nothing is built while nobody can see the bar")
    expect(bar.setVisible(true) == [.build, .present], "the build happens on return")

    // Toy off while suspended: suspended widgets are torn down too.
    bar = liveBar()
    _ = bar.setVisible(false)
    expect(bar.setEnabled(false) == [.tearDown, .minimize], "disabling while suspended tears down")

    // Presence changes while dormant do nothing: there is nothing to pause.
    bar = liveBar()
    _ = bar.setEnabled(false)
    expect(bar.setVisible(false).isEmpty && bar.setVisible(true).isEmpty,
           "presence changes while dormant are ignored")

    // Enabled while out of sight: nothing is built until someone can see it.
    bar = BarLifecycle()
    _ = bar.setVisible(false)
    _ = bar.setEnabled(true)
    expect(bar.configChanged().isEmpty, "a config while enabled-but-unseen builds nothing")
    expect(bar.setVisible(true) == [.build, .present], "the first sight builds")

    // The tray icon is inert while the toy is off.
    bar = liveBar()
    _ = bar.setEnabled(false)
    expect(bar.requestPresent().isEmpty, "requestPresent does nothing while the toy is off")
    expect(bar.phase == .dormant, "and the bar stays dormant")
}

/// The controller running the lifecycle's steps against a model of its widgets, under thousands of
/// random input sequences. Each widget holds one resource (a timer, a listener, a now-playing
/// subscription) while it runs and none while suspended or after its teardown. Every sequence must
/// keep the `WidgetLifecycle` contract (suspend only a running widget, resume only a suspended
/// one, nothing after teardown) and leave zero resources whenever the bar isn't live, which is the
/// M3 (off or minimized) and M4 (out of sight) target.
func runBarLifecycleResourceTests() {
    suite("BarLifecycle resources (random input sequences)")

    final class Widget {
        enum State { case running, suspended, retired }
        var state = State.running
    }

    /// The controller's side: the widgets on the bar, every widget it ever built, and the size of
    /// the last config (how many widgets a build makes).
    final class Controller {
        var onBar: [Widget] = []
        var built: [Widget] = []
        var configSize = 0
        var violations: [String] = []

        /// Resources held right now, by every widget ever built (a retired one must hold none).
        var resources: Int { built.filter { $0.state == .running }.count }

        func run(_ steps: [BarLifecycle.Step], _ bar: BarLifecycle, input: String) {
            for step in steps {
                switch step {
                case .build:
                    if !onBar.isEmpty { violations.append("\(input): build over existing widgets") }
                    onBar = (0..<configSize).map { _ in Widget() }
                    built += onBar
                case .tearDown:
                    for widget in onBar where widget.state == .retired {
                        violations.append("\(input): tearDown of a retired widget")
                    }
                    onBar.forEach { $0.state = .retired }
                    onBar = []
                case .suspend:
                    for widget in onBar {
                        if widget.state != .running { violations.append("\(input): suspend of a \(widget.state) widget") }
                        widget.state = .suspended
                    }
                case .resume:
                    for widget in onBar {
                        if widget.state != .suspended { violations.append("\(input): resume of a \(widget.state) widget") }
                        widget.state = .running
                    }
                case .present:
                    if !bar.isLive { violations.append("\(input): present while \(bar.phase)") }
                case .minimize:
                    if bar.phase != .dormant { violations.append("\(input): minimize while \(bar.phase)") }
                }
            }
            check(bar, input: input)
        }

        func check(_ bar: BarLifecycle, input: String) {
            let expected = bar.isLive ? onBar.count : 0
            if resources != expected {
                violations.append("\(input): \(resources) resources held while \(bar.phase), expected \(expected)")
            }
            if bar.phase == .dormant, !onBar.isEmpty {
                violations.append("\(input): \(onBar.count) widgets exist while dormant")
            }
            if bar.isLive, bar.hasConfig, bar.widgets != .running {
                violations.append("\(input): live with a config but widgets \(bar.widgets)")
            }
        }
    }

    // SplitMix64: a fixed seed gives the same sequences on every run.
    var seed: UInt64 = 0x5EED_7B0A_2026_0922
    func next(_ bound: Int) -> Int {
        seed &+= 0x9E37_79B9_7F4A_7C15
        var z = seed
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Int((z ^ (z >> 31)) % UInt64(bound))
    }

    var violations: [String] = []
    var liveInputs = 0, suspendedInputs = 0, dormantInputs = 0
    var heldAfterOff = 0
    for _ in 0..<500 {
        var bar = BarLifecycle()
        let controller = Controller()
        for _ in 0..<40 {
            let flag = next(2) == 1
            switch next(5) {
            case 0: controller.run(bar.setEnabled(flag), bar, input: "setEnabled(\(flag))")
            case 1: controller.run(bar.setMinimized(flag), bar, input: "setMinimized(\(flag))")
            case 2: controller.run(bar.setVisible(flag), bar, input: "setVisible(\(flag))")
            case 3: controller.run(bar.requestPresent(), bar, input: "requestPresent()")
            default:
                controller.configSize = next(4)
                controller.run(bar.configChanged(), bar, input: "configChanged(\(controller.configSize) items)")
            }
            switch bar.phase {
            case .live: liveInputs += 1
            case .suspended: suspendedInputs += 1
            case .dormant: dormantInputs += 1
            }
        }
        // Switching the toy off, from wherever the sequence left it, releases everything.
        controller.run(bar.setEnabled(false), bar, input: "final setEnabled(false)")
        heldAfterOff += controller.resources + controller.onBar.count
        violations += controller.violations
    }

    expect(liveInputs > 0 && suspendedInputs > 0 && dormantInputs > 0,
           "the sequences reach every phase",
           "live \(liveInputs), suspended \(suspendedInputs), dormant \(dormantInputs)")
    expect(violations.isEmpty, "20,000 random inputs keep the widget contract and hold nothing unless live",
           violations.prefix(3).joined(separator: "; "))
    expect(heldAfterOff == 0, "toy off leaves no widgets and no resources", "\(heldAfterOff) left")
}
