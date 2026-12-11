import Foundation
import Testing
@testable import TinkerCore

// MARK: - Brightness

@Test func brightnessHUDShowsTheSunAtAnyPositiveLevel() {
    let hud = TouchBarHUD.brightness(level: 0.5)
    #expect(hud.symbol == "sun.max.fill")
    #expect(hud.title == "Brightness")
    #expect(hud.subtitle == nil)
    #expect(hud.level == 0.5)
}

@Test func brightnessHUDShowsTheDimSunAtZero() {
    let hud = TouchBarHUD.brightness(level: 0)
    #expect(hud.symbol == "sun.min.fill")
    #expect(hud.level == 0)
}

@Test func brightnessHUDNamesTheBuiltInPanelWhenAnotherDisplayIsConnected() {
    #expect(TouchBarHUD.brightness(level: 0.5, otherDisplays: true).subtitle == "Built-in Display")
    #expect(TouchBarHUD.brightness(level: 0.5, otherDisplays: false).subtitle == nil)
}

@Test func brightnessHUDClampsToTheBar() {
    #expect(TouchBarHUD.brightness(level: -1).level == 0)
    #expect(TouchBarHUD.brightness(level: 2).level == 1)
    #expect(TouchBarHUD.brightness(level: -1).symbol == "sun.min.fill")
}

// MARK: - Keyboard brightness

@Test func keyboardBrightnessHUDShowsTheLitGlyphAtAnyPositiveLevel() {
    let hud = TouchBarHUD.keyboardBrightness(level: 0.25)
    #expect(hud.symbol == "light.max")
    #expect(hud.title == "Keyboard Brightness")
    #expect(hud.subtitle == nil)
    #expect(hud.level == 0.25)
}

@Test func keyboardBrightnessHUDShowsTheDimGlyphAtZero() {
    let hud = TouchBarHUD.keyboardBrightness(level: 0)
    #expect(hud.symbol == "light.min")
    #expect(hud.level == 0)
}

@Test func keyboardBrightnessHUDClampsToTheBar() {
    #expect(TouchBarHUD.keyboardBrightness(level: -1).level == 0)
    #expect(TouchBarHUD.keyboardBrightness(level: 2).level == 1)
}

// MARK: - Volume

@Test func volumeHUDSpeakerFollowsTheLevel() {
    #expect(TouchBarHUD.volume(level: 0, muted: false, deviceName: "x").symbol == "speaker.fill")
    #expect(TouchBarHUD.volume(level: 0.2, muted: false, deviceName: "x").symbol == "speaker.wave.1.fill")
    #expect(TouchBarHUD.volume(level: 0.5, muted: false, deviceName: "x").symbol == "speaker.wave.2.fill")
    #expect(TouchBarHUD.volume(level: 0.8, muted: false, deviceName: "x").symbol == "speaker.wave.3.fill")
}

@Test func volumeHUDShowsTheDeviceNameAndLevel() {
    let hud = TouchBarHUD.volume(level: 0.75, muted: false, deviceName: "MacBook Pro Speakers")
    #expect(hud.title == "Volume")
    #expect(hud.subtitle == "MacBook Pro Speakers")
    #expect(hud.level == 0.75)
}

@Test func volumeHUDClampsToTheBar() {
    #expect(TouchBarHUD.volume(level: -1, muted: false, deviceName: "x").level == 0)
    #expect(TouchBarHUD.volume(level: 2, muted: false, deviceName: "x").level == 1)
}

@Test func volumeHUDShowsMutedOverAnEmptyBarRegardlessOfTheSavedLevel() {
    let hud = TouchBarHUD.volume(level: 0.8, muted: true, deviceName: "AirPods Pro")
    #expect(hud.symbol == "speaker.slash.fill")
    #expect(hud.subtitle == "AirPods Pro · Muted")
    #expect(hud.level == 0)
}

@Test func volumeHUDSaysWhenADeviceHasNoVolumeControl() {
    let hud = TouchBarHUD.volume(level: nil, muted: false, deviceName: "DisplayPort")
    #expect(hud.symbol == "speaker.slash")
    #expect(hud.subtitle == "DisplayPort has no volume control")
    #expect(hud.level == nil)
}

// MARK: - Equatable

@Test func hudsWithTheSameFieldsAreEqual() {
    #expect(TouchBarHUD.brightness(level: 0.5) == TouchBarHUD.brightness(level: 0.5))
    #expect(TouchBarHUD.brightness(level: 0.5) != TouchBarHUD.brightness(level: 0.6))
    #expect(TouchBarHUD.volume(level: 0.5, muted: false, deviceName: "x")
            != TouchBarHUD.volume(level: 0.5, muted: true, deviceName: "x"))
}
