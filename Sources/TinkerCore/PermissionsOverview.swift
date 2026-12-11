import Foundation

/// What the Permissions page says about a permission. TCC only answers "allowed" or "not" for
/// Accessibility and Screen Recording, so `.notAllowed` covers both "refused" and "never asked"
/// there; System Audio Recording and Automation can also say `.notAsked`.
public enum PermissionStatus: Equatable, Sendable {
    /// Not read yet: the page looks it up off the main thread when it appears.
    case checking
    case allowed
    case notAllowed
    /// Never answered. The first use asks.
    case notAsked

    /// System Audio Recording has no up-front request (the first tap start prompts), so "unknown"
    /// is shown as not asked rather than as a refusal.
    public init(_ access: AudioCaptureAccess) {
        switch access {
        case .granted: self = .allowed
        case .denied: self = .notAllowed
        case .unknown: self = .notAsked
        }
    }
}

/// Whether Tinker may send Apple Events to one app, as `AEDeterminePermissionToAutomateTarget`
/// answers without prompting. TCC answers only for a running target; for one that isn't running it
/// says `procNotFound` whatever the setting (measured on macOS 27.0).
public enum AutomationStatus: Equatable, Sendable {
    case checking
    case allowed
    case denied
    case notAsked
    /// The app isn't running, so macOS won't say.
    case notRunning
    /// Any other result, kept for the log.
    case unknown(Int32)

    /// Maps the call's OSStatus: `noErr`, `errAEEventNotPermitted` (-1743),
    /// `errAEEventWouldRequireUserConsent` (-1744) and `procNotFound` (-600).
    public init(determineResult status: Int32) {
        switch status {
        case 0: self = .allowed
        case -1743: self = .denied
        case -1744: self = .notAsked
        case -600: self = .notRunning
        default: self = .unknown(status)
        }
    }
}

/// A toy that uses a permission, and whether it is switched on.
public struct PermissionUse: Equatable, Sendable {
    public let toyID: String
    public let name: String
    public let isOn: Bool

    public init(toyID: String, name: String, isOn: Bool) {
        self.toyID = toyID; self.name = name; self.isOn = isOn
    }
}

/// The Permissions page's decisions, apart from TCC and SwiftUI so they can be tested.
public enum PermissionsOverview {
    /// The toys whose descriptors declare `permission`, plus the `also` ids (a toy that can use it
    /// without needing it to run, such as the Touch Bar's visualizer and System Audio Recording),
    /// in the order of `descriptors` (the page passes the sidebar's).
    public static func uses(of permission: Permission, also: Set<String> = [], in descriptors: [ToyDescriptor],
                            isOn: (String) -> Bool) -> [PermissionUse] {
        descriptors.filter { $0.permissionRequirements.contains(permission) || also.contains($0.id) }
            .map { PermissionUse(toyID: $0.id, name: $0.metadata.name, isOn: isOn($0.id)) }
    }

    /// The toys among `toyIDs` (for a permission no descriptor declares, such as Automation), in
    /// the order of `descriptors`. Ids that aren't registered are skipped.
    public static func uses(ofToys toyIDs: Set<String>, in descriptors: [ToyDescriptor],
                            isOn: (String) -> Bool) -> [PermissionUse] {
        descriptors.filter { toyIDs.contains($0.id) }
            .map { PermissionUse(toyID: $0.id, name: $0.metadata.name, isOn: isOn($0.id)) }
    }

    /// The toys that are on but can't do their job with `status`: only a refusal blocks. Not
    /// asked yet isn't blocking, since the toy's first use asks; neither is a status still loading.
    public static func blocked(_ uses: [PermissionUse], status: PermissionStatus) -> [PermissionUse] {
        status == .notAllowed ? uses.filter(\.isOn) : []
    }

    /// "Always On Top, Touch Bar and Auto Clicker (off)": every user, off ones marked. Empty for
    /// none. English like the rest of Tinker's text, so it reads the same on any region setting.
    public static func usedBySummary(_ uses: [PermissionUse]) -> String {
        let names = uses.map { $0.isOn ? $0.name : "\($0.name) (off)" }
        guard let last = names.last else { return "" }
        return names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " and " + last
    }
}

/// What the HUD says when something a person just asked for needs a permission Tinker lacks. One
/// wording for every toy, so the same missing permission never reads two ways (Window Layout said
/// "Accessibility Needed" where Quick Actions said "Needs Accessibility").
public struct PermissionNotice: Equatable, Sendable {
    public let symbol: String
    public let title: String
    public let subtitle: String

    public init(symbol: String, title: String, subtitle: String) {
        self.symbol = symbol; self.title = title; self.subtitle = subtitle
    }

    /// Posting keys or reaching another app's windows needs Accessibility. `action` is a short
    /// lower-case verb phrase ("arrange windows", "paste as plain text"): the HUD's second line
    /// has no room for more.
    public static func accessibilityNeeded(for action: String) -> PermissionNotice {
        PermissionNotice(symbol: "accessibility", title: "Needs Accessibility", subtitle: "Allow Tinker to \(action)")
    }

    /// Reading what is on screen (a screenshot, the pixels of a window) needs Screen Recording.
    public static func screenRecordingNeeded(for action: String) -> PermissionNotice {
        PermissionNotice(symbol: "rectangle.dashed.badge.record", title: "Needs Screen Recording",
                         subtitle: "Allow Tinker to \(action)")
    }

    /// An AppleScript to System Events or Finder fails silently once Automation is denied.
    public static func automationNeeded(for action: String) -> PermissionNotice {
        PermissionNotice(symbol: "exclamationmark.triangle", title: "Needs Automation", subtitle: "Allow Tinker to \(action)")
    }

    /// Tinker put text on the clipboard but could not press ⌘V for you, because Accessibility is
    /// off: Clipboard History's pick, and what Dictation heard. (⌘V is the system's key, not a
    /// Tinker shortcut, so it is fine to name.)
    public static let copiedInstead = PermissionNotice(symbol: "doc.on.clipboard", title: "Copied",
                                                       subtitle: "Press ⌘V to paste")
}
