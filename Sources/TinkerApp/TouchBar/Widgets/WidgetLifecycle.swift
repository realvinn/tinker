import AppKit

/// Widgets that own run-loop timers or system listeners must release them when the bar is
/// rebuilt.
///
/// `deinit` is not enough: a widget is still referenced by the previously-presented
/// `NSTouchBar` (and by AppKit's system-modal presentation stack), so it can outlive the
/// reload that replaced it. A repeating `Timer` added to `RunLoop.main` is retained by the
/// run loop until it is invalidated, and a CoreAudio property listener is retained by the
/// audio object until it is removed. Without explicit teardown, every config reload leaks
/// a timer and a listener — and the editor reloads on every keystroke.
///
/// The controller drives three calls (see `BarLifecycle` in TouchBarCore):
/// - `suspend()` when nobody can see the Touch Bar (screens or Mac asleep, session switched away,
///   screen locked, lid closed). Stop timers, listeners, subscriptions and child processes, but
///   keep state, so coming back is instant.
/// - `resume()` when the bar can be seen again. Restart what `suspend()` stopped and refresh
///   anything that went stale while paused (the time, the battery, the volume).
/// - `tearDown()` when the widget is retired: a rebuild, the toy switched off, or the bar
///   minimized. It may come while running or while suspended, and nothing follows it.
///
/// `suspend()` only follows a running widget and `resume()` only a suspended one. Both default to
/// doing nothing, which is right for widgets that only react to events (taps, app switches).
protocol WidgetLifecycle: AnyObject {
    func tearDown()
    func suspend()
    func resume()
}

extension WidgetLifecycle {
    func suspend() {}
    func resume() {}
}
