import AppKit
import TinkerCore
import TouchBarCore

/// The bar's root view, which captures multi-finger horizontal pans by reading live touch
/// counts directly — rather than juggling three competing NSPanGestureRecognizers.
///
/// Why raw touches instead of recognizers: an NSPanGestureRecognizer with
/// `numberOfTouchesRequired = N` does not reach `.failed` promptly when fewer than N fingers
/// are down (a later finger could still arrive), so it lingers in `.possible`. A 1-finger
/// pan gated behind the 2- and 3-finger ones failing is therefore starved for the whole
/// drag — which is exactly why "the whole bar swipe stopped working". MTMR proves an
/// NSCustomTouchBarItem's view receives `.direct` touches, so we handle them here directly:
/// deterministic, no inter-recognizer arbitration, and it keeps the 1/2/3-finger mapping.
///
/// The finger count is latched to the MAX touches seen during the gesture, and no control is
/// driven until the finger has travelled a few points, so a 3-finger swipe is not
/// misclassified from whichever finger lands first.
///
/// This view is also the single interpreter of one-finger gestures: it owns one
/// `SingleFingerClassifier`, finds the `BarTouchTarget` the touch started over, and dispatches
/// that widget's tap / hold / swipe. A one-finger drag that travels far enough (and is not
/// claimed by an `.ownDrag` widget) is promoted to brightness, exactly like a multi-finger pan.
@MainActor
final class PanContainerView: NSView {
    private var config: GestureConfig
    private var steppers: [Int: PanStepper] = [1: PanStepper(), 2: PanStepper(), 3: PanStepper()]

    private var activeFingers = 0
    private var committedFingers = 0
    private var startX: CGFloat = 0
    private var committed = false
    private let commitThreshold: CGFloat = 6
    /// A ONE-finger drag must travel this much further than a multi-finger pan before it hijacks a
    /// tap into a display-brightness change. A fingertip on a small icon easily wobbles a handful
    /// of points, and at the old 6pt commit threshold that wobble swallowed the tap — the widget's
    /// `handleTap` never fired and brightness moved instead (the "right buttons sometimes don't
    /// work" report). 14pt is still an easy deliberate dim/brighten but is well clear of tap jitter.
    private let brightnessDragThreshold: CGFloat = 14

    /// The widget the current gesture started over (nil over empty bar or a non-target view), plus
    /// the classifier + flags that drive its one-finger tap/hold/swipe. See `touchesMoved` /
    /// `finish` for how these are applied.
    private weak var startedOverTarget: BarTouchTarget?
    private var classifier: SingleFingerClassifier?
    private var holdActive = false
    private var brightnessCommitted = false
    private var lastX: CGFloat = 0
    private var holdTimer: Timer?

    init(config: GestureConfig) {
        self.config = config
        super.init(frame: .zero)
        allowedTouchTypes = [.direct]
        // Use autoresizing (like the pre-session code): let the system size pan to fill the
        // full item container, rather than Auto-Layout-pinning it (which fed our fixed content
        // width back and capped the container at 814pt). autoresizingMask makes pan track the
        // container's size.
        autoresizingMask = [.width, .height]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used — built in code") }

    func update(config: GestureConfig) { self.config = config }

    /// The hold-and-slide overlay, added on first use above every widget. A frame-placed subview
    /// outside the widgets' constraint chain, so it never changes the bar's layout, and its
    /// `hitTest` is nil so `targetForTouch` sees straight through it.
    private(set) lazy var holdSlideOverlay: HoldSlideOverlayView = {
        let overlay = HoldSlideOverlayView(frame: .zero)
        addSubview(overlay)
        return overlay
    }()

    private func touchCount(_ event: NSEvent) -> Int {
        // `in: nil` counts touches across ALL views: a finger resting on a button subview
        // associates its touch with the button, so `in: self` would undercount a multi-finger
        // pan that spans widgets. allTouches() is a second source in case one under-reports.
        max(event.touches(matching: .touching, in: nil).count,
            event.allTouches().filter { $0.phase != .ended && $0.phase != .cancelled }.count)
    }

    private func averageX(_ event: NSEvent) -> CGFloat {
        let touches = event.touches(matching: .touching, in: nil)
        guard !touches.isEmpty else { return startX }
        return touches.reduce(CGFloat(0)) { $0 + $1.location(in: self).x } / CGFloat(touches.count)
    }

    /// The nearest widget under the touch that conforms to `BarTouchTarget` (so we can drive its
    /// one-finger tap/hold/swipe), or nil over empty bar. Hit-tests the touch point (in our
    /// coordinates) and walks up from the deepest view; `hitTest` takes a point in the RECEIVER's
    /// superview coordinates, so we convert first.
    private func targetForTouch(_ event: NSEvent) -> BarTouchTarget? {
        guard let touch = event.touches(matching: .touching, in: self).first else { return nil }
        let pointInSuperview = convert(touch.location(in: self), to: superview)
        var view = hitTest(pointInSuperview)
        while let v = view {
            if let target = v as? BarTouchTarget { return target }
            view = v.superview
        }
        return nil
    }

    override func touchesBegan(with event: NSEvent) {
        // Capture the widget the gesture STARTED over only on the first finger-down. A later finger
        // (e.g. a second one landing to change volume over the song) must NOT overwrite it, or a
        // committed pan would cancel the wrong/absent target — leaving the original widget's hold
        // live (a spurious song seek, or a tab switch firing alongside the volume change).
        let starting = activeFingers == 0
        activeFingers = max(activeFingers, touchCount(event))
        if !committed {
            startX = averageX(event)   // keep the travel baseline on the settled touch centroid
            if starting {
                let target = targetForTouch(event)
                startedOverTarget = target
                holdActive = false
                brightnessCommitted = false
                lastX = startX
                let threshold = target?.holdThreshold ?? 0.35
                var c = SingleFingerClassifier(holdThreshold: threshold)
                c.begin(x: startX, time: event.timestamp)
                classifier = c
                armHoldTimer(threshold: threshold)
            }
        }
        GestureLog.log("began touching=\(event.touches(matching: .touching, in: nil).count) all=\(event.allTouches().count) active=\(activeFingers) intent=\(String(describing: startedOverTarget?.singleFingerIntent))")
    }

    /// Arm a one-shot timer so a stationary finger held past `holdThreshold` engages the widget's
    /// hold even without any further `touchesMoved` events (a perfectly still hold produces none).
    private func armHoldTimer(threshold: TimeInterval) {
        holdTimer?.invalidate()
        let t = Timer(timeInterval: threshold, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.holdTimerFired() }
        }
        RunLoop.main.add(t, forMode: .common)
        holdTimer = t
    }

    private func holdTimerFired() {
        guard !committed, !brightnessCommitted, !holdActive, classifier != nil else { return }
        // There is no NSEvent here, so we can't use `event.timestamp`. `SingleFingerClassifier`
        // keys the hold off `time - startTime` using whatever clock `begin` was seeded with —
        // `event.timestamp` (seconds since boot). `ProcessInfo.systemUptime` shares that same
        // boot-time origin on macOS, so passing it keeps the elapsed-time comparison valid.
        if classifier!.update(x: lastX, time: ProcessInfo.processInfo.systemUptime) == .holdBegan {
            holdActive = true
            startedOverTarget?.handleHoldBegan()
        }
    }

    override func touchesMoved(with event: NSEvent) {
        activeFingers = max(activeFingers, touchCount(event))
        let fingers = min(max(activeFingers, 1), 3)
        let x = averageX(event)
        lastX = x

        GestureLog.log("moved touching=\(event.touches(matching: .touching, in: nil).count) all=\(event.allTouches().count) fingers=\(fingers) committed=\(committed) hold=\(holdActive)")

        // Once fingers begin LIFTING — the live count drops below what we committed to — the
        // centroid (`averageX`) snaps toward whichever finger is still down: lift the left first
        // and it jumps right (volume shoots up), lift the right first and it jumps left (drops).
        // Freeze for the rest of the gesture so a two-/three-finger release can't emit a spurious
        // burst of steps. (A later finger LANDING, count going up, is the 2→3 upgrade below — not
        // this guard, which only trips when the count falls.)
        if committed, touchCount(event) < committedFingers { return }

        // A single-finger drag over a widget is interpreted by the classifier: it may become the
        // widget's hold-drag, or (for brightness/holdGated intents) promote to brightness once it
        // travels far enough. Two- and three-finger pans (volume / keyboard brightness) are NEVER
        // suppressed — no widget claims multi-finger touches — so they commit anywhere on the bar.
        if fingers <= 1 {
            // Once a multi-finger pan is running this is skipped (committed==true, committedFingers>=2).
            if !brightnessCommitted, classifier != nil {
                let intent = startedOverTarget?.singleFingerIntent ?? .brightness
                let ev = classifier!.update(x: x, time: event.timestamp)
                switch ev {
                case .holdBegan:
                    holdActive = true
                    startedOverTarget?.handleHoldBegan()
                    return
                case .none:
                    if holdActive {
                        startedOverTarget?.handleHoldChanged(x: x, width: max(1, bounds.width))
                        return
                    }
                    // No hold yet. `.ownDrag` never brightens (it waits for its own hold/release);
                    // `.brightness` / `.holdGated` promote to brightness once travel is enough.
                    if intent == .ownDrag { return }
                    if abs(x - startX) >= brightnessDragThreshold {
                        brightnessCommitted = true
                        cancelHoldTimer()
                        // fall through into the shared commit/step path below (1 finger → brightness)
                    } else {
                        return
                    }
                case .tap, .swipe:
                    return   // only produced by end()
                }
            } else if holdActive {
                startedOverTarget?.handleHoldChanged(x: x, width: max(1, bounds.width))
                return
            }
        }

        if !committed {
            guard abs(x - startX) >= commitThreshold else { return }   // let all fingers settle
            commit(to: fingers, at: x)
        } else if fingers > committedFingers {
            // A finger the strip missed at first has now registered — upgrade the control
            // (e.g. 2 → 3) so a late-landing third finger still reaches keyboard brightness.
            commit(to: fingers, at: x)
        }

        let target = config.target(forFingers: committedFingers)
        guard target != .none, let steps = steppers[committedFingers]?.update(to: x), steps != 0 else { return }
        apply(target, steps: steps)
    }

    private func commit(to fingers: Int, at x: CGFloat) {
        committed = true
        committedFingers = fingers
        steppers[fingers]?.begin(at: x)   // reset the anchor so the upgrade doesn't jump
        if fingers >= 2 {
            // A multi-finger pan stole a touch that started over a single-finger widget: tell it to
            // stand down so the finger lift doesn't also fire its tap / hold.
            cancelHoldTimer()
            if holdActive { startedOverTarget?.handleHoldCancelled() }
            classifier = nil
            holdActive = false
        }
        GestureLog.log("commit fingers=\(fingers) target=\(config.target(forFingers: fingers))")
    }

    override func touchesEnded(with event: NSEvent) { finishIfAllUp(event) }
    override func touchesCancelled(with event: NSEvent) { finishIfAllUp(event) }

    /// AppKit delivers touchesEnded on a PARTIAL lift while other fingers stay down. Only tear the
    /// gesture down when the LAST finger is up — otherwise a still-down finger would lose the
    /// committed target and get reclassified mid-drag (e.g. suddenly driving brightness over the
    /// song after its partner finger lifts).
    private func finishIfAllUp(_ event: NSEvent) {
        if touchCount(event) == 0 { finish() }
    }

    private func finish() {
        if committed {
            steppers[committedFingers]?.end()
        } else if !brightnessCommitted, classifier != nil {
            // A one-finger gesture that never became brightness or a multi-finger pan: resolve it.
            if holdActive {
                startedOverTarget?.handleHoldEnded()
            } else {
                // No event here either; use `systemUptime` — same boot-time origin as the
                // `event.timestamp` clock the classifier was seeded with. See `holdTimerFired`.
                switch classifier!.end(x: lastX, time: ProcessInfo.processInfo.systemUptime) {
                case .holdBegan:
                    // A still hold that reached its threshold and released immediately (e.g. clock lock).
                    startedOverTarget?.handleHoldBegan()
                    startedOverTarget?.handleHoldEnded()
                case .tap:
                    startedOverTarget?.handleTap()
                case .swipe(let forward):
                    if startedOverTarget?.singleFingerIntent == .ownDrag {
                        startedOverTarget?.handleSwipe(forward: forward)
                    }
                case .none:
                    break
                }
            }
        }
        cancelHoldTimer()
        GestureLog.log("ended maxFingers=\(activeFingers) committed=\(committedFingers)")
        activeFingers = 0
        committedFingers = 0
        committed = false
        brightnessCommitted = false
        holdActive = false
        classifier = nil
        startedOverTarget = nil
    }

    private func cancelHoldTimer() {
        holdTimer?.invalidate()
        holdTimer = nil
    }

    private func apply(_ target: GestureTarget, steps: Int) {
        let delta = Float(steps) * brightnessStep
        switch target {
        case .brightness:
            // Named first: the pointer can be on another display by the time the step is done.
            let target = BrightnessControl.targetDescription
            let before = BrightnessControl.current() ?? -1
            let ok = BrightnessControl.adjust(by: delta)
            GestureLog.log("apply brightness steps=\(steps) target=\(target) \(before)->\(BrightnessControl.current() ?? -1) ok=\(ok)")
        case .keyboardBrightness:
            let before = KeyboardBrightnessControl.current() ?? -1
            let ok = KeyboardBrightnessControl.adjust(by: delta)
            GestureLog.log("apply keyboard steps=\(steps) \(before)->\(KeyboardBrightnessControl.current() ?? -1) ok=\(ok)")
        case .volume:
            // Every HAL call here is a synchronous round trip to coreaudiod, so the whole step runs
            // on the default-output queue (never main: a slow or restarting coreaudiod, or a
            // Bluetooth output mid-reconnect, would freeze the bar and every hotkey). The queue is
            // serial and each step reads the live level, so steps stay ordered with no mailbox;
            // the HUD follows one hop later.
            DefaultOutputFollower.queue.async {
                let device = MuteControl.defaultOutputDevice()
                let name = caDeviceName(device) ?? "Output"
                guard VolumeSliderItem.hasVolumeControl(device) else {
                    GestureLog.log("apply volume steps=\(steps): \(name) has no volume control")
                    Self.showVolumeHUD(level: nil, muted: false, name: name)
                    return
                }
                // A read that fails must not count as silence: the step would then SET the volume to
                // one step above nothing. Leave the device alone, as the hold-and-slide does.
                guard let current = VolumeSliderItem.readVolume(of: device) else {
                    GestureLog.log("apply volume steps=\(steps): could not read \(name)'s volume, left alone")
                    return
                }
                // Raising the volume while muted unmutes it, at its own level — the hardware key's rule.
                var muted = MuteControl.isMuted(device)
                if delta > 0, muted {
                    MuteControl.setMuted(false, on: device)
                    muted = false
                }
                let v = min(1, max(0, current + delta))
                VolumeSliderItem.setVolume(v, on: device)
                GestureLog.log("apply volume steps=\(steps) -> \(v) muted=\(muted)")
                Self.showVolumeHUD(level: v, muted: muted, name: name)
            }
        case .none:
            break
        }
    }

    /// Back on main for the glass HUD, from the HAL queue (values only cross).
    private nonisolated static func showVolumeHUD(level: Float?, muted: Bool, name: String) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let hud = TouchBarHUD.volume(level: level, muted: muted, deviceName: name)
                GlassHUD.shared.show(symbol: hud.symbol, title: hud.title, subtitle: hud.subtitle, level: hud.level)
            }
        }
    }
}
