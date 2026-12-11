import Foundation
import TouchBarCore

/// One representative value per `ItemType` case — the completeness contract this suite pins
/// down. If a 20th case is ever added here without a matching descriptor, `runWidgetRegistryTests`
/// fails loudly instead of the type silently inheriting a fallback.
private let allTypes: [ItemType] = [
    .escape,
    .button(title: "hi"),
    .shellButton(script: .inline("date +%H:%M"), interval: 60),
    .clock(format: "HH:mm"),
    .battery,
    .volumeSlider,
    .mediaControls,
    .spacer(size: .small),
    .nowPlaying(maxLength: 30, controls: false),
    .albumArt(sourcePin: .nudge, swapGesture: .tap),
    .visualizer(bars: 16, realtime: false, sensitivity: 0.5),
    .clockBattery(format: "HH:mm"),
    .muteToggle,
    .chromeControl,
    .desktopControl,
    .terminalColor,
    .zedControl,
    .appSwap(apps: []),
    .outputDevice(showName: false),
    .micMute,
    .keepAwake,
    .frontAppVolume,
    .systemStats(readings: StatsLayout.defaultReadings, interval: 5),
    .agentUsage(agent: "auto"),
    .dictation,
    .unknown("someFutureWidget"),
]

/// A richer spread of items — icon buttons, pinned widths, every spacer size — used to stress
/// the `previewWidth`/`isFillCapable` closures beyond one payload per type.
private let sampleItems: [Item] = [
    Item(type: .escape),
    Item(type: .escape, width: 30),
    Item(type: .button(title: "hi")),
    Item(type: .button(title: "")),
    Item(type: .button(title: "hi"), icon: "sun"),
    Item(type: .button(title: "a longer label"), width: 120),
    Item(type: .shellButton(script: .inline("date +%H:%M"), interval: 60)),
    Item(type: .shellButton(script: .inline("date +%H:%M"), interval: 60), width: 50),
    Item(type: .clock(format: "HH:mm")),
    Item(type: .clock(format: "E dd MMM"), width: 80),
    Item(type: .battery),
    Item(type: .battery, width: 60),
    Item(type: .volumeSlider),
    Item(type: .volumeSlider, width: 90),
    Item(type: .mediaControls),
    Item(type: .spacer(size: .small)),
    Item(type: .spacer(size: .large)),
    Item(type: .spacer(size: .flexible)),
    Item(type: .nowPlaying(maxLength: 30, controls: false)),
    Item(type: .albumArt(sourcePin: .nudge, swapGesture: .tap)),
    Item(type: .visualizer(bars: 16, realtime: false, sensitivity: 0.5)),
    Item(type: .clockBattery(format: "HH:mm")),
    Item(type: .muteToggle),
    Item(type: .chromeControl),
    Item(type: .desktopControl),
    Item(type: .terminalColor),
    Item(type: .zedControl),
    Item(type: .appSwap(apps: [])),
    Item(type: .appSwap(apps: [AppSwapEntry(target: .bundleId("com.apple.Safari"), icon: nil)])),
    Item(type: .outputDevice(showName: true)),
    Item(type: .outputDevice(showName: false)),
    Item(type: .micMute),
    Item(type: .keepAwake),
    Item(type: .frontAppVolume),
    Item(type: .systemStats(readings: [.cpu, .memory, .network], interval: 5)),
    Item(type: .agentUsage(agent: "claude")),
    Item(type: .dictation),
    Item(type: .unknown("someFutureWidget")),
]

func runWidgetRegistryTests() {
    suite("WidgetRegistry: completeness")
    for type in allTypes {
        expect(WidgetRegistry.descriptor(for: type) != nil,
               "descriptor exists for \(type.identifierSuffix)")
    }

    suite("WidgetRegistry: unique ids")
    expect(WidgetRegistry.all.count == 26, "exactly 26 descriptors", "\(WidgetRegistry.all.count)")
    expect(WidgetRegistry.all.count == Set(WidgetRegistry.all.map(\.typeID)).count,
           "typeIDs are unique")

    suite("WidgetRegistry: typeID matches the wire name")
    for type in allTypes {
        guard let d = WidgetRegistry.descriptor(for: type) else {
            expect(false, "descriptor(for:) returned nil for \(type.identifierSuffix)")
            continue
        }
        expect(d.typeID == type.identifierSuffix,
               "typeID matches identifierSuffix for \(type.identifierSuffix)", "got \(d.typeID)")
    }

    suite("WidgetRegistry: isFillCapable matches today's values")
    let fillTrue: [ItemType] = [
        .nowPlaying(maxLength: 30, controls: false),
        .visualizer(bars: 16, realtime: false, sensitivity: 0.5),
        .volumeSlider,
        .shellButton(script: .inline("x"), interval: 1),
    ]
    for type in fillTrue {
        let d = WidgetRegistry.descriptor(for: type)!
        expect(d.isFillCapable(Item(type: type)), "\(type.identifierSuffix) is fill-capable")
    }
    let fillFalse: [ItemType] = [.escape, .battery, .spacer(size: .small)]
    for type in fillFalse {
        let d = WidgetRegistry.descriptor(for: type)!
        expect(d.isFillCapable(Item(type: type)) == false, "\(type.identifierSuffix) is not fill-capable")
    }
    let buttonDescriptor = WidgetRegistry.descriptor(for: .button(title: ""))!
    expect(buttonDescriptor.isFillCapable(Item(type: .button(title: "hi"))),
           "button(\"hi\") is fill-capable")
    expect(buttonDescriptor.isFillCapable(Item(type: .button(title: ""))) == false,
           "button(\"\") is not fill-capable")
    expect(buttonDescriptor.isFillCapable(Item(type: .button(title: "hi"), icon: "sun")) == false,
           "an icon button is not fill-capable even with a non-empty title")

    suite("WidgetRegistry: supportsActions / supportsBackground match today's values")
    let actionsTrue: [ItemType] = [
        .button(title: "hi"), .shellButton(script: .inline("x"), interval: 1),
        .clock(format: "HH:mm"), .battery,
    ]
    for type in actionsTrue {
        let d = WidgetRegistry.descriptor(for: type)!
        expect(d.supportsActions, "\(type.identifierSuffix) supports actions")
        expect(d.supportsBackground, "\(type.identifierSuffix) supports background")
    }
    let actionsFalse: [ItemType] = [
        .visualizer(bars: 16, realtime: false, sensitivity: 0.5), .spacer(size: .small), .chromeControl,
    ]
    for type in actionsFalse {
        let d = WidgetRegistry.descriptor(for: type)!
        expect(d.supportsActions == false, "\(type.identifierSuffix) does not support actions")
        expect(d.supportsBackground == false, "\(type.identifierSuffix) does not support background")
    }
    // Exactly four types support actions/background — everything else has hard-wired behaviour.
    expect(WidgetRegistry.all.filter(\.supportsActions).count == 4,
           "exactly 4 descriptors support actions",
           "\(WidgetRegistry.all.filter(\.supportsActions).map(\.typeID))")
    expect(WidgetRegistry.all.filter(\.supportsBackground).count == 4,
           "exactly 4 descriptors support background",
           "\(WidgetRegistry.all.filter(\.supportsBackground).map(\.typeID))")

    suite("WidgetRegistry: hasChip matches today's values")
    let noChip: [ItemType] = [
        .nowPlaying(maxLength: 30, controls: false),
        .visualizer(bars: 16, realtime: false, sensitivity: 0.5),
        .albumArt(sourcePin: .nudge, swapGesture: .tap),
        .spacer(size: .small),
        .clockBattery(format: "HH:mm"),
    ]
    for type in noChip {
        let d = WidgetRegistry.descriptor(for: type)!
        expect(d.hasChip == false, "\(type.identifierSuffix) has no chip")
    }
    expect(WidgetRegistry.all.filter { !$0.hasChip }.count == 5,
           "exactly 5 descriptors have no chip",
           "\(WidgetRegistry.all.filter { !$0.hasChip }.map(\.typeID))")

    suite("WidgetRegistry: previewWidth matches estimatedNaturalWidth")
    for item in sampleItems {
        guard let d = WidgetRegistry.descriptor(for: item.type) else {
            expect(false, "descriptor exists for \(item.type.identifierSuffix)")
            continue
        }
        let expected = estimatedNaturalWidth(item)
        let got = Double(d.previewWidth(item))
        expect(abs(got - expected) < 0.001,
               "previewWidth matches estimatedNaturalWidth for \(item.type.identifierSuffix)",
               "got \(got), expected \(expected)")
    }

    // `displayName` is the field the next task (wiring the registry into the editor's item
    // list) is most likely to regress: five types interpolate their payload into the label
    // (button's title, clock/spacer's format/size, visualizer's realtime flag, unknown's wire
    // name), and a descriptor that silently reverted to a flat generic string would still
    // compile. This suite mechanically proves every descriptor reproduces today's
    // `EditorRow.displayName` output, the same technique used above for `previewWidth`.
    suite("WidgetRegistry: displayName matches EditorRow.displayName")
    for type in allTypes {
        let item = Item(type: type)
        guard let d = WidgetRegistry.descriptor(for: type) else {
            expect(false, "descriptor exists for \(type.identifierSuffix)")
            continue
        }
        let expected = EditorRow(item: item).displayName
        let got = d.displayName(item)
        expect(got == expected,
               "displayName matches EditorRow.displayName for \(type.identifierSuffix)",
               "got \"\(got)\", expected \"\(expected)\"")
    }
    for item in sampleItems {
        guard let d = WidgetRegistry.descriptor(for: item.type) else {
            expect(false, "descriptor exists for \(item.type.identifierSuffix)")
            continue
        }
        let expected = EditorRow(item: item).displayName
        let got = d.displayName(item)
        expect(got == expected,
               "displayName matches EditorRow.displayName for sample \(item.type.identifierSuffix)",
               "got \"\(got)\", expected \"\(expected)\"")
    }
    // The five payload-dependent types, called out explicitly: a button showing its own title
    // (and the empty-title fallback), clock's interpolated format, a named spacer size, both
    // visualizer realtime states, and unknown's warning-marker echo of the wire name.
    let payloadDependentCases: [Item] = [
        Item(type: .button(title: "Discord")),
        Item(type: .button(title: "")),
        Item(type: .clock(format: "HH:mm")),
        Item(type: .spacer(size: .small)),
        Item(type: .visualizer(bars: 16, realtime: true, sensitivity: 0.5)),
        Item(type: .visualizer(bars: 16, realtime: false, sensitivity: 0.5)),
        Item(type: .unknown("someThing")),
    ]
    for item in payloadDependentCases {
        guard let d = WidgetRegistry.descriptor(for: item.type) else {
            expect(false, "descriptor exists for \(item.type.identifierSuffix)")
            continue
        }
        let expected = EditorRow(item: item).displayName
        let got = d.displayName(item)
        expect(got == expected,
               "displayName matches EditorRow.displayName for \(expected)",
               "got \"\(got)\", expected \"\(expected)\"")
    }
}
