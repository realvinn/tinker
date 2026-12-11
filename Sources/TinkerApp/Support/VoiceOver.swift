import AppKit

/// Saying something through VoiceOver that no focused element would: the HUD and Dictation's pill
/// are panels that never take focus, and the shortcut recorder's refusal lands in a footer nothing
/// moves the VoiceOver cursor to. One announcement call for all of them. Call it on the main thread.
enum VoiceOver {
    /// Check this before building a sentence only VoiceOver would hear.
    static var isOn: Bool { NSWorkspace.shared.isVoiceOverEnabled }

    /// Speaks `text` at high priority, when VoiceOver is on; otherwise nothing.
    static func announce(_ text: String) {
        guard isOn else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text,
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}
