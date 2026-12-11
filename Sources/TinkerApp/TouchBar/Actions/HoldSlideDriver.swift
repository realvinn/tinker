import AppKit
import TouchBarCore

/// Where a hold-and-slide starts, and how it writes: what a `HoldSlideBackend` reports when the
/// hold has fired.
struct HoldSlideSource {
    /// The current level on the slide's 0...1 track; nil when the thing has nothing to slide (no
    /// volume control, a display that cannot be read). A slide never starts from a guessed level,
    /// since its first write would change the thing by itself.
    var level: Float?
    var muted: Bool
    /// What the HUD names: a device, an app, a display.
    var name: String
    /// Applies a write, on the main actor. It is built when the hold begins and keeps the target
    /// the hold began on (a device, an app key), so a change of default output or front app under
    /// the finger never moves the slide to another target.
    var write: @MainActor (HoldSlide.Write) -> Void
}

/// What differs between the things a hold can slide: reading where it starts, the HUD, and (in the
/// `write` it hands back) the writing.
@MainActor
protocol HoldSlideBackend: AnyObject {
    var style: HoldSlide.Style { get }
    /// Reads the starting point. `done` may be called later and on main, but must be called once;
    /// a hold that is over by then drops the answer.
    func read(_ done: @escaping @MainActor (HoldSlideSource) -> Void)
    /// The HUD for a level the slide reached (the finger covers part of the bar, so the level is
    /// also said on screen).
    func showHUD(_ display: HoldSlide.Display, name: String)
    /// The one message for a hold that has nothing to slide.
    func showUnavailable(name: String)
}

/// Hold a button, slide to set a level. This is the app half of `HoldSlide` for every kind of
/// slide: it turns the interpreter's hold hooks into that pure state machine, draws its overlay on
/// the bar, and hands each write to the source the backend built when the hold began.
///
///  - On `begin` it asks the backend for the starting point; the overlay and HUD appear when that
///    lands (a few milliseconds later for a device read off the main thread, at once otherwise).
///  - A source with no level gets the backend's "can't" HUD and no overlay: a slider that did
///    nothing would be worse than none.
///  - `end` and `abort` drop the overlay and close the session. The level reached stays.
///
/// Main actor. One driver per widget; it holds no toy, only the backend its widget made.
@MainActor
final class HoldSlideDriver {
    private let backend: HoldSlideBackend
    private var slide: HoldSlide
    /// Bumped on every begin and end, so a read that lands after its hold is over is recognised as
    /// stale and dropped.
    private var session = 0
    private var write: (@MainActor (HoldSlide.Write) -> Void)?
    private var name = ""
    private weak var anchorView: NSView?
    /// Held weakly and kept from the first present, so ending the hold dismisses the very overlay
    /// that was shown even if the button has left its bar by then.
    private weak var overlay: HoldSlideOverlayView?

    /// Called when a hold that changed something is over, so the owner can resync what it shows (a
    /// mute icon after a slide that unmuted).
    var onSettled: (() -> Void)?

    init(backend: HoldSlideBackend) {
        self.backend = backend
        slide = HoldSlide(style: backend.style)
    }

    var isActive: Bool { slide.phase != .idle }

    /// The hold fired over `anchor`.
    func begin(anchor: NSView) {
        closeSession()
        session += 1
        let id = session
        slide.begin()
        anchorView = anchor
        write = nil
        backend.read { [weak self] source in
            self?.sourceReported(session: id, source)
        }
    }

    /// The finger moved while the hold is active. `x` is in the bar's coordinates.
    func changed(x: CGFloat) {
        guard isActive else { return }
        let write = slide.move(x: x)
        if let write { self.write?(write) }
        refresh(showHUD: write != nil)
    }

    /// The finger lifted.
    func end() {
        if closeSession() { onSettled?() }
    }

    /// The hold was taken away (second finger, bar rebuilt, toy off). Same as lifting.
    func abort() { end() }

    // MARK: - Session

    private func sourceReported(session id: Int, _ source: HoldSlideSource) {
        guard id == session, slide.phase == .opening else { return }
        write = source.write
        name = source.name
        let first = slide.deviceReported(level: source.level, muted: source.muted)
        if let first { source.write(first) }
        if slide.phase == .unavailable {
            // One message, once.
            backend.showUnavailable(name: source.name)
        } else {
            refresh(showHUD: true)
        }
    }

    /// Redraws the overlay and, when the level moved, the HUD.
    private func refresh(showHUD: Bool) {
        guard slide.phase == .sliding, let display = slide.display,
              let anchor = anchorView, let bar = pan(of: anchor) else { return }
        let anchorFrame = anchor.convert(anchor.bounds, to: bar)
        let overlay = bar.holdSlideOverlay
        self.overlay = overlay
        overlay.present(around: anchorFrame, in: bar.bounds, display: display)
        if showHUD { backend.showHUD(display, name: name) }
    }

    /// Ends the pure session and takes the overlay down. Returns whether the level changed.
    @discardableResult
    private func closeSession() -> Bool {
        session += 1
        let didChange = slide.end()
        overlay?.dismiss()
        overlay = nil
        anchorView = nil
        write = nil
        return didChange
    }

    private func pan(of view: NSView) -> PanContainerView? {
        var current: NSView? = view
        while let v = current {
            if let pan = v as? PanContainerView { return pan }
            current = v.superview
        }
        return nil
    }
}
