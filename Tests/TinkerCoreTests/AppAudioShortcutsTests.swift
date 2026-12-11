import Foundation
import Testing
@testable import TinkerCore

private func press(_ shortcut: AppAudioShortcut, _ settings: AppAudioSettings) -> AppAudioSettings {
    shortcut.apply(to: settings)
}

private func volume(_ v: Float, muted: Bool = false) -> AppAudioSettings {
    AppAudioSettings(volume: v, muted: muted)
}

// MARK: - Step and clamp

@Test func volumeShortcutsStepTenPercent() {
    #expect(press(.volumeUp, volume(0.5)).volume == 0.6)
    #expect(press(.volumeDown, volume(0.5)).volume == 0.4)
    #expect(press(.volumeUp, volume(1)).volume == 1.1)
    #expect(press(.volumeDown, volume(1.5)).volume == 1.4)
}

@Test func aLevelBetweenMarksStepsToTheNextMarkSoNoPressSkipsUnity() {
    // 95% (a drag, or the mixer's 5% steps) goes to 100%, not 105%.
    #expect(press(.volumeUp, volume(0.95)).volume == 1)
    #expect(press(.volumeDown, volume(1.05)).volume == 1)
    #expect(press(.volumeUp, volume(0.33)).volume == 0.4)
    #expect(press(.volumeDown, volume(0.37)).volume == 0.3)
    // Float noise around a mark still counts as the mark.
    #expect(press(.volumeUp, volume(0.3 + 1e-6)).volume == 0.4)
    #expect(press(.volumeDown, volume(0.3 - 1e-6)).volume == 0.2)
}

@Test func tenPressesUpFromSilenceReachExactlyUnityAndTenMoreReachTheBoostCeiling() {
    var settings = volume(0)
    for _ in 0..<10 { settings = press(.volumeUp, settings) }
    #expect(settings.volume == 1)
    #expect(settings.isUnity)
    for _ in 0..<10 { settings = press(.volumeUp, settings) }
    #expect(settings.volume == 2)
}

@Test func volumeShortcutsClampToTheBar() {
    #expect(press(.volumeUp, volume(2)).volume == 2)
    #expect(press(.volumeUp, volume(1.95)).volume == 2)
    #expect(press(.volumeDown, volume(0)).volume == 0)
    #expect(press(.volumeDown, volume(0.05)).volume == 0)
    // Out-of-range saved values (older builds, hand edits) are clamped first.
    #expect(press(.volumeUp, volume(7)).volume == 2)
    #expect(press(.volumeDown, volume(-1)).volume == 0)
    #expect(press(.volumeDown, volume(.nan)).volume == 0.9)
}

@Test func downToSilenceDoesNotMute() {
    let settings = press(.volumeDown, volume(0.1))
    #expect(settings.volume == 0)
    #expect(!settings.muted)
}

// MARK: - Mute

@Test func muteShortcutTogglesAndKeepsTheLevel() {
    let muted = press(.toggleMute, volume(0.7))
    #expect(muted == volume(0.7, muted: true))
    #expect(press(.toggleMute, muted) == volume(0.7))
}

@Test func raisingAMutedAppUnmutesItAtItsOwnLevel() {
    // The mixer bar's rule: unmute where it was, rather than one step louder.
    #expect(press(.volumeUp, volume(0.7, muted: true)) == volume(0.7))
    // Muted at zero: one step up, or the press would unmute to silence.
    #expect(press(.volumeUp, volume(0, muted: true)) == volume(0.1))
}

@Test func timedMuteShortcutTogglesLikeTheMuteKeyAndMutesForFifteenMinutes() {
    let muted = press(.timedMute, volume(0.7))
    #expect(muted == volume(0.7, muted: true))
    // Pressed again, it unmutes (ending the timer), as the mute key would.
    #expect(press(.timedMute, muted) == volume(0.7))
    #expect(AppAudioShortcut.timedMute.timedChoice == .fifteenMinutes)
    for shortcut: AppAudioShortcut in [.volumeUp, .volumeDown, .toggleMute] {
        #expect(shortcut.timedChoice == nil)
    }
}

@Test func loweringAMutedAppChangesNothing() {
    #expect(press(.volumeDown, volume(0.7, muted: true)) == volume(0.7, muted: true))
}

@Test func shortcutsLeaveASkippedAppAlone() {
    let skipped = AppAudioSettings(volume: 0.5, muted: false, outputDeviceUID: "jbl", bypassed: true)
    for shortcut in AppAudioShortcut.allCases {
        #expect(press(shortcut, skipped) == skipped)
    }
}

@Test func shortcutsKeepTheRoute() {
    let routed = AppAudioSettings(volume: 1, muted: false, outputDeviceUID: "jbl")
    for shortcut in AppAudioShortcut.allCases {
        #expect(press(shortcut, routed).outputDeviceUID == "jbl")
    }
}

@Test func shortcutIDsAreStable() {
    // Saved bindings live under these ids (`toy.per-app-audio.shortcut.<id>`).
    #expect(AppAudioShortcut.allCases.map(\.rawValue) == ["volume-up", "volume-down", "mute", "mute-timed"])
}

// MARK: - HUD

@Test func hudShowsTheLevelOnTheBoostTrack() {
    let hud = AppAudioHUD(name: "Spotify", settings: volume(1.5))
    #expect(hud.title == "Spotify")
    #expect(hud.subtitle == "Volume 150%")
    #expect(hud.level == 1.5)
    #expect(AppAudioHUD.maxLevel == 2)
    #expect(hud.symbol == "speaker.wave.3.fill")
    // GlassHUD's bar: a tick at 100% and the fill past it drawn as boost.
    let bar = HUDLevel(hud.level, maxLevel: AppAudioHUD.maxLevel)
    #expect(bar?.unityFraction == 0.5)
    #expect(bar?.isBoosted == true)
}

@Test func hudSpeakerFollowsTheLevel() {
    #expect(AppAudioHUD(name: "a", settings: volume(0)).symbol == "speaker.fill")
    #expect(AppAudioHUD(name: "a", settings: volume(0.2)).symbol == "speaker.wave.1.fill")
    #expect(AppAudioHUD(name: "a", settings: volume(0.5)).symbol == "speaker.wave.2.fill")
    #expect(AppAudioHUD(name: "a", settings: volume(0.8)).symbol == "speaker.wave.3.fill")
}

@Test func hudShowsAMutedAppAsMutedOverAnEmptyBar() {
    let hud = AppAudioHUD(name: "Spotify", settings: volume(0.8, muted: true))
    #expect(hud.symbol == "speaker.slash.fill")
    #expect(hud.subtitle == "Muted")
    #expect(hud.level == 0)
}

@Test func hudSaysWhenATimedMuteEnds() {
    let hud = AppAudioHUD(name: "Safari", settings: volume(0.8, muted: true), mutedUntil: "Muted until 3:45 PM")
    #expect(hud.symbol == "speaker.slash.fill")
    #expect(hud.subtitle == "Muted until 3:45 PM")
    #expect(hud.level == 0)
    // Only a muted app says so: an unmute shows the level.
    #expect(AppAudioHUD(name: "Safari", settings: volume(0.8), mutedUntil: "Muted until 3:45 PM").subtitle
            == "Volume 80%")
}

@Test func hudSaysASkippedAppIsNotControlled() {
    let hud = AppAudioHUD(name: "Zoom", settings: AppAudioSettings(bypassed: true))
    #expect(hud.title == "Zoom")
    #expect(hud.level == nil)
    #expect(hud.subtitle == "Never controlled")
}
