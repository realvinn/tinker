import AppKit
import CoreGraphics
import TinkerCore
import TouchBarCore

/// The visualizer's looks. Tap the widget to cycle; the choice is remembered across rebuilds
/// and relaunches (UserDefaults — cycling must not rewrite the config, which would rebuild the
/// whole bar mid-tap).
enum VisualizerStyle: Int, CaseIterable {
    /// Classic spectrum: solid accent capsules (already centre-mirrored by construction).
    case bars
    /// Oscilloscope: the actual waveform as a smooth glowing line.
    case wave
    /// Scrolling heat map of the spectrum over time.
    case spectrogram

    var label: String {
        switch self {
        case .bars: return "bars"
        case .wave: return "wave"
        case .spectrogram: return "spectrogram"
        }
    }

    var next: VisualizerStyle {
        VisualizerStyle(rawValue: (rawValue + 1) % Self.allCases.count) ?? .bars
    }
}

/// A passive audio visualizer with three looks (see `VisualizerStyle`). Tapping cycles the look — a
/// small label flashes the new name. With `realtime` on, it shows live system audio from
/// `SpectrumService` (needs the System Audio Recording permission); otherwise, or when capture is
/// unavailable, a decorative animation plays while something is playing, so no style is ever dead.
///
/// It costs nothing while idle or unseen:
/// - It works only while its view is in the Touch Bar's window and it isn't suspended. Then it holds a
///   `SpectrumService` subscription (which is what runs the tap), a presence observation and a
///   now-playing subscription; leaving the window drops all three, so a hidden bar stops the tap.
/// - Its 20 Hz timer runs only while there is motion to draw and the bar can be seen: live audio
///   drives frames from the service, and the timer covers the decorative animation and the decay to
///   flat. It stops once everything is flat (for the spectrogram, once its history has scrolled out).
///   In Low Power Mode or when the Mac runs hot the bar stays lit but motion is decorative work, so
///   live capture and the animation stop and the bars decay to flat rather than freeze.
final class VisualizerItem: NSCustomTouchBarItem, WidgetLifecycle, FlexibleWidthWidget {
    var flexibleView: NSView { container }
    let flexibleWeight: CGFloat

    private static let styleDefaultsKey = "MyTouchBar.visualizerStyle"
    private static let flatWave = [Float](repeating: 0, count: 96)

    private let container = VisualizerHostView()
    private let canvas = VisualizerCanvas()
    private let styleLabel = NSTextField(labelWithString: "")
    private var labelFadeGeneration = 0

    private var levels: VisualizerLevels
    private var rest = VisualizerRest(historyLength: VisualizerCanvas.historyLength)
    private var timer: Timer?
    private var phase: Float = 0
    private var wavePhase: Float = 0

    /// Config opt-in for live-audio capture. When false, the visualizer uses the decorative
    /// animation and never starts a capture, so macOS never asks for System Audio Recording.
    private let realtime: Bool
    private let sensitivity: Float

    private var inWindow = false
    private var suspended = false
    private var tornDown = false
    /// The Touch Bar can be seen: anything drawn should end flat, not frozen mid-motion.
    private var barVisible = false
    /// ...and the Mac isn't saving power, so the decorative animation may run.
    private var visualWorkOK = false
    private var isPlaying = false
    /// Live frames are arriving; they drive the drawing and the timer is off.
    private var receivingFrames = false
    /// The service said live capture can't run: animate decoratively instead.
    private var captureUnavailable = false

    private var presenceHandle: CancelHandle?
    private var spectrumHandle: CancelHandle?
    private var nowPlayingToken: UUID?

    init(identifier: NSTouchBarItem.Identifier, bars: Int, realtime: Bool, sensitivity: Float, weight: Double? = nil) {
        self.levels = VisualizerLevels(count: bars)
        self.realtime = realtime
        self.sensitivity = sensitivity
        self.flexibleWeight = CGFloat(weight ?? 1)
        super.init(identifier: identifier)

        canvas.style = VisualizerStyle(
            rawValue: UserDefaults.standard.integer(forKey: Self.styleDefaultsKey)) ?? .bars
        // At rest from the start, drawn once: the same frame the decay ends on. No timer runs.
        canvas.showRest(bins: levels.bars, wave: Self.flatWave)

        canvas.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(canvas)
        NSLayoutConstraint.activate([
            canvas.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            canvas.topAnchor.constraint(equalTo: container.topAnchor),
            canvas.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])

        // The style name flashes over the canvas on each tap, then fades.
        styleLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        styleLabel.textColor = .white
        styleLabel.alignment = .center
        styleLabel.alphaValue = 0
        styleLabel.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(styleLabel)
        NSLayoutConstraint.activate([
            styleLabel.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            styleLabel.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])

        // A PREFERRED floor (.defaultHigh, not required) — a required `>=` here plus
        // NowPlayingItem's required field floor plus BarContainerItem's required 2:1
        // width-multiplier are jointly unsatisfiable when the bar is narrow, breaking layout.
        // Not scaled by `bars`: more bars redistribute the SAME width into thinner bars.
        // A deliberately over-generous floor: with the 2:1 ratio this asks now-playing for ~2×
        // as much, so together they demand MORE than any state's leftover width and the middle
        // spacer collapses to ~0 — no dark gap before the right group. Because the constraint is
        // .defaultHigh (not required), Auto Layout satisfies it as far as it can ("as big as
        // fits") rather than dropping it, so on busier states the pair just grows a bit less.
        let floor = container.widthAnchor.constraint(greaterThanOrEqualToConstant: 260)
        floor.priority = .defaultHigh
        floor.isActive = true
        self.view = container

        // Tap cycles the visualizer's look: bars → wave → spectrogram → …
        container.onTap = { [weak self] in self?.cycleStyle() }
        // Nothing runs until the bar is presented: the view entering the Touch Bar's window is the
        // signal, and leaving it (reload, hide, suspend) stops everything.
        container.onWindowChange = { [weak self] inWindow in
            self?.inWindow = inWindow
            self?.refresh()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used — this app builds its UI in code")
    }

    private func cycleStyle() {
        let style = canvas.style.next
        canvas.style = style
        UserDefaults.standard.set(style.rawValue, forKey: Self.styleDefaultsKey)
        GestureLog.log("viz: tap -> style=\(style.label)")
        flashStyleName(style.label)
        updateTimer()   // the spectrogram may still have history to scroll out
    }

    private func flashStyleName(_ name: String) {
        labelFadeGeneration += 1
        let generation = labelFadeGeneration
        styleLabel.stringValue = name
        styleLabel.alphaValue = 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let self, self.labelFadeGeneration == generation else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.35
                self.styleLabel.animator().alphaValue = 0
            }
        }
    }

    // MARK: - Lifecycle

    /// The bar is hidden but not rebuilt: stop everything, keep what's drawn.
    func suspend() {
        suspended = true
        refresh()
    }

    func resume() {
        suspended = false
        refresh()
    }

    func tearDown() {
        tornDown = true
        refresh()
    }

    private var isLive: Bool { inWindow && !suspended && !tornDown }
    private var isDecorative: Bool { !realtime || captureUnavailable }

    /// Takes or drops the subscriptions to match `isLive`, then settles the timer.
    private func refresh() {
        if isLive {
            if presenceHandle == nil {
                presenceHandle = PresenceMonitor.shared.observe { [weak self] presence in
                    self?.barVisible = presence.touchBarVisible
                    self?.visualWorkOK = presence.touchBarVisible && presence.shouldDoVisualWork
                    self?.updateTimer()
                }
            }
            if nowPlayingToken == nil {
                nowPlayingToken = NowPlayingController.shared.subscribe { [weak self] now in
                    self?.nowPlayingChanged(now.isPlaying)
                }
            }
            if realtime && spectrumHandle == nil {
                spectrumHandle = SpectrumService.shared.subscribe { [weak self] event in
                    self?.receive(event)
                }
            }
        } else {
            presenceHandle?.cancel()
            presenceHandle = nil
            spectrumHandle?.cancel()
            spectrumHandle = nil
            if let nowPlayingToken { NowPlayingController.shared.unsubscribe(nowPlayingToken) }
            nowPlayingToken = nil
            barVisible = false
            visualWorkOK = false
            receivingFrames = false
        }
        updateTimer()
    }

    private func nowPlayingChanged(_ playing: Bool) {
        if playing && !isPlaying && realtime { SpectrumService.shared.noteLikelyPlayback() }
        isPlaying = playing
        updateTimer()
    }

    private func receive(_ event: SpectrumEvent) {
        switch event {
        case .frame(let frame):
            receivingFrames = true
            captureUnavailable = false
            stopTimer()
            let gain = visualizerGain(sensitivity: sensitivity)
            let raw = spectrumBins(frame.magnitudes, count: levels.bars.count,
                                   floorDb: visualizerFloorDb(sensitivity: sensitivity))
            // Sensitivity above 1x is applied as amplitude gain on top of the floor mapping.
            let targets = gain > 1 ? raw.map { min(1, $0 * gain) } : raw
            // PCM peaks are well under full scale at typical playback volume, so a base boost
            // (× the sensitivity gain) keeps the line lively; clamped to ±1.
            let waveGain = 2.2 * gain
            advance(towards: targets, wave: frame.wave.map { max(-1, min(1, $0 * waveGain)) })
        case .paused:
            receivingFrames = false
            captureUnavailable = false
            updateTimer()
        case .unavailable:
            receivingFrames = false
            captureUnavailable = true
            updateTimer()
        }
    }

    // MARK: - Frames

    /// Nothing left to draw: the bars and wave are flat, and so is the spectrogram's history when
    /// that is the look on show.
    private var isAtRest: Bool {
        rest.isFlat && (canvas.style != .spectrogram || rest.historyIsFlat)
    }

    /// The decorative animation plays: capture is off or unavailable, something is playing, and the
    /// Mac can spare the motion.
    private var isAnimating: Bool { isDecorative && isPlaying && visualWorkOK }

    /// Runs the timer exactly while there is motion to draw that no live frame will bring: the
    /// animation, or the decay to flat, which needs only a visible bar.
    private func updateTimer() {
        if isLive && barVisible && !receivingFrames && (isAnimating || !isAtRest) {
            startTimer()
        } else {
            stopTimer()
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 20.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.005
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        if isAnimating {
            advance(towards: decorativeTargets(), wave: decorativeWave())
            return
        }
        advance(towards: [], wave: Self.flatWave)   // decay to flat
        guard isAtRest else { return }
        stopTimer()
        // A later switch to the spectrogram should start blank, not show a frozen trail.
        if canvas.style != .spectrogram {
            canvas.clearHistory()
            rest.historyCleared()
        }
    }

    /// Moves the bars one frame toward `targets` and draws, unless everything is already flat and
    /// stays flat (live silence would otherwise redraw the bar 20 times a second for nothing).
    private func advance(towards targets: [Float], wave: [Float]) {
        levels.advance(towards: targets)
        if isAtRest && isVisuallyFlat(targets) && isVisuallyFlat(wave, threshold: 0.005) { return }
        canvas.render(bins: levels.bars, wave: wave)
        rest.note(bars: levels.bars, wave: canvas.displayedWave)
    }

    /// A lively but cheap fake spectrum: overlapping sines per bar, offset by index, so the
    /// bars ripple rather than move in unison. Not tied to the real waveform.
    private func decorativeTargets() -> [Float] {
        phase += 0.5
        return levels.bars.indices.map { i in
            let a = sinf(phase * 0.20 + Float(i) * 0.7)
            let b = sinf(phase * 0.11 + Float(i) * 1.3)
            return 0.5 + 0.45 * (a * 0.6 + b * 0.4)
        }
    }

    /// A fake waveform to match: a drifting mix of two sines.
    private func decorativeWave(amplitude: Float = 0.5) -> [Float] {
        wavePhase += 0.35
        return (0..<96).map { i in
            let x = Float(i) * 0.22
            return amplitude * (sinf(x + wavePhase) * 0.62 + sinf(x * 2.3 + wavePhase * 1.6) * 0.38)
        }
    }
}

/// The visualizer's root view: a passive tap target that also reports entering and leaving a
/// window, which is how the item knows the bar is actually presented.
private final class VisualizerHostView: PassiveTouchView {
    var onWindowChange: ((Bool) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        onWindowChange?(window != nil)
    }
}

/// Draws the current `VisualizerStyle` from bins (0…1 per band) and a waveform (−1…1). Keeps
/// its own spectrogram history and bar peak caps, so switching styles is instant and each look
/// carries its own motion state.
final class VisualizerCanvas: NSView {
    var style: VisualizerStyle = .bars {
        didSet { needsDisplay = true }
    }

    private var bins: [Float] = []
    /// The wave as drawn, after smoothing.
    private(set) var displayedWave: [Float] = []
    /// Ring buffer of past bins for `.spectrogram`, newest last.
    private var history: [[Float]] = []
    static let historyLength = 160

    override var allowsVibrancy: Bool { true }

    /// The resting frame (flat capsules, a flat line; the spectrogram's rest is blank), without
    /// touching the history. A canvas with nothing rendered draws nothing, so without this an idle
    /// bar shows a gap where the visualizer sits until the first sound, while after a sound it
    /// shows this same frame.
    func showRest(bins: [Float], wave: [Float]) {
        self.bins = bins
        displayedWave = wave
        needsDisplay = true
    }

    func render(bins: [Float], wave incoming: [Float]) {
        self.bins = bins

        // The wave gets two layers of smoothing so it flows instead of jittering: a small
        // spatial box blur (rounds off single-sample spikes), then an exponential blend with
        // the previous frame (temporal continuity — each 20fps frame is otherwise an unrelated
        // snapshot of the signal).
        let spatial = boxSmooth(incoming, radius: 2)
        if displayedWave.count == spatial.count {
            for i in spatial.indices {
                displayedWave[i] += (spatial[i] - displayedWave[i]) * 0.3
            }
        } else {
            displayedWave = spatial
        }

        history.append(bins)
        if history.count > Self.historyLength { history.removeFirst(history.count - Self.historyLength) }

        needsDisplay = true
    }

    /// Forgets the spectrogram's trail (used when the visualizer comes to rest in another look).
    func clearHistory() {
        history.removeAll(keepingCapacity: true)
        needsDisplay = true
    }

    private func boxSmooth(_ input: [Float], radius: Int) -> [Float] {
        guard input.count > radius * 2 else { return input }
        return input.indices.map { i in
            let lo = max(0, i - radius), hi = min(input.count - 1, i + radius)
            var sum: Float = 0
            for j in lo...hi { sum += input[j] }
            return sum / Float(hi - lo + 1)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, bounds.width > 4 else { return }
        ctx.saveGState()
        // Every style lives inside the same rounded silhouette, like the neighbouring chips.
        let clip = CGPath(roundedRect: bounds, cornerWidth: 4, cornerHeight: 4, transform: nil)
        ctx.addPath(clip)
        ctx.clip()

        switch style {
        case .bars: drawBars(ctx)
        case .wave: drawWave(ctx)
        case .spectrogram: drawSpectrogram(ctx)
        }
        ctx.restoreGState()
    }

    // MARK: bars — solid accent capsules (the classic look)

    private func drawBars(_ ctx: CGContext) {
        guard !bins.isEmpty else { return }
        let gap: CGFloat = 2
        let barWidth = max(1, (bounds.width - gap * CGFloat(bins.count - 1)) / CGFloat(bins.count))

        ctx.setFillColor(NSColor.controlAccentColor.cgColor)
        for (i, level) in bins.enumerated() {
            let h = max(2, bounds.height * CGFloat(min(1, max(0, level))))
            let x = CGFloat(i) * (barWidth + gap)
            let rect = CGRect(x: x, y: (bounds.height - h) / 2, width: barWidth, height: h)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil))
        }
        ctx.fillPath()
    }

    // MARK: wave — a smooth glowing oscilloscope line

    private func drawWave(_ ctx: CGContext) {
        let wave = displayedWave
        guard wave.count > 2 else { return }
        let midY = bounds.height / 2
        let amp = (bounds.height / 2) - 2
        let stepX = bounds.width / CGFloat(wave.count - 1)

        let path = CGMutablePath()
        var previous = CGPoint(x: 0, y: midY + CGFloat(wave[0]) * amp)
        path.move(to: previous)
        for (i, sample) in wave.enumerated().dropFirst() {
            let point = CGPoint(x: CGFloat(i) * stepX, y: midY + CGFloat(sample) * amp)
            // Midpoint quadratic smoothing: curve to the midpoint using the previous point as
            // control, which rounds the line without overshooting.
            let mid = CGPoint(x: (previous.x + point.x) / 2, y: (previous.y + point.y) / 2)
            path.addQuadCurve(to: mid, control: previous)
            previous = point
        }
        path.addLine(to: previous)

        let accent = NSColor.controlAccentColor
        let cyan = NSColor.systemTeal

        // Soft glow underneath: the same path, wide and translucent.
        ctx.saveGState()
        ctx.addPath(path.copy(strokingWithWidth: 5, lineCap: .round, lineJoin: .round, miterLimit: 2))
        ctx.clip()
        drawHorizontalGradient(ctx, from: accent.withAlphaComponent(0.25), to: cyan.withAlphaComponent(0.25))
        ctx.restoreGState()

        // The crisp line, gradient-tinted along its length.
        ctx.saveGState()
        ctx.addPath(path.copy(strokingWithWidth: 1.6, lineCap: .round, lineJoin: .round, miterLimit: 2))
        ctx.clip()
        drawHorizontalGradient(ctx, from: accent, to: cyan)
        ctx.restoreGState()
    }

    // MARK: spectrogram — scrolling heat map, low frequencies at the bottom

    private func drawSpectrogram(_ ctx: CGContext) {
        guard let newest = history.last, !newest.isEmpty else { return }
        let columns = Self.historyLength
        let rows = newest.count
        var pixels = [UInt8](repeating: 0, count: columns * rows * 4)

        // CGImage data is top-left first: row 0 = highest frequency band.
        let start = columns - history.count
        for (c, column) in history.enumerated() {
            let x = start + c
            for row in 0..<rows {
                let level = column.indices.contains(rows - 1 - row) ? column[rows - 1 - row] : 0
                let offset = (row * columns + x) * 4
                let (r, g, b, a) = Self.heatColor(level)
                pixels[offset] = r; pixels[offset + 1] = g; pixels[offset + 2] = b; pixels[offset + 3] = a
            }
        }

        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: columns, height: rows, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: columns * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return }

        ctx.interpolationQuality = .medium
        ctx.draw(image, in: bounds)
    }

    /// The heat ramp: transparent → deep indigo → blue → cyan → white-hot (premultiplied RGBA).
    private static func heatColor(_ level: Float) -> (UInt8, UInt8, UInt8, UInt8) {
        let stops: [(t: Float, r: Float, g: Float, b: Float, a: Float)] = [
            (0.00, 0.00, 0.00, 0.00, 0.00),
            (0.20, 0.10, 0.05, 0.40, 0.85),
            (0.45, 0.00, 0.35, 0.95, 1.00),
            (0.70, 0.00, 0.85, 1.00, 1.00),
            (1.00, 1.00, 1.00, 1.00, 1.00),
        ]
        let t = min(1, max(0, level))
        var lower = stops[0]
        var upper = stops[stops.count - 1]
        for i in 1..<stops.count where t <= stops[i].t {
            lower = stops[i - 1]; upper = stops[i]; break
        }
        let span = max(0.0001, upper.t - lower.t)
        let f = (t - lower.t) / span
        func lerp(_ a: Float, _ b: Float) -> Float { a + (b - a) * f }
        let alpha = lerp(lower.a, upper.a)
        // Premultiply so the bitmap composites correctly over the black bar.
        return (UInt8(lerp(lower.r, upper.r) * alpha * 255),
                UInt8(lerp(lower.g, upper.g) * alpha * 255),
                UInt8(lerp(lower.b, upper.b) * alpha * 255),
                UInt8(alpha * 255))
    }

    private func drawHorizontalGradient(_ ctx: CGContext, from: NSColor, to: NSColor) {
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                        colors: [from.cgColor, to.cgColor] as CFArray,
                                        locations: [0, 1]) else { return }
        ctx.drawLinearGradient(gradient,
                               start: CGPoint(x: 0, y: 0),
                               end: CGPoint(x: bounds.width, y: 0),
                               options: [])
    }
}
