import Foundation

/// The Touch Bar's lifecycle rules, kept free of AppKit so they can be tested.
///
/// Three inputs decide what the bar's widgets should be doing:
/// - `enabled`: the Touch Bar toy is on.
/// - `minimized`: the bar is collapsed to its Control Strip icon.
/// - `visible`: someone could see the Touch Bar (screens and Mac awake, our session on the
///   console, unlocked, lid open).
///
/// Off or minimized, the bar is `.dormant`: no widgets exist and only the last config is kept, so
/// nothing runs however long it stays that way. On but out of sight, it is `.suspended`: the
/// widgets stay built but paused, so coming back is instant and keeps their state. Otherwise it
/// is `.live`. Every input change returns the steps the controller must run, in order.
public struct BarLifecycle: Equatable {
    public enum Phase: Equatable {
        case dormant
        case suspended
        case live
    }

    /// What the built widgets are doing. `.none` means none exist.
    public enum Widgets: Equatable {
        case none
        case running
        case suspended
    }

    public enum Step: Equatable {
        /// Make widgets from the last config and put them on the bar.
        case build
        /// Retire every widget (timers, listeners, subscriptions) and empty the bar.
        case tearDown
        /// Pause the widgets in place.
        case suspend
        /// Restart paused widgets and refresh anything that went stale.
        case resume
        /// Show the bar.
        case present
        /// Collapse the bar to its Control Strip icon.
        case minimize
    }

    public private(set) var enabled = false
    public private(set) var minimized = false
    public private(set) var visible = true
    /// A config has arrived at least once, so there is something to build.
    public private(set) var hasConfig = false
    public private(set) var widgets: Widgets = .none

    public init() {}

    public var phase: Phase {
        guard enabled, !minimized else { return .dormant }
        return visible ? .live : .suspended
    }

    public var isLive: Bool { phase == .live }

    /// Turning the toy on also clears `minimized`: enabling it shows the bar.
    public mutating func setEnabled(_ enabled: Bool) -> [Step] {
        guard enabled != self.enabled else { return [] }
        return change {
            $0.enabled = enabled
            if enabled { $0.minimized = false }
        }
    }

    public mutating func setMinimized(_ minimized: Bool) -> [Step] {
        change { $0.minimized = minimized }
    }

    public mutating func setVisible(_ visible: Bool) -> [Step] {
        change { $0.visible = visible }
    }

    /// Someone asked to see the bar (its Control Strip icon). Un-minimizes it, or re-presents it
    /// when it is already live. Ignored while the toy is off.
    public mutating func requestPresent() -> [Step] {
        guard enabled else { return [] }
        if isLive { return [.present] }
        return setMinimized(false)
    }

    /// A new config arrived. Live, the bar is rebuilt and shown at once. Otherwise the current
    /// widgets are retired (they no longer match the config) and the build waits for the bar to
    /// go live, so a config saved while nobody can see the bar starts nothing.
    public mutating func configChanged() -> [Step] {
        hasConfig = true
        var steps: [Step] = []
        if widgets != .none {
            steps.append(.tearDown)
            widgets = .none
        }
        if isLive {
            steps += [.build, .present]
            widgets = .running
        }
        return steps
    }

    private mutating func change(_ mutate: (inout BarLifecycle) -> Void) -> [Step] {
        let before = phase
        mutate(&self)
        return transition(from: before, to: phase)
    }

    private mutating func transition(from old: Phase, to new: Phase) -> [Step] {
        guard old != new else { return [] }
        switch new {
        case .dormant:
            var steps: [Step] = []
            if widgets != .none {
                steps.append(.tearDown)
                widgets = .none
            }
            steps.append(.minimize)
            return steps
        case .suspended:
            guard widgets == .running else { return [] }
            widgets = .suspended
            return [.suspend]
        case .live:
            guard hasConfig else { return [] }
            var steps: [Step] = []
            switch widgets {
            case .none: steps.append(.build)
            case .suspended: steps.append(.resume)
            case .running: break
            }
            widgets = .running
            steps.append(.present)
            return steps
        }
    }
}
