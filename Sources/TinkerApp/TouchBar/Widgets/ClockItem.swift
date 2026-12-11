import AppKit
import TouchBarCore

/// A clock that re-renders when its text can change: once a minute, on the minute (every second
/// only when the format shows seconds).
final class ClockItem: ButtonItem, WidgetLifecycle {
    private let format: String
    private var ticker: ClockTicker?
    private var shown: String

    init(
        identifier: NSTouchBarItem.Identifier,
        format: String,
        width: Double?,
        background: String?,
        tap: Action?,
        longTap: Action?
    ) {
        self.format = format
        let title = clockTitle(date: Date(), format: format)
        self.shown = title
        super.init(
            identifier: identifier,
            title: title,
            width: width,
            background: background,
            tap: tap,
            longTap: longTap
        )
        ticker = ClockTicker(format: format) { [weak self] in self?.refresh() }
        ticker?.start()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used — this app builds its UI in code")
    }

    private func refresh() {
        let title = clockTitle(date: Date(), format: format)
        guard title != shown else { return }
        shown = title
        setTitle(title)
    }

    func suspend() { ticker?.stop() }

    func resume() {
        refresh()
        ticker?.start()
    }

    /// Called when the bar is rebuilt. See WidgetLifecycle for why deinit is insufficient.
    func tearDown() {
        ticker?.stop()
        ticker = nil
    }
}

/// Calls `onTick` on the main thread whenever a clock's text can change: on each minute boundary
/// (each second, for formats that show seconds), and at once when the system clock or time zone
/// changes. It keeps one one-shot timer, re-armed from the wall clock after every fire, so it
/// never drifts, and a fire delayed by sleep lands and then re-aligns.
final class ClockTicker {
    private let interval: TimeInterval
    private let onTick: () -> Void
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []

    init(format: String, onTick: @escaping () -> Void) {
        self.interval = ClockSchedule.updateInterval(format: format)
        self.onTick = onTick
    }

    var isRunning: Bool { timer != nil }

    func start() {
        guard timer == nil else { return }
        let center = NotificationCenter.default
        for name in [NSNotification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.clockChanged() }
            })
        }
        arm()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
    }

    private func arm() {
        timer?.invalidate()
        let fire = ClockSchedule.nextTick(after: Date(), interval: interval)
        let timer = Timer(fire: fire, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.fired() }
        }
        // Tight for a clock: a whole-minute timer may land up to half a second late (the digits
        // flip that much after the menu bar's), a seconds timer a tenth.
        timer.tolerance = interval >= 60 ? 0.5 : 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func fired() {
        timer = nil
        onTick()
        arm()
    }

    private func clockChanged() {
        guard timer != nil else { return }
        onTick()
        arm()
    }

    deinit {
        timer?.invalidate()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }
}
