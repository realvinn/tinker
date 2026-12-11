import AppKit
import IOKit.ps
import TouchBarCore

/// Battery percentage and charging state, updated when IOKit reports a power-source change
/// rather than polled.
final class BatteryItem: ButtonItem, WidgetLifecycle {
    private var watcher: PowerSourceWatcher?
    private var shown: BatteryStatus?

    init(
        identifier: NSTouchBarItem.Identifier,
        width: Double?,
        background: String?,
        tap: Action?,
        longTap: Action?
    ) {
        let status = BatteryItem.readStatus()
        super.init(
            identifier: identifier,
            title: batteryTitle(status),
            width: width,
            background: background,
            tap: tap,
            longTap: longTap
        )
        show(status)
        watcher = PowerSourceWatcher { [weak self] in self?.refresh() }
        watcher?.start()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used — this app builds its UI in code")
    }

    private func refresh() {
        let status = BatteryItem.readStatus()
        guard status != shown else { return }   // time-remaining updates change nothing we show
        show(status)
    }

    /// Shows the battery percentage as text, with a level-aware lucide icon leading it.
    private func show(_ status: BatteryStatus?) {
        shown = status
        setTitle(batteryTitle(status))
        setIcon(IconLibrary.image(named: batteryIconName(status)))
    }

    /// Reads the internal battery via public IOKit power-source APIs.
    /// Returns nil if there is no battery, or its capacity cannot be read.
    static func readStatus() -> BatteryStatus? {
        guard
            let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }

        for source in sources {
            guard
                let description = IOPSGetPowerSourceDescription(snapshot, source)?
                    .takeUnretainedValue() as? [String: Any],
                let current = description[kIOPSCurrentCapacityKey] as? Int,
                let maximum = description[kIOPSMaxCapacityKey] as? Int,
                maximum > 0
            else { continue }

            let isCharging = description[kIOPSIsChargingKey] as? Bool ?? false
            let percent = Int((Double(current) / Double(maximum) * 100).rounded())
            return BatteryStatus(percent: percent, isCharging: isCharging)
        }
        return nil
    }

    func suspend() { watcher?.stop() }

    /// The battery moved on while we weren't listening: read it now, then listen again.
    func resume() {
        refresh()
        watcher?.start()
    }

    /// Called when the bar is rebuilt. See WidgetLifecycle for why deinit is insufficient.
    func tearDown() {
        watcher?.stop()
        watcher = nil
    }
}

/// Calls `onChange` on the main run loop whenever IOKit reports a power-source change: the
/// percentage or time-remaining estimate moving, charging starting or stopping, AC plugged in or
/// out. Replaces a 30 s poll; on AC with the battery held (not charging) it stays silent
/// (measured: 0 callbacks in 5 minutes on macOS 27.0).
///
/// Main-thread only: `start`, `stop` and the callback all run there, so the unretained context
/// pointer can never outlive the watcher (`stop()` runs before it is freed, and a removed source
/// fires no more callbacks).
final class PowerSourceWatcher {
    private let onChange: () -> Void
    private var source: CFRunLoopSource?

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    func start() {
        guard source == nil else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            Unmanaged<PowerSourceWatcher>.fromOpaque(context).takeUnretainedValue().onChange()
        }, context)?.takeRetainedValue() else { return }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        self.source = source
    }

    func stop() {
        guard let source else { return }
        CFRunLoopSourceInvalidate(source)
        self.source = nil
    }

    deinit { stop() }
}
