import AppKit
import TouchBarCore

/// A button whose title is the stdout of a shell script, re-run every `interval` seconds while
/// the bar can be seen (suspended, it spawns nothing; resuming refreshes at once).
/// If the item also declares a `tap` action, tapping runs that; otherwise tapping
/// forces an immediate refresh.
final class ShellButtonItem: ButtonItem, WidgetLifecycle {
    private let script: ScriptSource
    private let interval: TimeInterval
    private var timer: Timer?
    private let refreshQueue = DispatchQueue(label: "dev.tinker.touchbar.shellbutton")
    /// Guards against an in-flight script writing a title (or spawning more work) after
    /// the bar has been rebuilt and this widget retired.
    private let tornDown = NSLock()
    private var isTornDown = false

    init(
        identifier: NSTouchBarItem.Identifier,
        script: ScriptSource,
        interval: TimeInterval,
        width: Double?,
        background: String?,
        tap: Action?,
        longTap: Action?,
        weight: Double?
    ) {
        self.script = script
        self.interval = max(1, interval)

        super.init(
            identifier: identifier,
            title: "…",
            width: width,
            background: background,
            tap: tap,
            longTap: longTap,
            weight: weight
        )

        if tap == nil {
            chip.onTap = { [weak self] in self?.refreshNow() }
        }

        refresh()
        startTimer()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used — this app builds its UI in code")
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        // 10%: a status line needn't tick on the exact second, and slack lets the system batch
        // the wake-up with others.
        timer.tolerance = interval * 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    @objc private func refreshNow() {
        refresh()
    }

    private var retired: Bool {
        tornDown.lock(); defer { tornDown.unlock() }
        return isTornDown
    }

    private func refresh() {
        guard !retired else { return }
        refreshQueue.async { [weak self] in
            guard let self, !self.retired else { return }
            // Time out at the refresh interval so runs can never overlap.
            let output = ScriptRunner.runShell(self.script, timeout: self.interval)
            let title = output.isEmpty ? " " : output
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.retired else { return }
                self.setTitle(title)
            }
        }
    }

    func suspend() {
        timer?.invalidate()
        timer = nil
    }

    func resume() {
        guard !retired else { return }
        refresh()
        startTimer()
    }

    /// Called when the bar is rebuilt. See WidgetLifecycle for why deinit is insufficient.
    func tearDown() {
        tornDown.lock()
        isTornDown = true
        tornDown.unlock()
        timer?.invalidate()
        timer = nil
    }

    deinit {
        timer?.invalidate()
    }
}
