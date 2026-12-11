import Foundation
import TouchBarCore

private func parse(_ json: String) throws -> [Item] {
    try parseConfig(Data(json.utf8))
}

func runConfigParsingTests() {
    suite("ConfigParser")

    // Root shape
    expect((try? parse(#"{"items":[]}"#))?.isEmpty == true, "empty items array parses to []")

    do {
        _ = try parse("[]")
        expect(false, "bare array root throws")
    } catch let error as ConfigError {
        if case .wrongRootShape = error { expect(true, "bare array root throws wrongRootShape") }
        else { expect(false, "bare array root throws wrongRootShape", "got \(error)") }
    } catch {
        expect(false, "bare array root throws wrongRootShape", "got \(error)")
    }

    do {
        _ = try parse("{ this is not json")
        expect(false, "malformed json throws")
    } catch let error as ConfigError {
        if case .malformed = error { expect(true, "malformed json throws .malformed") }
        else { expect(false, "malformed json throws .malformed", "got \(error)") }
    } catch {
        expect(false, "malformed json throws .malformed", "got \(error)")
    }

    // Item types
    expect((try? parse(#"{"items":[{"type":"escape"}]}"#))?.first?.type == .escape, "escape parses")
    expect((try? parse(#"{"items":[{"type":"battery"}]}"#))?.first?.type == .battery, "battery parses")
    expect((try? parse(#"{"items":[{"type":"volumeSlider"}]}"#))?.first?.type == .volumeSlider, "volumeSlider parses")
    expect((try? parse(#"{"items":[{"type":"mediaControls"}]}"#))?.first?.type == .mediaControls, "mediaControls parses")
    expect((try? parse(#"{"items":[{"type":"button","title":"hi"}]}"#))?.first?.type == .button(title: "hi"), "button parses title")
    expect((try? parse(#"{"items":[{"type":"clock","format":"HH:mm"}]}"#))?.first?.type == .clock(format: "HH:mm"), "clock parses format")
    expect((try? parse(#"{"items":[{"type":"clock"}]}"#))?.first?.type == .clock(format: "HH:mm"), "clock format defaults to HH:mm")
    expect((try? parse(#"{"items":[{"type":"spacer","size":"large"}]}"#))?.first?.type == .spacer(size: .large), "spacer parses size")
    expect((try? parse(#"{"items":[{"type":"spacer"}]}"#))?.first?.type == .spacer(size: .small), "spacer size defaults to small")
    expect((try? parse(#"{"items":[{"type":"shellButton","script":"echo hi","interval":30}]}"#))?.first?.type
            == .shellButton(script: .inline("echo hi"), interval: 30), "shellButton parses inline script + interval")
    expect((try? parse(#"{"items":[{"type":"shellButton","file":"/tmp/x.sh"}]}"#))?.first?.type
            == .shellButton(script: .file("/tmp/x.sh"), interval: 60), "shellButton parses file + default interval 60")

    // albumArt: sourcePin + swapGesture
    let art = try? parse(#"{"items":[{"type":"albumArt","sourcePin":"sticky","swapGesture":"swipe"}]}"#)
    if case .albumArt(let pin, let swap) = art?.first?.type {
        expect(pin == .sticky, "albumArt sourcePin parses")
        expect(swap == .swipe, "albumArt swapGesture parses")
    } else { expect(false, "expected albumArt", "got \(String(describing: art?.first?.type))") }

    let artDefault = try? parse(#"{"items":[{"type":"albumArt"}]}"#)
    if case .albumArt(let pin, let swap) = artDefault?.first?.type {
        expect(pin == .nudge, "albumArt sourcePin defaults to nudge")
        expect(swap == .tap, "albumArt swapGesture defaults to tap")
    } else { expect(false, "expected albumArt default", "got \(String(describing: artDefault?.first?.type))") }

    // Unknown item type degrades, never throws
    expect((try? parse(#"{"items":[{"type":"nonsense"}]}"#))?.first?.type == .unknown("nonsense"), "unknown item type -> .unknown")
    expect((try? parse(#"{"items":[{"type":"nonsense"},{"type":"escape"}]}"#))?.count == 2, "unknown item does not drop siblings")

    // General parameters
    // Note the ## delimiters: a plain #"…"# raw string would terminate at the "# in "#ff0000".
    let general = try? parse(##"{"items":[{"type":"battery","align":"right","width":80,"background":"#ff0000"}]}"##)
    expect(general?.first?.align == .right, "align parses")
    expect(general?.first?.width == 80, "width parses")
    expect(general?.first?.background == "#ff0000", "background parses")
    expect((try? parse(#"{"items":[{"type":"battery"}]}"#))?.first?.align == .center, "align defaults to center")
    expect((try? parse(#"{"items":[{"type":"battery"}]}"#))?.first?.width == nil, "width defaults to nil")

    // Actions
    expect((try? parse(#"{"items":[{"type":"button","title":"p","tap":{"type":"hidKey","key":"playPause"}}]}"#))?.first?.tap
            == .hidKey(.playPause), "hidKey action parses")
    expect((try? parse(#"{"items":[{"type":"button","title":"e","tap":{"type":"keyPress","keyCode":53}}]}"#))?.first?.tap
            == .keyPress(keyCode: 53, modifiers: []), "keyPress action parses, modifiers default []")
    expect((try? parse(#"{"items":[{"type":"button","title":"e","tap":{"type":"keyPress","keyCode":8,"modifiers":["command","shift"]}}]}"#))?.first?.tap
            == .keyPress(keyCode: 8, modifiers: [.command, .shift]), "keyPress parses modifiers")
    expect((try? parse(#"{"items":[{"type":"button","title":"s","tap":{"type":"shellScript","script":"ls"}}]}"#))?.first?.tap
            == .shellScript(.inline("ls")), "shellScript action parses inline")
    expect((try? parse(#"{"items":[{"type":"button","title":"s","tap":{"type":"appleScript","file":"/tmp/a.scpt"}}]}"#))?.first?.tap
            == .appleScript(.file("/tmp/a.scpt")), "appleScript action parses file")
    expect((try? parse(#"{"items":[{"type":"button","title":"u","tap":{"type":"openUrl","url":"https://x.com"}}]}"#))?.first?.tap
            == .openUrl("https://x.com"), "openUrl action parses")
    expect((try? parse(#"{"items":[{"type":"button","title":"a","tap":{"type":"openApp","bundleId":"com.apple.Safari"}}]}"#))?.first?.tap
            == .openApp(.bundleId("com.apple.Safari")), "openApp action parses bundleId")
    expect((try? parse(#"{"items":[{"type":"button","title":"a","tap":{"type":"toggleApp","bundleId":"com.apple.Terminal"}}]}"#))?.first?.tap
            == .toggleApp(.bundleId("com.apple.Terminal")), "toggleApp action parses bundleId")
    expect((try? parse(#"{"items":[{"type":"button","title":"a","tap":{"type":"toggleApp","path":"/Applications/Claude.app"}}]}"#))?.first?.tap
            == .toggleApp(.path("/Applications/Claude.app")), "toggleApp action parses path")
    expect((try? parse(#"{"items":[{"type":"button","title":"l","longTap":{"type":"hidKey","key":"mute"}}]}"#))?.first?.longTap
            == .hidKey(.mute), "longTap action parses")
    expect((try? parse(#"{"items":[{"type":"button","title":"x","tap":{"type":"bogus"}}]}"#))?.first?.tap
            == .unknown("bogus"), "unknown action type -> .unknown")
    expect((try? parse(#"{"items":[{"type":"button","title":"x"}]}"#))?.first?.tap == nil, "absent tap -> nil")

    // Invalid enum values degrade instead of failing the whole config
    expect((try? parse(#"{"items":[{"type":"button","title":"x","tap":{"type":"hidKey","key":"bogus"}}]}"#))?.first?.tap
            == .unknown("hidKey(bogus)"), "invalid hidKey name -> .unknown, config still parses")
    expect((try? parse(#"{"items":[{"type":"battery","align":"middle"}]}"#))?.first?.align == .center,
           "invalid align -> center, config still parses")
    expect((try? parse(#"{"items":[{"type":"spacer","size":"huge"}]}"#))?.first?.type == .spacer(size: .small),
           "invalid spacer size -> small, config still parses")
    expect((try? parse(#"{"items":[{"type":"button","title":"x","tap":{"type":"keyPress","keyCode":53,"modifiers":["command","bogus"]}}]}"#))?.first?.tap
            == .keyPress(keyCode: 53, modifiers: [.command]), "invalid modifier dropped, valid ones kept")

    // HID key codes match ev_keymap.h
    expect(HIDKey.volumeUp.code == 0, "volumeUp == NX_KEYTYPE_SOUND_UP (0)")
    expect(HIDKey.volumeDown.code == 1, "volumeDown == NX_KEYTYPE_SOUND_DOWN (1)")
    expect(HIDKey.brightnessUp.code == 2, "brightnessUp == 2")
    expect(HIDKey.brightnessDown.code == 3, "brightnessDown == 3")
    expect(HIDKey.mute.code == 7, "mute == 7")
    expect(HIDKey.playPause.code == 16, "playPause == NX_KEYTYPE_PLAY (16)")
    expect(HIDKey.next.code == 17, "next == 17")
    expect(HIDKey.previous.code == 18, "previous == 18")
    expect(HIDKey.illuminationUp.code == 21, "illuminationUp == 21")
    expect(HIDKey.illuminationDown.code == 22, "illuminationDown == 22")

    suite("requiresAccessibility")

    // A bar of brightness/media/volume buttons must NOT trigger the permission prompt.
    expect(requiresAccessibility([
        Item(type: .button(title: "☀︎−"), tap: .hidKey(.brightnessDown)),
        Item(type: .mediaControls),
        Item(type: .volumeSlider),
        Item(type: .clock(format: "HH:mm")),
        Item(type: .battery),
        Item(type: .button(title: "s"), tap: .shellScript(.inline("ls"))),
        Item(type: .button(title: "a"), tap: .appleScript(.inline("beep"))),
        Item(type: .button(title: "u"), tap: .openUrl("https://x.com")),
    ]) == false, "hidKey/shell/applescript/openUrl bar does not need Accessibility")

    expect(requiresAccessibility([]) == false, "an empty bar does not need Accessibility")

    expect(requiresAccessibility([Item(type: .escape)]),
           "the escape widget needs Accessibility (posts keycode 53 via CGEvent)")
    expect(requiresAccessibility([Item(type: .button(title: "k"), tap: .keyPress(keyCode: 8, modifiers: []))]),
           "a keyPress tap needs Accessibility")
    expect(requiresAccessibility([Item(type: .button(title: "k"), longTap: .keyPress(keyCode: 8, modifiers: []))]),
           "a keyPress longTap needs Accessibility")
    expect(requiresAccessibility([Item(type: .battery), Item(type: .escape)]),
           "one keyPress item anywhere in the bar is enough")

    suite("ConfigParser")

    // Spacer sizing
    expect(SpacerSize.small.points == 16, "small spacer == 16pt")
    expect(SpacerSize.large.points == 36, "large spacer == 36pt")
    expect(SpacerSize.flexible.points == 0, "flexible spacer == 0pt")
}
