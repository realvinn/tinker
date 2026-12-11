import Foundation

/// "This toy's state changed": the one non-polling way a toy tells the Touch Bar widgets that
/// show it. A toy posts when something a widget draws has changed (the default output, the
/// microphone mute, a Keep Awake session, a dictation phase, an app's volume); a widget observes
/// only while it runs. Nothing is retained: the notification carries a toy id, never the toy, so
/// a widget can't keep a switched-off toy alive and `ToyManager.onLeak` stays silent.
///
/// Always posted and delivered on the main thread.
enum ToyWidgetSignal {
    private static let name = Notification.Name("dev.tinker.toyWidgetStateChanged")
    private static let toyKey = "toy"

    /// Tells every widget showing `toyID` that it should redraw. Cheap when none is listening.
    static func post(_ toyID: String) {
        NotificationCenter.default.post(name: name, object: nil, userInfo: [toyKey: toyID])
    }

    /// Calls `handler` on main for each post about `toyID`. Remove the returned token with
    /// `stopObserving` (a widget does so when it suspends or is torn down).
    static func observe(_ toyID: String, handler: @escaping @MainActor () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
            guard note.userInfo?[toyKey] as? String == toyID else { return }
            MainActor.assumeIsolated { handler() }
        }
    }

    /// Calls `handler` on main for each post about any toy (the Tinker panel, which shows many).
    static func observeAll(handler: @escaping @MainActor (_ toyID: String) -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
            guard let id = note.userInfo?[toyKey] as? String else { return }
            MainActor.assumeIsolated { handler(id) }
        }
    }

    static func stopObserving(_ token: NSObjectProtocol?) {
        if let token { NotificationCenter.default.removeObserver(token) }
    }
}
