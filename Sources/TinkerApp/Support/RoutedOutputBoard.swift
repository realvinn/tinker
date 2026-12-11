import Foundation
import TinkerCore

/// What Per-App Audio tells the speaker guard (Sound Devices) without either toy holding the
/// other: which output devices apps are routed to, and whether each app's audio is landing there
/// right now. Per-App Audio publishes it, Sound Devices reads it; with either toy off nothing
/// breaks (an unread board is an array in memory, an empty one means no routes).
///
/// Why a board and not a call: the guard has to act the moment a routed device leaves the device
/// list, which Sound Devices already hears at once on its own queue. Per-App Audio hears the same
/// change too, but only after its 200 ms coalescing window and a tap build, and by then the audio
/// is landing on the speakers. So the guard has to know *beforehand* which devices are routes; it
/// asks the board when its own listener fires, and Per-App Audio never has to be waited for.
///
/// Thread-safe: published from the audio engine's queue, read and observed from Sound Devices'.
final class RoutedOutputBoard: @unchecked Sendable {
    static let shared = RoutedOutputBoard()

    private let lock = NSLock()
    private var routes: [UnplugGuard.RoutedOutput] = []
    private var observers: [Int: () -> Void] = [:]
    private var nextObserver = 0

    /// The routes as last published (empty when Per-App Audio is off).
    var current: [UnplugGuard.RoutedOutput] {
        lock.lock(); defer { lock.unlock() }
        return routes
    }

    /// Replaces the routes. Observers hear of it only when something differs, so Per-App Audio can
    /// publish after every batch of changes without waking anyone for nothing. Handlers run on the
    /// publishing thread, outside the lock.
    func publish(_ next: [UnplugGuard.RoutedOutput]) {
        let ordered = next.sorted { $0.token < $1.token }
        lock.lock()
        guard ordered != routes else { lock.unlock(); return }
        routes = ordered
        let handlers = Array(observers.values)
        lock.unlock()
        for handler in handlers { handler() }
    }

    /// Calls `handler` after the routes change, until the handle is cancelled or dropped.
    func observe(_ handler: @escaping () -> Void) -> CancelHandle {
        lock.lock()
        nextObserver += 1
        let key = nextObserver
        observers[key] = handler
        lock.unlock()
        return CancelHandle { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.observers[key] = nil
            self.lock.unlock()
        }
    }
}
