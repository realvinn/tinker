import AppKit
import TouchBarCore

/// A square album cover for the current Spotify track. Fetches the artwork URL from the
/// now-playing poll, downloads asynchronously, and caches by URL. `swapGesture` drives how the
/// source is swapped: `.tap` cycles the now-playing source on tap; `.swipe` cycles it on a
/// single-finger swipe and reserves tap for play/pause. `sourcePin` sets the controller's pin
/// mode. Falls back to a `disc` icon when there is no cover (Apple Music, or nothing playing).
///
/// The root view is a passive `PassiveTouchView` (no gesture recognizer, no button/control
/// whose cell tracking would swallow the touch) so `PanContainerView` — the bar's sole touch
/// interpreter — can hit-test through to it and still classify 2/3-finger slides that land on
/// top of the cover.
final class AlbumArtItem: NSCustomTouchBarItem, WidgetLifecycle {
    private let passiveView = PassiveTouchView()
    private let imageView = NSImageView()
    private var token: UUID?
    /// Dedup key for the last-applied `NowPlaying` state. Distinguishes "empty artwork from
    /// site X" from "empty artwork from site Y" (and from the unset initial state) so the brand
    /// icon resolves on cold start and re-resolves across empty-artwork source switches — see
    /// `apply(_:)`. Starts at a sentinel no real key can produce, so the first `apply` always runs.
    private var shownKey: String = "\u{0}unset"

    // Small bounded cache shared across rebuilds — album covers repeat as tracks loop.
    private static var cache: [String: NSImage] = [:]
    private static var order: [String] = []
    private static let cacheLimit = 16
    private static let cacheLock = NSLock()

    init(identifier: NSTouchBarItem.Identifier, sourcePin: SourcePinMode, swapGesture: SwapGesture) {
        super.init(identifier: identifier)

        imageView.image = AlbumArtItem.placeholder
        imageView.imageScaling = .scaleProportionallyDown
        imageView.translatesAutoresizingMaskIntoConstraints = false
        passiveView.addSubview(imageView)

        // The Touch Bar is ~30pt tall; keep the cover square.
        passiveView.widthAnchor.constraint(equalToConstant: 30).isActive = true
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: passiveView.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: passiveView.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: passiveView.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: passiveView.bottomAnchor),
        ])

        NowPlayingController.shared.setPinMode(sourcePin)
        switch swapGesture {
        case .tap:
            passiveView.onTap = { NowPlayingController.shared.cycleSource() }
        case .swipe:
            passiveView.intent = .ownDrag
            passiveView.onSwipe = { _ in NowPlayingController.shared.cycleSource() }
            passiveView.onTap = { NowPlayingController.shared.playPause() }
        }
        self.view = passiveView

        token = NowPlayingController.shared.subscribe { [weak self] now in
            self?.apply(now)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used — this app builds its UI in code")
    }

    private static let placeholder: NSImage = {
        if let icon = IconLibrary.image(named: "disc") {
            icon.isTemplate = true
            return icon
        }
        return NSImage(size: NSSize(width: 24, height: 24))
    }()

    /// A brand icon for browser media that carries no artwork URL (Netflix always; YouTube only
    /// when og:image is missing). Tinted like the disc placeholder. Nil for unknown sites.
    private static func siteIcon(for site: String) -> NSImage? {
        let name: String
        switch site {
        case "YouTube": name = "youtube"
        case "Netflix": name = "netflix"
        default: return nil
        }
        guard let icon = IconLibrary.image(named: name) else { return nil }
        icon.isTemplate = true
        return icon
    }

    private func apply(_ now: NowPlaying) {
        let url = now.artworkURL
        // When artworkURL is empty (Netflix always; YouTube without og:image), the URL alone
        // can't distinguish "no artwork from site A" from "no artwork from site B", nor from the
        // unset initial state — fold sourceSite into the key for that case.
        let key = url.isEmpty ? "site:\(now.sourceSite)" : "url:\(url)"
        guard key != shownKey else { return }
        shownKey = key

        guard !url.isEmpty else {
            imageView.image = AlbumArtItem.siteIcon(for: now.sourceSite) ?? AlbumArtItem.placeholder
            return
        }
        if let cached = AlbumArtItem.cached(url) {
            imageView.image = cached
            return
        }
        AlbumArtItem.fetch(url) { [weak self] image in
            guard let self, let image, self.shownKey == key else { return }
            self.imageView.image = image
        }
    }

    // MARK: - Fetch + cache

    private static func cached(_ url: String) -> NSImage? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return cache[url]
    }

    private static func store(_ image: NSImage, for url: String) {
        cacheLock.lock(); defer { cacheLock.unlock() }
        if cache[url] == nil {
            cache[url] = image
            order.append(url)
            while order.count > cacheLimit {
                cache.removeValue(forKey: order.removeFirst())
            }
        }
    }

    private static func fetch(_ url: String, completion: @escaping (NSImage?) -> Void) {
        guard let u = URL(string: url) else { completion(nil); return }
        URLSession.shared.dataTask(with: u) { data, _, _ in
            let image = data.flatMap { NSImage(data: $0) }
            if let image { store(image, for: url) }
            DispatchQueue.main.async { completion(image) }
        }.resume()
    }

    /// Nobody can see the bar: drop the subscription, so the now-playing controller can stop
    /// polling (and its scripts) once no widget listens.
    func suspend() {
        if let token { NowPlayingController.shared.unsubscribe(token) }
        token = nil
    }

    /// Re-subscribing repaints from the latest state at once.
    func resume() {
        guard token == nil else { return }
        token = NowPlayingController.shared.subscribe { [weak self] now in
            self?.apply(now)
        }
    }

    func tearDown() {
        if let token { NowPlayingController.shared.unsubscribe(token) }
        token = nil
    }
}
