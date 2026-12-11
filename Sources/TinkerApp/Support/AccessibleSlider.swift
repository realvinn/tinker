import AppKit
import SwiftUI

/// Gives a hand-drawn control the one thing SwiftUI cannot say for it: that it is a slider.
///
/// `accessibilityAdjustableAction` makes a SwiftUI element adjustable (VoiceOver offers "adjust"
/// and speaks the value), but its role stays a plain group, so VoiceOver never says "slider" and
/// Voice Control and Accessibility Inspector see no slider either. SwiftUI has no public way to set
/// the role, so this puts a transparent AppKit view over the control that is the accessibility
/// element: role `.slider`, a label, a number and a spoken description of it, a range, and
/// increment and decrement, which VoiceOver sends for the adjust gestures and which map onto the
/// control's own steps. The SwiftUI control underneath should hide itself from accessibility
/// (`.accessibilityHidden(true)`) so there is one element, not two; keyboard focus and the arrow
/// keys stay with the SwiftUI view, which this does not touch.
///
/// The view never takes the pointer: clicks and drags go to the control as before.
struct AccessibleSlider: NSViewRepresentable {
    let label: String
    /// The slider's number, in the units of `range` (the volume bars use percent).
    let value: Double
    let range: ClosedRange<Double>
    /// What VoiceOver speaks for the value ("50 percent", "Muted").
    let valueText: String
    let isEnabled: Bool
    let step: (_ up: Bool) -> Void

    func makeNSView(context: Context) -> AccessibleSliderView {
        let view = AccessibleSliderView()
        update(view)
        return view
    }

    func updateNSView(_ view: AccessibleSliderView, context: Context) { update(view) }

    private func update(_ view: AccessibleSliderView) {
        view.label = label
        view.range = range
        view.setValue(value, text: valueText)
        view.controlIsEnabled = isEnabled
        view.step = step
    }
}

/// The element behind `AccessibleSlider`. Its properties are plain stored values so the
/// accessibility answers can be read (and tested) without a window.
final class AccessibleSliderView: NSView {
    var label = ""
    private(set) var value = 0.0
    var range = 0.0...1.0
    private(set) var valueText = ""
    var controlIsEnabled = true
    var step: (_ up: Bool) -> Void = { _ in }

    /// A native slider tells VoiceOver when its value moves, so the new value is spoken right after
    /// an adjust (or after a pointer drag or the arrow keys changed it). This view is only handed
    /// the value, so it says so itself when the value or its description changes, not on the
    /// first one (nothing has been spoken yet) or on an update that changed nothing.
    func setValue(_ value: Double, text: String) {
        let changed = value != self.value || text != valueText
        self.value = value
        valueText = text
        if changed, hasValue { NSAccessibility.post(element: self, notification: .valueChanged) }
        hasValue = true
    }

    private var hasValue = false

    /// Transparent to the pointer: the control underneath is the one that is clicked and dragged.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { label }
    override func accessibilityValue() -> Any? { NSNumber(value: value) }
    override func accessibilityValueDescription() -> String? { valueText }
    override func accessibilityMinValue() -> Any? { NSNumber(value: range.lowerBound) }
    override func accessibilityMaxValue() -> Any? { NSNumber(value: range.upperBound) }
    override func isAccessibilityEnabled() -> Bool { controlIsEnabled }
    override func accessibilityOrientation() -> NSAccessibilityOrientation { .horizontal }

    override func accessibilityPerformIncrement() -> Bool {
        guard controlIsEnabled else { return false }
        step(true)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        guard controlIsEnabled else { return false }
        step(false)
        return true
    }
}
