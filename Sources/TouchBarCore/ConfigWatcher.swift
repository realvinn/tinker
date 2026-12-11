import Foundation

/// Watches a single file for changes and re-arms itself when the file is replaced
/// (atomic saves rename a new inode over the path, invalidating the old descriptor).
///
/// While the file is missing it watches the file's directory instead: creating or renaming an
/// entry writes the directory, which re-arms at once, and nothing runs in between. When the file
/// shows up again that counts as a change. Only when the directory is missing too does it fall
/// back to retrying, backing off from 0.2 s to one attempt every 30 s.
public final class ConfigWatcher {
    /// What the watcher is waiting on, for diagnostics and tests.
    public enum State: Equatable {
        case stopped
        case watchingFile
        /// The file is missing; waiting for it to appear in its directory.
        case watchingDirectory
        /// The directory is missing too; retrying on a backoff.
        case waitingForDirectory
    }

    private let url: URL
    private let onChange: () -> Void
    private let queue = DispatchQueue(label: "dev.tinker.touchbar.configwatcher")

    private var source: DispatchSourceFileSystemObject?
    private var directorySource: DispatchSourceFileSystemObject?
    private var isRunning = false
    /// Set once the file has been found missing, so its reappearance is reported as a change.
    private var fileWasMissing = false
    private var retryDelay = ConfigWatcher.initialRetryDelay
    private var retryPending = false
    private var currentState: State = .stopped

    private static let initialRetryDelay: TimeInterval = 0.2
    private static let maxRetryDelay: TimeInterval = 30

    public init(url: URL, onChange: @escaping () -> Void) {
        self.url = url
        self.onChange = onChange
    }

    public var state: State { queue.sync { currentState } }

    public func start() {
        queue.async { [weak self] in
            guard let self, !self.isRunning else { return }
            self.isRunning = true
            self.arm()
        }
    }

    public func stop() {
        queue.sync {
            isRunning = false
            source?.cancel()
            source = nil
            directorySource?.cancel()
            directorySource = nil
            currentState = .stopped
        }
    }

    /// Opens the path and installs a DispatchSource, or watches for the path to appear. Must run on
    /// `queue`.
    private func arm() {
        guard isRunning, source == nil else { return }

        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else {
            // The file doesn't exist (deleted, or mid-save).
            fileWasMissing = true
            watchDirectory()
            return
        }

        directorySource?.cancel()
        directorySource = nil
        retryDelay = Self.initialRetryDelay

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .rename, .delete, .extend],
            queue: queue
        )

        source.setEventHandler { [weak self] in
            guard let self else { return }
            let flags = source.data
            self.onChange()

            // The inode behind our descriptor is gone; re-open the path.
            if flags.contains(.rename) || flags.contains(.delete) {
                self.source?.cancel()
                self.source = nil
                self.queue.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.arm() }
            }
        }

        source.setCancelHandler {
            close(descriptor)
        }

        self.source = source
        currentState = .watchingFile
        source.resume()

        if fileWasMissing {
            fileWasMissing = false
            onChange()
        }
    }

    /// Watches the file's directory until the file appears. Must run on `queue`.
    private func watchDirectory() {
        guard directorySource == nil else { return }
        let directory = url.deletingLastPathComponent()
        let descriptor = open(directory.path, O_EVTONLY)
        guard descriptor >= 0 else {
            retryLater()
            return
        }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .rename, .delete],
            queue: queue
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            // The directory itself went away: drop it and look again (which backs off).
            if source.data.contains(.rename) || source.data.contains(.delete) {
                self.directorySource?.cancel()
                self.directorySource = nil
            }
            self.arm()
        }
        source.setCancelHandler {
            close(descriptor)
        }
        directorySource = source
        currentState = .watchingDirectory
        source.resume()

        // The file may have been created between the failed open and this watch starting.
        arm()
    }

    private func retryLater() {
        currentState = .waitingForDirectory
        guard !retryPending else { return }
        retryPending = true
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, Self.maxRetryDelay)
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.retryPending = false
            self.arm()
        }
    }

    deinit {
        source?.cancel()
        directorySource?.cancel()
    }
}
