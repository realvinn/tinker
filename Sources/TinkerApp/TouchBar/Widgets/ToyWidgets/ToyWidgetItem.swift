import AppKit
import TinkerCore
import TouchBarCore

/// The base of the Touch Bar widgets that show a toy's state (output device, microphone mute,
/// Keep Awake, front-app volume, system stats, agent usage, dictation).
///
/// What every one of them promises, kept in one place so the seven cannot drift apart:
///  - While its toy is off the widget is dimmed (`ToyWidgetHint.alpha`), and a tap shows a HUD that
///    says how to switch the toy on rather than doing nothing.
///  - Switching the toy on makes it work at once, with no bar rebuild: the widget watches
///    `ToyManager` for its toy and binds (or unbinds) whatever it needs when that changes.
///  - It never holds a toy. A toy is looked up by id at the moment of use (`liveToy`), and only
///    ids, closures that capture the widget weakly and `CancelHandle`s are kept, so a switched-off
///    toy is free to be released (`ToyManager.onLeak` stays silent).
///  - It runs only while the bar can be seen. `resume()` starts it, `suspend()` and `tearDown()`
///    drop every observer, subscription and timer (`didStop`), and `resume()` brings them back.
///  - Nothing blocking runs in `init`: the first redraw is one main-loop turn later, and what a
///    subclass reads comes from state the toy already holds.
///
/// Subclasses override `bind` (take their subscriptions; only while running with the toy on),
/// `unbind` (drop them; idempotent), `refresh` (redraw from the toy, or from nothing when it is
/// off) and `tapped` (the toy is on). They call `start()` once, at the end of their `init`.
///
/// The root is a `PassiveTouchView`, so `PanContainerView` stays the bar's only touch interpreter.
class ToyWidgetItem: NSCustomTouchBarItem, WidgetLifecycle {
    let toyID: String
    let toyName: String
    let passiveView: PassiveTouchView

    private var managerObserver: CancelHandle?
    private var signalObserver: NSObjectProtocol?
    private var bound = false
    private(set) var isRunning = false

    init(identifier: NSTouchBarItem.Identifier, toyID: String, toyName: String,
         holdThreshold: TimeInterval = 0.35) {
        self.toyID = toyID
        self.toyName = toyName
        self.passiveView = ToyWidgetTouchView(holdThreshold: holdThreshold)
        super.init(identifier: identifier)
        ChipStyle.applyPill(to: passiveView)
        passiveView.heightAnchor.constraint(equalToConstant: ChipStyle.height).isActive = true
        passiveView.onTap = { [weak self] in self?.tapOrExplain() }
        passiveView.setAccessibilityLabel(toyName)
        self.view = passiveView
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used — this app builds its UI in code")
    }

    // MARK: Toy access

    /// The toy, if it is on right now. Never stored.
    func liveToy<T: AnyObject>(_ type: T.Type) -> T? {
        ActionDispatcher.toyManager?.toy(id: toyID) as? T
    }

    var toyIsOn: Bool { ActionDispatcher.toyManager?.isEnabled(id: toyID) ?? false }

    // MARK: Hooks

    /// Takes the subscriptions this widget needs. Called only while running with the toy on.
    func bind() {}
    /// Drops them. Called when the widget stops or the toy goes off; safe to call twice.
    func unbind() {}
    /// Redraws from the toy's current state. When the toy is off, draw the neutral face.
    func refresh() {}
    /// The tap, with the toy on.
    func tapped() {}
    /// Runs when the widget stops running (suspended or torn down), after `unbind`.
    func didStop() {}

    // MARK: Running

    /// Starts watching the toy. Idempotent.
    final func start() {
        guard !isRunning else { return }
        isRunning = true
        if let manager = ActionDispatcher.toyManager {
            managerObserver = manager.observe { [weak self] id in
                guard let self, id == self.toyID else { return }
                self.toyChanged()
            }
        }
        signalObserver = ToyWidgetSignal.observe(toyID) { [weak self] in self?.refresh() }
        syncBinding()
        // One turn later, so a bar build (which runs on main, on every config save) pays for
        // nothing a toy has to compute.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRunning else { return }
            self.refresh()
        }
    }

    final func stop() {
        guard isRunning else { return }
        isRunning = false
        managerObserver?.cancel()
        managerObserver = nil
        ToyWidgetSignal.stopObserving(signalObserver)
        signalObserver = nil
        syncBinding()
        didStop()
    }

    /// The toy was switched on or off: bind or unbind, and redraw.
    private func toyChanged() {
        syncBinding()
        refresh()
    }

    private func syncBinding() {
        let wanted = isRunning && toyIsOn
        guard wanted != bound else { return }
        bound = wanted
        if wanted { bind() } else { unbind() }
    }

    // MARK: Look

    /// Sets how strongly the face is drawn; a toy that is off overrides it with the dimmed look.
    final func setFaceAlpha(_ alpha: Double) {
        passiveView.alphaValue = CGFloat(toyIsOn ? alpha : ToyWidgetHint.alpha(toyIsOn: false))
    }

    /// A 24-pt glyph view, the size every other glyph button on the bar uses.
    static func makeGlyphView() -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyDown
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: ChipStyle.iconSize).isActive = true
        view.heightAnchor.constraint(equalToConstant: ChipStyle.iconSize).isActive = true
        return view
    }

    // MARK: Tap

    private func tapOrExplain() {
        guard toyIsOn else {
            showOffHint()
            return
        }
        tapped()
    }

    /// "Switch on <Toy> in Tinker's settings", for a tap on a widget whose toy is off.
    final func showOffHint() {
        let symbol = ActionDispatcher.toyManager?.descriptor(id: toyID)?.metadata.symbol ?? "power"
        GlassHUD.shared.show(symbol: symbol, title: ToyWidgetHint.title(toyName: toyName),
                             subtitle: ToyWidgetHint.subtitle(toyName: toyName))
    }

    // MARK: WidgetLifecycle

    func suspend() { stop() }
    func resume() { start() }
    func tearDown() { stop() }
}

/// The widget's root as VoiceOver sees it: a button named for its toy whose value is the text the
/// chip shows right now, read when asked so no subclass has to keep it up to date.
private final class ToyWidgetTouchView: PassiveTouchView {
    override func accessibilityRole() -> NSAccessibility.Role? { .button }

    override func accessibilityValue() -> Any? {
        let text = Self.texts(in: self).joined(separator: ", ")
        return text.isEmpty ? nil : text
    }

    private static func texts(in view: NSView) -> [String] {
        view.subviews.flatMap { subview -> [String] in
            if let field = subview as? NSTextField, !field.isHidden {
                return field.stringValue.isEmpty ? [] : [field.stringValue]
            }
            return texts(in: subview)
        }
    }
}
