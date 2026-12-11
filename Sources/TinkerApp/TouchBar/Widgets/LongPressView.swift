import AppKit

/// A view for a still, deliberate long-press (cleaning-mode lock) plus a quick tap (e.g.
/// ClockBatteryItem: tap toggles 12h/24h, hold locks the bar). Any finger movement cancels the
/// long-press so a casual tap or a continuous wiping motion can't trigger it by accident.
///
/// Driven by an `NSPressGestureRecognizer` (`minimumPressDuration = 0`, `allowedTouchTypes = .direct`),
/// NOT by overriding `touchesBegan`: on the Touch Bar a raw `touchesBegan` override only fires for
/// the ONE view that is an NSTouchBarItem's `view`, so nested subviews never receive `.direct`
/// touch callbacks that way, while a gesture recognizer attached to the nested view does. Used for
/// standalone surfaces (e.g. the cleaning-mode overlay) that are not under `PanContainerView`,
/// the single interpreter that drives the main bar's widgets.
final class LongPressView: NSView {
    var onLongPress: (() -> Void)?
    var onTap: (() -> Void)?

    private let duration: TimeInterval
    private let tapThreshold: TimeInterval = 0.35
    private let moveTolerance: CGFloat = 6
    private var timer: Timer?
    private var startTime: CFAbsoluteTime = 0
    private var startX: CGFloat = 0
    private var moved = false

    init(duration: TimeInterval = 1.2) {
        self.duration = duration
        super.init(frame: .zero)
        let press = NSPressGestureRecognizer(target: self, action: #selector(handlePress(_:)))
        press.minimumPressDuration = 0
        press.allowedTouchTypes = .direct
        addGestureRecognizer(press)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used — built in code") }

    /// Report a content-based intrinsic width so BarContainerItem's required content-hugging
    /// actually resists stretching. Without this, a plain NSView subclass has no intrinsic size,
    /// so when this wraps a widget (ClockBatteryItem) and sits last in the layout chain it
    /// stretches to fill all the slack instead of letting the flexible widgets absorb it.
    /// Call `invalidateIntrinsicContentSize()` when the wrapped content's size changes.
    override var intrinsicContentSize: NSSize {
        let width = subviews.first?.fittingSize.width ?? NSView.noIntrinsicMetric
        return NSSize(width: width > 0 ? width : NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    @objc private func handlePress(_ recognizer: NSPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            startTime = CFAbsoluteTimeGetCurrent()
            startX = recognizer.location(in: self).x
            moved = false
            timer?.invalidate()
            let t = Timer(timeInterval: duration, repeats: false) { [weak self] _ in
                self?.timer = nil
                self?.onLongPress?()
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t

        case .changed:
            if abs(recognizer.location(in: self).x - startX) > moveTolerance {
                moved = true
                cancelTimer()
            }

        case .ended:
            let stillPending = timer != nil
            cancelTimer()
            if stillPending, !moved, CFAbsoluteTimeGetCurrent() - startTime < tapThreshold {
                onTap?()
            }

        case .cancelled, .failed:
            cancelTimer()

        default:
            break
        }
    }

    private func cancelTimer() {
        timer?.invalidate()
        timer = nil
    }
}
