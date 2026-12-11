import Foundation

// Per-App Audio's shortcuts, the pure part: what a press does to the front app's saved settings,
// and what the HUD shows afterwards. The app finds the front app's settings key, applies the
// result (model, engine, mixer row) and draws the HUD.

/// A Per-App Audio shortcut that acts on the front app. The raw value is the shortcut's id in the
/// toy's descriptor.
public enum AppAudioShortcut: String, CaseIterable, Sendable {
    case volumeUp = "volume-up"
    case volumeDown = "volume-down"
    case toggleMute = "mute"
    /// The mute key's toggle, but a mute it starts ends by itself (`timedChoice`): for a call, or a
    /// video that won't stop.
    case timedMute = "mute-timed"

    /// 10% a press, landing on the 10% marks (so a press never skips 100%).
    public static let stepsPerUnit: Float = 10

    /// How long a mute this press starts lasts: 15 minutes (the row menu's shortest, so a
    /// forgotten one ends soonest) for `timedMute`; nil for a mute that stays.
    public var timedChoice: TimedMuteChoice? {
        self == .timedMute ? .fifteenMinutes : nil
    }

    /// The settings after one press. Unchanged for a skipped app (nothing controls it), at either
    /// end of 0–200%, and for "down" on a muted app: it is already silent, as with the mixer's bar.
    public func apply(to settings: AppAudioSettings) -> AppAudioSettings {
        guard !settings.bypassed else { return settings }
        var next = settings
        let volume = settings.clampedVolume
        switch self {
        case .volumeUp:
            if settings.muted {
                // The mixer bar's rule: raising a muted app unmutes it at its own level, at least
                // one step up from silence so the press is heard.
                next.muted = false
                next.volume = max(volume, 1 / Self.stepsPerUnit)
            } else {
                next.volume = VolumeScale.app.stepped(volume, up: true, stepsPerUnit: Self.stepsPerUnit)
            }
        case .volumeDown:
            guard !settings.muted else { return settings }
            next.volume = VolumeScale.app.stepped(volume, up: false, stepsPerUnit: Self.stepsPerUnit)
        case .toggleMute, .timedMute:
            next.muted.toggle()
        }
        return next
    }
}

/// What the HUD shows after a Per-App Audio shortcut: the app's name, a speaker for its level, and
/// the level on a 0–200% bar with 100% marked (`GlassHUD`'s boost track). A muted app shows the
/// crossed-out speaker over an empty bar; a skipped app says so, with no bar.
public struct AppAudioHUD: Equatable, Sendable {
    public let symbol: String
    public let title: String
    public let subtitle: String?
    /// On a 0…`maxLevel` bar; nil for no bar.
    public let level: Double?

    /// The bar's end: an app's volume goes to 200%.
    public static let maxLevel = Double(AppAudioSettings.volumeRange.upperBound)

    public init(symbol: String, title: String, subtitle: String?, level: Double?) {
        self.symbol = symbol; self.title = title; self.subtitle = subtitle; self.level = level
    }

    /// `name`'s settings after the press. `mutedUntil` says when a timed mute ends
    /// (`TimedMuteEnd.text`, "Muted until 3:45 PM"), in place of "Muted".
    public init(name: String, settings: AppAudioSettings, mutedUntil: String? = nil) {
        if settings.bypassed {
            // Short enough for the capsule; the mixer row and Settings say more.
            self.init(symbol: "speaker.badge.exclamationmark.fill", title: name,
                      subtitle: "Never controlled", level: nil)
        } else if settings.muted {
            self.init(symbol: "speaker.slash.fill", title: name, subtitle: mutedUntil ?? "Muted", level: 0)
        } else {
            let volume = settings.clampedVolume
            self.init(symbol: Self.speaker(volume), title: name,
                      subtitle: "Volume \(VolumeScale.percent(volume))%", level: Double(volume))
        }
    }

    /// Nothing to act on: no app in front, or only Tinker, whose own sounds aren't controlled.
    public static let noApp = AppAudioHUD(symbol: "speaker.slash", title: "No App in Front", subtitle: nil,
                                          level: nil)

    /// The speaker for a level: waves by thirds of 100%, none at silence.
    static func speaker(_ volume: Float) -> String {
        switch volume {
        case ...0: return "speaker.fill"
        case ...(1 / 3): return "speaker.wave.1.fill"
        case ...(2 / 3): return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }
}
