import AppKit
import ScreenCaptureKit
import CoreVideo
import os
import TinkerCore

private let log = Logger(subsystem: "dev.tinker.app", category: "always-on-top")

/// Pins a window by capturing it with ScreenCaptureKit and rendering the live
/// frames (zero-copy via IOSurface) into an always-on-top `MirrorPanel`.
///
/// Main-thread only. `pin` returns at once: the SCWindow lookup (async-only in SCK) and the
/// capture start finish a few tens of milliseconds later, and the panel appears when capture
/// is running. A mirror that can't start, or whose capture ends (the window closed, its app
/// quit), is reported through `onMirrorLost` so the toy can drop the pin.
///
/// While nobody can see a panel (fully covered, display asleep, screen locked) its stream
/// drops to a 1 fps trickle and comes back to full rate when it shows again.
final class MirrorPinController: NSObject, PinController, SCStreamDelegate {
    enum Loss {
        /// The window wasn't shareable (gone, or no Screen Recording permission) or capture
        /// refused to start. The pin never showed anything.
        case couldNotStart
        /// A running capture stopped on its own.
        case ended
    }

    /// Called on main when a pin's mirror is lost. Its receiver should unpin `windowID`; the
    /// panel is torn down either way.
    var onMirrorLost: ((_ windowID: UInt32, _ loss: Loss) -> Void)?
    /// The mirror's own hover overlay asked to unpin. Wired to the same path as the status menu's
    /// "Unpin …" item (`AlwaysOnTopToy.unpin(windowID:)`), so either one drops the pin the same way.
    var onUnpinRequested: ((_ windowID: UInt32) -> Void)?

    private final class Mirror {
        let windowID: UInt32
        let panel: MirrorPanel
        let output: MirrorStreamOutput
        var stream: SCStream?
        var config: SCStreamConfiguration?
        /// True from a successful `startCapture` until teardown.
        var capturing = false
        var rate = MirrorCaptureRateReconciler(initial: .live)
        var occlusionObserver: NSObjectProtocol?

        init(windowID: UInt32, panel: MirrorPanel) {
            self.windowID = windowID
            self.panel = panel
            output = MirrorStreamOutput(layer: panel.hostLayer)
        }
    }
    private var mirrors: [UInt32: Mirror] = [:]
    /// Held while any mirror exists, so a sleeping display or a locked screen throttles capture
    /// even when the panel's occlusion state doesn't change.
    private var presenceWatch: CancelHandle?
    private var userPresent = true

    func pin(_ target: TargetWindow) throws -> Pin {
        let id = target.windowID
        let pin = Pin(windowID: id, title: target.title, appName: target.appName)
        // Sized from the AX frame for now; the SCWindow's frame replaces it before it shows.
        let panel = MirrorPanel(contentRect: NSRect(origin: .zero, size: target.frame.size),
                                appIcon: NSRunningApplication(processIdentifier: target.pid)?.icon,
                                label: pin.label,
                                onUnpin: { [weak self] in self?.onUnpinRequested?(id) })
        let mirror = Mirror(windowID: id, panel: panel)
        mirrors[id] = mirror
        watchPresence()

        // Only on-screen windows: the target is the focused window, and the shorter list is
        // cheaper to build. The completion runs on an arbitrary queue.
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { [weak self] content, _ in
            let window = content?.windows.first { $0.windowID == id }
            DispatchQueue.main.async { self?.startCapture(mirror, window: window) }
        }
        return pin
    }

    func unpin(_ pin: Pin) {
        guard let mirror = mirrors[pin.windowID] else { return }
        teardown(mirror)
    }

    // MARK: - Capture

    private func startCapture(_ mirror: Mirror, window: SCWindow?) {
        // Unpinned (or re-pinned) while the lookup ran.
        guard mirrors[mirror.windowID] === mirror else { return }
        guard let window else { return lose(mirror, .couldNotStart) }

        let size = window.frame.size
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let cfg = SCStreamConfiguration()
        cfg.width = Int(size.width * scale)
        cfg.height = Int(size.height * scale)
        cfg.showsCursor = false
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.minimumFrameInterval = Self.frameInterval(.live)
        cfg.scalesToFit = true

        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: window),
                              configuration: cfg, delegate: self)
        do {
            try stream.addStreamOutput(mirror.output, type: .screen, sampleHandlerQueue: .main)
        } catch {
            log.error("addStreamOutput for window \(mirror.windowID, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            return lose(mirror, .couldNotStart)
        }
        mirror.stream = stream
        mirror.config = cfg
        mirror.panel.setContentSize(size)
        mirror.panel.center()

        stream.startCapture { [weak self, weak mirror] error in
            DispatchQueue.main.async {
                guard let self, let mirror, self.mirrors[mirror.windowID] === mirror else { return }
                if let error {
                    log.error("startCapture for window \(mirror.windowID, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                    return self.lose(mirror, .couldNotStart)
                }
                self.showMirror(mirror)
            }
        }
    }

    /// Orders the panel in and starts following its visibility. The stream runs live already;
    /// ordering in posts the first occlusion change, which settles the rate.
    private func showMirror(_ mirror: Mirror) {
        mirror.capturing = true
        mirror.occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: mirror.panel, queue: .main
        ) { [weak self, weak mirror] _ in
            guard let self, let mirror else { return }
            self.updateRate(mirror)
        }
        mirror.panel.orderFrontRegardless()
    }

    private func updateRate(_ mirror: Mirror) {
        guard mirror.capturing else { return }
        let visible = mirror.panel.occlusionState.contains(.visible)
        guard let next = mirror.rate.want(.forPanel(visible: visible, userPresent: userPresent)) else { return }
        send(next, to: mirror)
    }

    private func send(_ rate: MirrorCaptureRate, to mirror: Mirror) {
        guard let stream = mirror.stream, let cfg = mirror.config else { return }
        cfg.minimumFrameInterval = Self.frameInterval(rate)
        stream.updateConfiguration(cfg) { [weak self, weak mirror] error in
            DispatchQueue.main.async {
                guard let self, let mirror, self.mirrors[mirror.windowID] === mirror else { return }
                if let next = mirror.rate.finished(success: error == nil) { self.send(next, to: mirror) }
            }
        }
    }

    private static func frameInterval(_ rate: MirrorCaptureRate) -> CMTime {
        CMTime(value: 1, timescale: rate.framesPerSecond)
    }

    private func watchPresence() {
        guard presenceWatch == nil else { return }
        presenceWatch = MainActor.assumeIsolated {
            PresenceMonitor.shared.observe(\.userPresent) { [weak self] present in
                guard let self else { return }
                self.userPresent = present
                for mirror in self.mirrors.values { self.updateRate(mirror) }
            }
        }
    }

    // MARK: - Loss and teardown

    /// SCStreamDelegate: a running stream stopped by itself (window closed, app quit, display
    /// reconfigured past recovery). Called on an SCK queue.
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let mirror = self.mirrors.values.first(where: { $0.stream === stream }) else { return }
            log.notice("capture of window \(mirror.windowID, privacy: .public) stopped: \(error.localizedDescription, privacy: .public)")
            self.lose(mirror, .ended)
        }
    }

    private func lose(_ mirror: Mirror, _ loss: Loss) {
        onMirrorLost?(mirror.windowID, loss)
        // The receiver normally unpins, which tears down; make sure of it either way.
        if mirrors[mirror.windowID] === mirror { teardown(mirror) }
    }

    private func teardown(_ mirror: Mirror) {
        mirrors[mirror.windowID] = nil
        if let observer = mirror.occlusionObserver { NotificationCenter.default.removeObserver(observer) }
        mirror.occlusionObserver = nil
        mirror.capturing = false
        if let stream = mirror.stream { stream.stopCapture { _ in } }
        mirror.stream = nil
        mirror.panel.orderOut(nil)
        if mirrors.isEmpty {
            presenceWatch?.cancel()
            presenceWatch = nil
        }
    }
}

/// Receives capture frames on the main queue and points the layer at the
/// frame's IOSurface (no per-frame image conversion).
final class MirrorStreamOutput: NSObject, SCStreamOutput {
    private let layer: CALayer
    init(layer: CALayer) { self.layer = layer }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let surface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() else { return }
        layer.contents = surface
    }
}
