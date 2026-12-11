import Foundation
import TouchBarCore

func runPanStepTests() {
    suite("PanStepper")

    var s = PanStepper(stepDistance: 10)
    s.begin(at: 100)
    expect(s.update(to: 105) == 0, "no step below threshold")     // anchor 100
    expect(s.update(to: 111) == 1, "one step right at +11 from anchor")  // anchor -> 110
    expect(s.update(to: 111) == 0, "no further step without more travel")
    expect(s.update(to: 130) == 2, "two steps at +20 more")       // 130-110=20 -> 2, anchor -> 130
    expect(s.update(to: 108) == -2, "two steps left going back")  // 108-130=-22 -> -2, anchor -> 110

    // Fractional travel is preserved across calls (no drift).
    var f = PanStepper(stepDistance: 10)
    f.begin(at: 0)
    expect(f.update(to: 7) == 0, "7 of 10 -> 0 steps")
    expect(f.update(to: 14) == 1, "then to 14 -> 1 step (crossed 10)")
    expect(f.update(to: 21) == 1, "then to 21 -> 1 step (crossed 20)")

    // Guards
    var g = PanStepper(stepDistance: 10)
    expect(g.update(to: 50) == 0, "update before begin -> 0")
    g.begin(at: 0)
    expect(g.update(to: .nan) == 0, "NaN position -> 0, no crash")
    expect(g.update(to: .infinity) == 0, "infinite position -> 0")
    g.end()
    expect(g.update(to: 100) == 0, "update after end -> 0")

    // A big jump yields many steps at once.
    var b = PanStepper(stepDistance: 8)
    b.begin(at: 0)
    expect(b.update(to: 80) == 10, "80/8 = 10 steps in one update")
}

func runGestureConfigTests() {
    suite("GestureConfig")

    let def = GestureConfig.default
    expect(def.oneFinger == .brightness, "1 finger defaults to brightness")
    expect(def.twoFinger == .volume, "2 fingers defaults to volume")
    expect(def.threeFinger == .keyboardBrightness, "3 fingers defaults to keyboard brightness")
    expect(def.target(forFingers: 1) == .brightness, "target(1)")
    expect(def.target(forFingers: 2) == .volume, "target(2)")
    expect(def.target(forFingers: 3) == .keyboardBrightness, "target(3)")
    expect(def.target(forFingers: 4) == .none, "target(4) -> none")
    expect(def.target(forFingers: 0) == .none, "target(0) -> none")

    // v1 config: no gestures block -> defaults, and back-compat parse.
    let v1 = try? parseBarConfig(Data(#"{"items":[{"type":"battery"}]}"#.utf8))
    expect(v1?.gestures == .default, "a v1 config with no gestures block uses defaults")
    expect(v1?.items.count == 1, "a v1 config still parses its items")
    expect((try? parseConfig(Data(#"{"items":[{"type":"battery"}]}"#.utf8)))?.count == 1,
           "parseConfig (items only) still works on a v1 config")

    // Custom gestures parse.
    let custom = try? parseBarConfig(Data(#"""
    {"items":[],"gestures":{"oneFinger":"volume","twoFinger":"brightness","threeFinger":"none"}}
    """#.utf8))
    expect(custom?.gestures.oneFinger == .volume, "custom oneFinger parses")
    expect(custom?.gestures.twoFinger == .brightness, "custom twoFinger parses")
    expect(custom?.gestures.threeFinger == GestureTarget.none, "custom threeFinger none parses")

    // Unknown target degrades to none, partial block keeps other defaults.
    let partial = try? parseBarConfig(Data(#"{"items":[],"gestures":{"oneFinger":"bogus"}}"#.utf8))
    expect(partial?.gestures.oneFinger == GestureTarget.none, "unknown target -> none")
    expect(partial?.gestures.twoFinger == .volume, "unspecified finger keeps its default")

    // Round-trip: a non-default gestures block survives encode -> parse.
    let cfg = BarConfig(items: [Item(type: .battery)],
                        gestures: GestureConfig(oneFinger: .none, twoFinger: .volume, threeFinger: .brightness))
    let roundTripped = (try? encodeBarConfig(cfg)).flatMap { try? parseBarConfig($0) }
    expect(roundTripped == cfg, "non-default gestures round-trip")

    // Default gestures are NOT written (keeps v1-style files clean).
    let defaultOut = String(decoding: (try? encodeBarConfig(BarConfig(items: [Item(type: .battery)]))) ?? Data(), as: UTF8.self)
    expect(!defaultOut.contains("gestures"), "default gestures block is omitted from output", defaultOut)
}

func runNowPlayingTests() {
    suite("NowPlaying")

    let d = nowPlayingDelimiter
    let playing = parseNowPlaying("playing\(d)Radiohead\(d)Weird Fishes")
    expect(playing.state == .playing, "parses playing state")
    expect(playing.artist == "Radiohead", "parses artist")
    expect(playing.title == "Weird Fishes", "parses title")
    expect(playing.label() == "Radiohead — Weird Fishes", "label joins artist and title")

    expect(parseNowPlaying("paused\(d)A\(d)B").state == .paused, "parses paused")
    expect(parseNowPlaying("stopped").state == .stopped, "stopped with no fields")
    expect(parseNowPlaying("stopped").label() == "—", "stopped renders an em dash")
    expect(parseNowPlaying("").label() == "—", "empty output renders an em dash")
    expect(parseNowPlaying("garbage").state == .stopped, "unrecognised state -> stopped")

    // Missing fields
    expect(parseNowPlaying("playing").label() == "—", "playing with no track -> dash")
    expect(parseNowPlaying("playing\(d)OnlyArtist\(d)").label() == "OnlyArtist", "only artist")
    expect(parseNowPlaying("playing\(d)\(d)OnlyTitle").label() == "OnlyTitle", "only title")

    // A title containing a literal '|' must survive (the bug the review caught): with the
    // unit-separator delimiter, pipes in metadata are just ordinary characters.
    let pipeTitle = parseNowPlaying("playing\(d)Godspeed\(d)Storm | Static")
    expect(pipeTitle.artist == "Godspeed", "artist correct when title contains a pipe")
    expect(pipeTitle.title == "Storm | Static", "a pipe in the title is preserved, not split")

    // Artwork URL (4th field)
    let withArt = parseNowPlaying("playing\(d)A\(d)B\(d)https://i.scdn.co/x.jpg")
    expect(withArt.artworkURL == "https://i.scdn.co/x.jpg", "parses the artwork URL")
    expect(withArt.title == "B", "title unaffected by artwork field")
    expect(parseNowPlaying("playing\(d)A\(d)B").artworkURL == "", "no 4th field -> empty artwork (back-compat)")
    expect(parseNowPlaying("playing\(d)A\(d)B").isPlaying, "isPlaying convenience")
    expect(parseNowPlaying("paused\(d)A\(d)B").isPlaying == false, "paused is not playing")

    // SponsorBlock (and similar extensions) inject a chapter/segment label as a leading line
    // inside YouTube's title element, so the scraped title field arrives as "Segment\nReal Title".
    // Only the real title — the last non-empty line — should survive; the leading label is dropped.
    let sponsor = parseNowPlaying("playing\(d)Linus Tech Tips\(d)Unpaid/Self Promotion\nIf My Product Fails - Open Sauce 2026")
    expect(sponsor.title == "If My Product Fails - Open Sauce 2026", "SponsorBlock chapter line stripped from title")
    expect(sponsor.artist == "Linus Tech Tips", "artist preserved through title sanitize")
    // A normal single-line title (even with surrounding spaces) is untouched.
    expect(parseNowPlaying("playing\(d)A\(d)Just A Title").title == "Just A Title", "single-line title unchanged by sanitize")

    // Truncation
    let long = NowPlaying(state: .playing, artist: "A Very Long Artist Name Indeed", title: "And A Long Title Too")
    let label = long.label(maxLength: 20)
    expect(label.count == 20, "label truncates to maxLength", "got \(label.count): \(label)")
    expect(label.hasSuffix("…"), "truncated label ends with ellipsis", label)
    expect(NowPlaying(state: .playing, artist: "x", title: "y").label(maxLength: 100) == "x — y",
           "short label is not truncated")

    // Source selection (Netflix vs Spotify): a playing browser video wins over music.
    let musicPlaying = NowPlaying(state: .playing, artist: "Radiohead", title: "Weird Fishes")
    let musicPaused = NowPlaying(state: .paused, artist: "Radiohead", title: "Weird Fishes")
    let browserPlaying = NowPlaying(state: .playing, artist: "", title: "Stranger Things", album: "Netflix")
    let browserPaused = NowPlaying(state: .paused, artist: "", title: "Stranger Things", album: "Netflix")
    let stopped = NowPlaying.nothing

    expect(chooseNowPlaying(music: musicPlaying, browser: browserPlaying).source == .browser,
           "a playing browser video takes over from playing music")
    expect(chooseNowPlaying(music: musicPlaying, browser: browserPaused).source == .music,
           "playing music beats a paused browser video")
    expect(chooseNowPlaying(music: musicPaused, browser: browserPlaying).source == .browser,
           "a playing browser video beats paused music")
    expect(chooseNowPlaying(music: musicPaused, browser: stopped).source == .music,
           "paused music shows when nothing else is playing")
    expect(chooseNowPlaying(music: stopped, browser: browserPaused).source == .browser,
           "paused browser shows only when music is stopped")
    expect(chooseNowPlaying(music: stopped, browser: stopped).state == .stopped,
           "nothing playing -> stopped")

    // Last-interacted preference: with both playing, the preferred source wins (overriding the
    // default browser-first bias), so the one you touched most recently stays the default.
    expect(chooseNowPlaying(music: musicPlaying, browser: browserPlaying, preferred: .music).source == .music,
           "preferred music wins over a playing browser video when both play")
    expect(chooseNowPlaying(music: musicPlaying, browser: browserPlaying, preferred: .browser).source == .browser,
           "preferred browser wins when both play")
    // A preferred source that isn't playing doesn't override a source that is.
    expect(chooseNowPlaying(music: musicPaused, browser: browserPlaying, preferred: .music).source == .browser,
           "a paused preferred source yields to a playing one")
    // With nothing playing, a preferred paused source is shown first.
    expect(chooseNowPlaying(music: musicPaused, browser: browserPaused, preferred: .browser).source == .browser,
           "preferred paused source shows when nothing is playing")
    // A preferred source that's gone falls back to the normal order.
    expect(chooseNowPlaying(music: musicPlaying, browser: stopped, preferred: .browser).source == .music,
           "a stopped preferred source falls back to the normal order")

    suite("parseNowPlaying sourceSite")
    // state␟artist␟title␟artwork␟pos␟dur␟album␟sourceSite
    let netflix = parseNowPlaying("playing\(d)Breaking Bad\(d)Ozymandias\(d)\(d)10\(d)3600\(d)S1:E1\(d)Netflix")
    expect(netflix.artist == "Breaking Bad", "netflix show -> artist", netflix.artist)
    expect(netflix.title == "Ozymandias", "netflix episode name -> title", netflix.title)
    expect(netflix.album == "S1:E1", "netflix season/episode -> album", netflix.album)
    expect(netflix.sourceSite == "Netflix", "netflix sourceSite parsed", netflix.sourceSite)

    // Older 7-field string (no sourceSite) still parses; sourceSite defaults empty.
    let legacy = parseNowPlaying("playing\(d)a\(d)song\(d)\(d)0\(d)0\(d)Some Album")
    expect(legacy.sourceSite == "", "legacy string -> empty sourceSite", legacy.sourceSite)
    expect(legacy.album == "Some Album", "legacy album still parses", legacy.album)
}

func runVisualizerTests() {
    suite("VisualizerLevels")

    var levels = VisualizerLevels(count: 8, smoothing: 0.5)
    expect(levels.bars.count == 8, "creates the requested number of bars")
    expect(levels.bars.allSatisfy { $0 == 0 }, "starts silent")

    // Advancing toward 1s approaches 1 but never exceeds it.
    for _ in 0..<50 { levels.advance(towards: Array(repeating: 1, count: 8)) }
    expect(levels.bars.allSatisfy { $0 > 0.99 && $0 <= 1.0 }, "approaches and clamps at 1",
           "\(levels.bars.first ?? -1)")

    // Decaying returns to (near) zero.
    for _ in 0..<80 { levels.decay() }
    expect(levels.isEffectivelySilent, "decays to silence when idle")

    // Clamps out-of-range and non-finite targets.
    var c = VisualizerLevels(count: 3, smoothing: 1.0)
    c.advance(towards: [5, -2, .nan])
    expect(c.bars == [1, 0, 0], "clamps >1 to 1, <0 to 0, NaN to 0", "\(c.bars)")

    // A shorter target array decays the tail.
    var t = VisualizerLevels(count: 4, smoothing: 1.0)
    t.advance(towards: [1, 1, 1, 1])
    t.advance(towards: [1, 1])   // only first two have targets
    expect(t.bars[0] == 1 && t.bars[3] == 0, "missing targets decay their bars", "\(t.bars)")

    suite("spectrumBins")

    expect(spectrumBins([], count: 8).count == 8, "always returns `count` bins")
    expect(spectrumBins(Array(repeating: 0, count: 128), count: 8).allSatisfy { $0 == 0 },
           "silence -> all-zero bins (dB floor)")
    let loud = spectrumBins(Array(repeating: 1, count: 256), count: 8)
    expect(loud.allSatisfy { $0 == 1 }, "full-scale magnitudes clamp to 1")
    expect(loud.count == 8, "bin count matches request")
    // Non-finite / degenerate inputs don't crash.
    expect(spectrumBins([Float.nan, .infinity, 1, 2], count: 4).count == 4, "handles non-finite input")
    expect(spectrumBins(Array(repeating: 1, count: 4), count: 8).count == 8,
           "too-few magnitudes still returns count bins")
    // A bass-heavy input (energy only in the low bins) puts more level on the LEFT bars than
    // the right — the whole point of the frequency mapping.
    var bassHeavy = [Float](repeating: 0.0001, count: 256)
    for i in 2..<20 { bassHeavy[i] = 0.3 }   // low-frequency energy only
    let bh = spectrumBins(bassHeavy, count: 8)
    expect(bh[0] > bh[7], "bass-heavy signal lights the left bars more than the right",
           "\(bh[0]) vs \(bh[7])")
    // dB output is monotone in level for a given band pattern: louder -> not lower.
    let quiet = spectrumBins(Array(repeating: 0.01, count: 256), count: 6)
    let louder = spectrumBins(Array(repeating: 0.1, count: 256), count: 6)
    expect(zip(quiet, louder).allSatisfy { $1 >= $0 }, "louder input never lowers a bar")

    suite("visualizerFloorDb")
    expect(visualizerFloorDb(sensitivity: 0) == -35, "min sensitivity -> -35 dB floor")
    expect(visualizerFloorDb(sensitivity: 1) == -75, "max sensitivity -> -75 dB floor")
    expect(visualizerFloorDb(sensitivity: 0.5) == -55, "mid sensitivity -> -55 dB floor")
    expect(visualizerFloorDb(sensitivity: 2) == -75, "floor holds at -75 above 1 (extra is gain)")
    expect(visualizerFloorDb(sensitivity: -1) == -35, "clamps below 0")

    // Higher sensitivity lowers the floor, so a fixed quiet signal maps to bigger bars.
    let quietSig = [Float](repeating: 0.02, count: 256)
    let lessSens = spectrumBins(quietSig, count: 6, floorDb: visualizerFloorDb(sensitivity: 0.1))
    let moreSens = spectrumBins(quietSig, count: 6, floorDb: visualizerFloorDb(sensitivity: 0.9))
    expect(zip(lessSens, moreSens).allSatisfy { $1 >= $0 },
           "higher sensitivity never lowers a bar for quiet input")

    suite("visualizerGain")
    expect(visualizerGain(sensitivity: 0) == 1, "gain is 1 below 1x (floor mapping handles it)")
    expect(visualizerGain(sensitivity: 1) == 1, "gain is 1 at 1x")
    expect(visualizerGain(sensitivity: 5) == 5, "gain tracks sensitivity above 1x")
    expect(visualizerGain(sensitivity: 12) == 12, "gain has no hard cap")
}

func runV2ModelTests() {
    suite("v2 model: icon, nowPlaying, browserMedia")

    // icon field
    let iconItem = try? parseConfig(Data(#"{"items":[{"type":"button","title":"x","icon":"sun"}]}"#.utf8))
    expect(iconItem?.first?.icon == "sun", "icon field parses")
    expect((try? parseConfig(Data(#"{"items":[{"type":"button","title":"x"}]}"#.utf8)))?.first?.icon == nil,
           "icon defaults to nil")
    // icon round-trips
    let iconRT = (try? encodeConfig([Item(type: .button(title: "x"), icon: "keyboard")]))
        .flatMap { try? parseConfig($0) }
    expect(iconRT?.first?.icon == "keyboard", "icon round-trips")

    // nowPlaying item
    let np = try? parseConfig(Data(#"{"items":[{"type":"nowPlaying","maxLength":25,"controls":false}]}"#.utf8))
    expect(np?.first?.type == .nowPlaying(maxLength: 25, controls: false), "nowPlaying parses fields")
    let npDefault = try? parseConfig(Data(#"{"items":[{"type":"nowPlaying"}]}"#.utf8))
    expect(npDefault?.first?.type == .nowPlaying(maxLength: 30, controls: true), "nowPlaying defaults")
    let npRT = (try? encodeConfig([Item(type: .nowPlaying(maxLength: 40, controls: true))]))
        .flatMap { try? parseConfig($0) }
    expect(npRT?.first?.type == .nowPlaying(maxLength: 40, controls: true), "nowPlaying round-trips")

    // browserMedia action
    let bm = try? parseConfig(Data(#"""
    {"items":[{"type":"button","title":"p","tap":{"type":"browserMedia","command":"playPause","browser":"chrome"}}]}
    """#.utf8))
    expect(bm?.first?.tap == .browserMedia(command: .playPause, browser: .chrome), "browserMedia parses")
    let bmDefault = try? parseConfig(Data(#"""
    {"items":[{"type":"button","title":"p","tap":{"type":"browserMedia","command":"next"}}]}
    """#.utf8))
    expect(bmDefault?.first?.tap == .browserMedia(command: .next, browser: .auto), "browserMedia browser defaults to auto")
    let bmBad = try? parseConfig(Data(#"""
    {"items":[{"type":"button","title":"p","tap":{"type":"browserMedia","command":"frobnicate"}}]}
    """#.utf8))
    if case .unknown = bmBad?.first?.tap { expect(true, "bad browserMedia command -> unknown") }
    else { expect(false, "bad browserMedia command -> unknown", "got \(String(describing: bmBad?.first?.tap))") }
    let bmRT = (try? encodeConfig([Item(type: .button(title: "p"), tap: .browserMedia(command: .previous, browser: .safari))]))
        .flatMap { try? parseConfig($0) }
    expect(bmRT?.first?.tap == .browserMedia(command: .previous, browser: .safari), "browserMedia round-trips")

    // albumArt + visualizer items
    expect((try? parseConfig(Data(#"{"items":[{"type":"albumArt"}]}"#.utf8)))?.first?.type
            == .albumArt(sourcePin: .nudge, swapGesture: .tap),
           "albumArt parses")
    let viz = try? parseConfig(Data(#"{"items":[{"type":"visualizer","bars":24,"realtime":true}]}"#.utf8))
    expect(viz?.first?.type == .visualizer(bars: 24, realtime: true, sensitivity: 0.5), "visualizer parses fields")
    let vizDefault = try? parseConfig(Data(#"{"items":[{"type":"visualizer"}]}"#.utf8))
    expect(vizDefault?.first?.type == .visualizer(bars: 16, realtime: false, sensitivity: 0.5), "visualizer defaults")
    let vizClamp = try? parseConfig(Data(#"{"items":[{"type":"visualizer","bars":999}]}"#.utf8))
    expect(vizClamp?.first?.type == .visualizer(bars: 32, realtime: false, sensitivity: 0.5), "bars clamps to 32")
    let vizSpelling = try? parseConfig(Data(#"{"items":[{"type":"visualiser"}]}"#.utf8))
    expect(vizSpelling?.first?.type == .visualizer(bars: 16, realtime: false, sensitivity: 0.5), "British spelling accepted")
    let artRT = (try? encodeConfig([Item(type: .albumArt(sourcePin: .nudge, swapGesture: .tap)),
                                     Item(type: .visualizer(bars: 20, realtime: true, sensitivity: 0.5))]))
        .flatMap { try? parseConfig($0) }
    expect(artRT?.count == 2, "albumArt + visualizer round-trip")
    expect(artRT?[1].type == .visualizer(bars: 20, realtime: true, sensitivity: 0.5), "visualizer round-trips realtime flag")

    let vizSens = try? parseConfig(Data(#"{"items":[{"type":"visualizer","bars":16,"realtime":true,"sensitivity":0.8}]}"#.utf8))
    if case .visualizer(_, _, let s)? = vizSens?.first?.type {
        expect(abs(s - 0.8) < 0.0001, "visualizer decodes sensitivity", "\(s)")
    } else {
        expect(false, "visualizer decodes sensitivity", "wrong case")
    }
    let vizSens5 = try? parseConfig(Data(#"{"items":[{"type":"visualizer","sensitivity":5}]}"#.utf8))
    if case .visualizer(_, _, let s)? = vizSens5?.first?.type {
        expect(s == 5, "visualizer keeps sensitivity above 1 (up to 5x and beyond)", "\(s)")
    } else {
        expect(false, "visualizer keeps sensitivity above 1", "wrong case")
    }
    let vizSensClamp = try? parseConfig(Data(#"{"items":[{"type":"visualizer","sensitivity":500}]}"#.utf8))
    if case .visualizer(_, _, let s)? = vizSensClamp?.first?.type {
        expect(s == 100, "visualizer clamps absurd sensitivity to 100", "\(s)")
    } else {
        expect(false, "visualizer clamps absurd sensitivity to 100", "wrong case")
    }

    // clockBattery
    expect((try? parseConfig(Data(#"{"items":[{"type":"clockBattery","format":"HH:mm"}]}"#.utf8)))?.first?.type
            == .clockBattery(format: "HH:mm"), "clockBattery parses format")
    expect((try? parseConfig(Data(#"{"items":[{"type":"clockBattery"}]}"#.utf8)))?.first?.type
            == .clockBattery(format: "HH:mm"), "clockBattery defaults format")
    let cbRT = (try? encodeConfig([Item(type: .clockBattery(format: "E HH:mm"))])).flatMap { try? parseConfig($0) }
    expect(cbRT?.first?.type == .clockBattery(format: "E HH:mm"), "clockBattery round-trips")

    // now-playing position/duration parse (6-field output)
    let np6 = parseNowPlaying("playing\u{1F}A\u{1F}B\u{1F}url\u{1F}30.5\u{1F}122.0")
    expect(np6.position == 30.5, "parses position")
    expect(np6.duration == 122.0, "parses duration")
    expect(abs(np6.progress - 0.25) < 0.01, "progress = position/duration")
    expect(parseNowPlaying("playing\u{1F}A\u{1F}B").progress == 0, "no duration -> 0 progress, no divide-by-zero")

    // muteToggle, chromeControl
    expect((try? parseConfig(Data(#"{"items":[{"type":"muteToggle"}]}"#.utf8)))?.first?.type == .muteToggle,
           "muteToggle parses")
    expect((try? parseConfig(Data(#"{"items":[{"type":"chromeControl"}]}"#.utf8)))?.first?.type == .chromeControl,
           "chromeControl parses")
    expect((try? parseConfig(Data(#"{"items":[{"type":"desktopControl"}]}"#.utf8)))?.first?.type == .desktopControl,
           "desktopControl parses")
    let desktopRT = (try? encodeConfig([Item(type: .desktopControl, align: .left)]))
        .flatMap { try? parseConfig($0) }
    expect(desktopRT?.first?.type == .desktopControl, "desktopControl round-trips")
    expect((try? parseConfig(Data(#"{"items":[{"type":"zedControl"}]}"#.utf8)))?.first?.type == .zedControl,
           "zedControl parses")
    let zedRT = (try? encodeConfig([Item(type: .zedControl, align: .left)]))
        .flatMap { try? parseConfig($0) }
    expect(zedRT?.first?.type == .zedControl, "zedControl round-trips")
    let newRT = (try? encodeConfig([Item(type: .muteToggle), Item(type: .chromeControl)]))
        .flatMap { try? parseConfig($0) }
    expect(newRT?.count == 2, "muteToggle/chromeControl round-trip")
    expect(newRT?[1].type == .chromeControl, "chromeControl round-trips")

    // An unknown action (e.g. a removed type in an old config) degrades to .unknown, not a crash.
    expect((try? parseConfig(Data(#"{"items":[{"type":"button","title":"s","tap":{"type":"toggleStickyKeys"}}]}"#.utf8)))?.first?.tap
            == .unknown("toggleStickyKeys"), "removed action type degrades to .unknown")

    // keyPress posts CGEvents, so it needs Accessibility; the widgets do not.
    expect(requiresAccessibility([Item(type: .button(title: "s"), tap: .keyPress(keyCode: 8, modifiers: []))]),
           "keyPress needs Accessibility")
    expect(requiresAccessibility([Item(type: .muteToggle), Item(type: .chromeControl)]) == false,
           "muteToggle and chromeControl do not need Accessibility")

    // Accessibility gating is unaffected by the new types
    expect(requiresAccessibility([Item(type: .albumArt(sourcePin: .nudge, swapGesture: .tap)),
                                   Item(type: .visualizer(bars: 16, realtime: true, sensitivity: 0.5))]) == false,
           "album art and visualiser do not need Accessibility")
    expect(requiresAccessibility([Item(type: .nowPlaying(maxLength: 30, controls: true))]) == false,
           "nowPlaying does not need Accessibility")
    expect(requiresAccessibility([Item(type: .button(title: "p"),
                                       tap: .browserMedia(command: .playPause, browser: .auto))]) == false,
           "browserMedia does not need Accessibility")

    // --- fill sizing model: weight round-trip, clamp, helpers ---
    suite("fill sizing model")
    let wRT = (try? encodeConfig([Item(type: .nowPlaying(maxLength: 30, controls: false), weight: 3)]))
        .flatMap { try? parseConfig($0) }
    expect(wRT?.first?.weight == 3, "weight round-trips", "\(String(describing: wRT?.first?.weight))")

    let wClamp = try? parseConfig(Data(#"{"items":[{"type":"nowPlaying","weight":999}]}"#.utf8))
    expect(wClamp?.first?.weight == 20, "weight clamps to 20", "\(String(describing: wClamp?.first?.weight))")
    let wClampLo = try? parseConfig(Data(#"{"items":[{"type":"nowPlaying","weight":0}]}"#.utf8))
    expect(wClampLo?.first?.weight == 0.1, "weight clamps up to 0.1", "\(String(describing: wClampLo?.first?.weight))")

    // no weight in config -> nil, and effectiveWeight preserves the 2:1 defaults
    let noW = try? parseConfig(Data(#"{"items":[{"type":"nowPlaying"},{"type":"visualizer"},{"type":"battery"}]}"#.utf8))
    expect(noW?[0].weight == nil, "absent weight decodes nil")
    expect(noW?[0].effectiveWeight == 2, "nowPlaying effectiveWeight defaults 2")
    expect(noW?[1].effectiveWeight == 1, "visualizer effectiveWeight defaults 1")
    expect(noW?[2].effectiveWeight == nil, "battery is not fill-capable -> nil effectiveWeight")

    // fill-capability: text button yes, icon button no
    expect(ItemType.button(title: "hi").isFillCapable, "text button is fill-capable")
    expect(ItemType.button(title: "").isFillCapable == false, "empty-title button is not fill-capable")
    expect(ItemType.volumeSlider.isFillCapable, "volumeSlider is fill-capable")
    expect(ItemType.battery.isFillCapable == false, "battery is not fill-capable")

    // explicit weight overrides default; non-capable type ignores weight
    expect(Item(type: .visualizer(bars: 8, realtime: false, sensitivity: 0.5), weight: 5).effectiveWeight == 5,
           "explicit weight wins over default")
    expect(Item(type: .battery, weight: 5).effectiveWeight == nil, "non-capable type ignores weight")

    // An icon button renders icon-only, so it is NOT fill-capable even with a title.
    expect(Item(type: .button(title: "hi"), icon: "sun").isFillCapable == false,
           "button with an icon is not fill-capable")
    expect(Item(type: .button(title: "hi")).isFillCapable, "text-only button is fill-capable")
    expect(Item(type: .button(title: "hi"), weight: 3, icon: "sun").effectiveWeight == nil,
           "icon button ignores weight (not fill-capable)")
    expect(Item(type: .nowPlaying(maxLength: 30, controls: false), icon: "sun").isFillCapable,
           "icon field is irrelevant for non-button types")
}
