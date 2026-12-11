import Foundation
import Testing
@testable import TinkerCore

private func memory(pressure: MemoryPressure, used: UInt64 = 8 << 30) -> MemoryUsage {
    MemoryUsage(usedBytes: used, totalBytes: 16 << 30, appBytes: 0, wiredBytes: 0, compressedBytes: 0, cachedBytes: 0,
                swapUsedBytes: 0, swapTotalBytes: 0, pressure: pressure)
}

private func cpu(_ total: Double) -> CPULoad {
    CPULoad(total: total, user: total, system: 0, perCore: [total], clusters: [])
}

@Test func textStyleLabelsEachReadingAndKeepsAllCasesOrder() {
    let s = SystemSnapshot(cpu: cpu(0.12), memory: memory(pressure: .normal))
    // Asked for in the wrong order, drawn in the reading enum's order.
    let segments = SystemReadout.segments(for: [.memory, .cpu], style: .text, snapshot: s)
    #expect(segments.map(\.reading) == [.cpu, .memory])
    #expect(SystemReadout.line(segments) == "CPU 12%  MEM 50%")
    #expect(segments.allSatisfy { $0.fraction == nil })
}

@Test func barsStyleDropsWordsAndNumbersButKeepsNetworkAsText() {
    let s = SystemSnapshot(cpu: cpu(0.5), network: NetworkRate(downBytesPerSecond: 1_234_000, upBytesPerSecond: 40_000))
    let segments = SystemReadout.segments(for: [.cpu, .network], style: .bars, snapshot: s)
    #expect(segments[0].label == nil && segments[0].text == nil && segments[0].fraction == 0.5)
    #expect(segments[1].fraction == nil && segments[1].text == "↓1.2M ↑40K", "a rate has nothing to fill")
}

@Test func bothStyleHasABarAndANumberButNoLabel() {
    let s = SystemSnapshot(cpu: cpu(0.12))
    let segment = SystemReadout.segments(for: [.cpu], style: .both, snapshot: s)[0]
    #expect(segment.label == nil && segment.text == "12%" && segment.fraction == 0.12)
}

@Test func aReadingWithNoValueYetShowsADashAndAnEmptyBar() {
    let text = SystemReadout.segments(for: [.cpu], style: .text, snapshot: nil)[0]
    #expect(text.text == "—" && text.tone == .normal)
    let bar = SystemReadout.segments(for: [.cpu], style: .bars, snapshot: SystemSnapshot())[0]
    #expect(bar.fraction == 0)
}

@Test func cpuToneRisesWithLoad() {
    func tone(_ load: Double) -> ReadoutTone {
        SystemReadout.segments(for: [.cpu], style: .both, snapshot: SystemSnapshot(cpu: cpu(load)))[0].tone
    }
    #expect(tone(0.69) == .normal && tone(0.7) == .caution && tone(0.89) == .caution && tone(0.9) == .critical)
}

@Test func memoryToneFollowsThePressureLevelNotTheFullness() {
    func tone(_ p: MemoryPressure) -> ReadoutTone {
        SystemReadout.segments(for: [.memory], style: .both, snapshot: SystemSnapshot(memory: memory(pressure: p, used: 15 << 30)))[0].tone
    }
    // 94% full and perfectly healthy: macOS fills memory with cache on purpose.
    #expect(tone(.normal) == .normal && tone(.warning) == .caution && tone(.critical) == .critical)
}

@Test func batteryToneIsOnlyWorriedWhenItIsRunningDown() {
    func tone(_ percent: Int, onAdapter: Bool) -> ReadoutTone {
        let b = BatteryState(percent: percent, isCharging: false, isOnAdapter: onAdapter)
        return SystemReadout.segments(for: [.battery], style: .both, snapshot: SystemSnapshot(battery: b))[0].tone
    }
    #expect(tone(50, onAdapter: false) == .normal)
    #expect(tone(20, onAdapter: false) == .caution)
    #expect(tone(10, onAdapter: false) == .critical)
    #expect(tone(5, onAdapter: true) == .normal, "plugged in, a low charge is not an emergency")
}

@Test func diskToneWorriesAsFreeSpaceShrinks() {
    func tone(freeGB: UInt64) -> ReadoutTone {
        let d = DiskCounters(availableBytes: freeGB * 1_000_000_000, totalBytes: 100_000_000_000)
        return SystemReadout.segments(for: [.disk], style: .both, snapshot: SystemSnapshot(disk: d))[0].tone
    }
    #expect(tone(freeGB: 30) == .normal && tone(freeGB: 9) == .caution && tone(freeGB: 4) == .critical)
}

@Test func diskBarFillsWithUsedSpaceAndTheNumberIsFree() {
    let d = DiskCounters(availableBytes: 34_000_000_000, totalBytes: 100_000_000_000)
    let s = SystemReadout.segments(for: [.disk], style: .both, snapshot: SystemSnapshot(disk: d))[0]
    #expect(s.text == "34G" && abs((s.fraction ?? 0) - 0.66) < 1e-9)
}

@Test func temperatureUsesTheCpuFigureThenFallsBack() {
    func text(_ t: TemperatureReading) -> String? {
        SystemReadout.segments(for: [.temperature], style: .both, snapshot: SystemSnapshot(temperature: t))[0].text
    }
    #expect(text(TemperatureReading(cpu: 50.4, battery: 30, hottest: 60)) == "50°")
    #expect(text(TemperatureReading(cpu: nil, battery: 30, hottest: 60)) == "60°")
    #expect(text(TemperatureReading(cpu: nil, battery: 30, hottest: nil)) == "30°")
}

@Test func temperatureBarAndToneScaleBetweenThirtyAndOneHundredDegrees() {
    func segment(_ degrees: Double) -> ReadoutSegment {
        SystemReadout.segments(for: [.temperature], style: .both,
                               snapshot: SystemSnapshot(temperature: TemperatureReading(cpu: degrees, battery: nil, hottest: degrees)))[0]
    }
    #expect(segment(30).fraction == 0 && segment(100).fraction == 1 && segment(20).fraction == 0 && segment(120).fraction == 1)
    #expect(segment(79).tone == .normal && segment(80).tone == .caution && segment(95).tone == .critical)
}

@Test func compactDiskUsesOneLetterUnits() {
    #expect(SystemReadout.compactDisk(34_000_000_000) == "34G")
    #expect(SystemReadout.compactDisk(1_234_000_000_000) == "1.2T")
    #expect(SystemReadout.compactDisk(512_000_000) == "512M")
}

@Test func widestSegmentsAreNeverNarrowerThanARealValue() {
    // The status item's width is reserved from these; a real value wider than its widest form
    // would clip or make the menu bar shuffle.
    let real = SystemSnapshot(
        cpu: cpu(1), memory: memory(pressure: .normal, used: 16 << 30),
        temperature: TemperatureReading(cpu: 99, battery: nil, hottest: 99),
        battery: BatteryState(percent: 100, isCharging: false, isOnAdapter: true),
        network: NetworkRate(downBytesPerSecond: 999_000_000, upBytesPerSecond: 999_000_000),
        disk: DiskCounters(availableBytes: 999_000_000_000, totalBytes: 1_000_000_000_000))
    for style in ReadoutStyle.allCases {
        let widest = SystemReadout.segments(for: Set(SystemReading.allCases), style: style, snapshot: nil, widest: true)
        let actual = SystemReadout.segments(for: Set(SystemReading.allCases), style: style, snapshot: real)
        for (w, a) in zip(widest, actual) {
            #expect((w.text ?? "").count >= (a.text ?? "").count, "\(style) \(a.reading)")
            #expect(w.label == a.label)
        }
    }
}

@Test func lineSkipsSegmentsWithNothingToSay() {
    let bars = SystemReadout.segments(for: [.cpu, .memory], style: .bars, snapshot: SystemSnapshot())
    #expect(SystemReadout.line(bars) == "")
}

@Test func spokenDescriptionNamesEachReadingInWords() {
    let s = SystemSnapshot(cpu: cpu(0.12), disk: DiskCounters(availableBytes: 34_000_000_000, totalBytes: 100_000_000_000))
    #expect(SystemReadout.spoken(for: [.disk, .cpu], snapshot: s) == "CPU 12%, Disk 34 GB free")
    #expect(SystemReadout.spoken(for: [.cpu], snapshot: nil) == "CPU —")
}

// MARK: Settings

@Test func settingsDefaultToAnOffReadoutOfCpuAndMemoryEveryFiveSeconds() {
    let s = SystemMonitorSettingsStore(store: InMemoryStore()).load()
    #expect(!s.showsInMenuBar)
    #expect(s.menuBarReadings == [.cpu, .memory])
    #expect(s.style == .text)
    #expect(s.refreshSeconds == 5)
    #expect(s.keepsHistory, "the graphs' history is on unless switched off")
}

@Test func settingsRoundTripThroughTheStore() {
    let store = InMemoryStore()
    let saved = SystemMonitorSettings(showsInMenuBar: true, menuBarReadings: [.network, .temperature, .cpu],
                                      style: .both, refreshSeconds: 10, keepsHistory: false)
    SystemMonitorSettingsStore(store: store).save(saved)
    #expect(SystemMonitorSettingsStore(store: store).load() == saved)
    #expect(store.strings["system-monitor.menuBar.readings"] == "cpu,temperature,network", "stored in drawing order")
}

@Test func settingsRefreshIsClampedToTwoThroughSixty() {
    #expect(SystemMonitorSettings(refreshSeconds: 0).refreshSeconds == 2)
    #expect(SystemMonitorSettings(refreshSeconds: 1).refreshSeconds == 2)
    #expect(SystemMonitorSettings(refreshSeconds: 61).refreshSeconds == 60)
    let store = InMemoryStore()
    store.floats["system-monitor.menuBar.refreshSeconds"] = 9_999
    #expect(SystemMonitorSettingsStore(store: store).load().refreshSeconds == 60)
    store.floats["system-monitor.menuBar.refreshSeconds"] = .nan
    #expect(SystemMonitorSettingsStore(store: store).load().refreshSeconds == 5)
}

@Test func settingsNeverEndUpWithNoReadingsOrAnUnknownStyle() {
    #expect(SystemMonitorSettings(menuBarReadings: []).menuBarReadings == [.cpu, .memory])
    let store = InMemoryStore()
    store.strings["system-monitor.menuBar.readings"] = "bogus,,nonsense"
    store.strings["system-monitor.menuBar.style"] = "hologram"
    let s = SystemMonitorSettingsStore(store: store).load()
    #expect(s.menuBarReadings == [.cpu, .memory] && s.style == .text)
}

@Test func settingsIgnoreUnknownReadingNamesButKeepTheKnownOnes() {
    let store = InMemoryStore()
    store.strings["system-monitor.menuBar.readings"] = "disk,bogus,battery"
    #expect(SystemMonitorSettingsStore(store: store).load().orderedMenuBarReadings == [.battery, .disk])
}

@Test func everyReadingHasAUniqueTitleAndASymbol() {
    #expect(Set(SystemReading.allCases.map(\.title)).count == SystemReading.allCases.count)
    #expect(Set(SystemReading.allCases.map(\.shortTitle)).count == SystemReading.allCases.count)
    #expect(Set(SystemReading.allCases.map(\.symbol)).count == SystemReading.allCases.count)
    #expect(SystemReading.allCases.filter(\.needsTwoSamples) == [.cpu, .network])
}

// MARK: Top apps

@Test func topAppsAreOwnersBusiestFirstAsAShareOfOneCore() {
    let before: [Int32: UInt64] = [10: 0, 11: 0, 20: 0, 30: 0]
    // Over one second: pid 10 and its helper 11 (owner 10) burn 0.4 s and 0.5 s, pid 20 burns 0.3 s.
    let after: [Int32: UInt64] = [10: 400_000_000, 11: 500_000_000, 20: 300_000_000, 30: 1_000]
    let top = TopApps.usage(before: before, after: after, wallNanoseconds: 1_000_000_000,
                            ownerOf: { $0 == 11 ? 10 : $0 })
    #expect(top.map(\.ownerPID) == [10, 20])
    #expect(abs(top[0].percent - 90) < 1e-9 && abs(top[1].percent - 30) < 1e-9)
}

@Test func topAppsCanExceedOneHundredPercentOnSeveralCores() {
    let top = TopApps.usage(before: [1: 0], after: [1: 3_000_000_000], wallNanoseconds: 1_000_000_000, ownerOf: { $0 })
    #expect(top[0].percent == 300 && top[0].text == "300%")
}

@Test func topAppsSkipNewProcessesAndReusedPids() {
    let top = TopApps.usage(before: [1: 5_000_000_000, 2: 0], after: [1: 100, 2: 500_000_000, 3: 900_000_000],
                            wallNanoseconds: 1_000_000_000, ownerOf: { $0 })
    #expect(top.map(\.ownerPID) == [2], "pid 1's counter went down (reused), pid 3 had no baseline")
}

@Test func topAppsHonourTheLimitTheFloorAndTieOrder() {
    var before: [Int32: UInt64] = [:], after: [Int32: UInt64] = [:]
    for pid in Int32(1)...8 { before[pid] = 0; after[pid] = 100_000_000 }      // eight apps at 10%
    after[9] = 1; before[9] = 0                                                   // a trace, under the floor
    let top = TopApps.usage(before: before, after: after, wallNanoseconds: 1_000_000_000, ownerOf: { $0 }, limit: 3)
    #expect(top.map(\.ownerPID) == [1, 2, 3], "ties go to the lower pid, and the floor drops pid 9")
}

@Test func topAppsHandleNoTimeAndNoLimit() {
    #expect(TopApps.usage(before: [1: 0], after: [1: 10], wallNanoseconds: 0, ownerOf: { $0 }).isEmpty)
    #expect(TopApps.usage(before: [1: 0], after: [1: 1_000_000_000], wallNanoseconds: 1_000_000_000, ownerOf: { $0 }, limit: 0).isEmpty)
    #expect(TopApps.usage(before: [:], after: [:], wallNanoseconds: 1, ownerOf: { $0 }).isEmpty)
}

@Test func topAppsPercentText() {
    #expect(TopApps.percentText(0.7) == "<1%")
    #expect(TopApps.percentText(7.4) == "7%")
    #expect(TopApps.percentText(142.5) == "143%")
    #expect(TopApps.percentText(.nan) == "0%")
}

@Test func aSegmentThatWouldDrawTheSameIsSkippedButARealChangeIsNot() {
    func bars(cpuTotal: Double, text: Bool = true) -> [ReadoutSegment] {
        SystemReadout.segments(for: [.cpu], style: text ? .both : .bars,
                               snapshot: SystemSnapshot(cpu: cpu(cpuTotal)))
    }
    // The default text style has no fraction: the same rounded percent is the same drawing.
    let words = SystemReadout.segments(for: [.cpu, .memory], style: .text,
                                       snapshot: SystemSnapshot(cpu: cpu(0.031), memory: memory(pressure: .normal)))
    let again = SystemReadout.segments(for: [.cpu, .memory], style: .text,
                                       snapshot: SystemSnapshot(cpu: cpu(0.032), memory: memory(pressure: .normal)))
    #expect(words.drawSame(as: again, barSteps: 26))
    let other = SystemReadout.segments(for: [.cpu, .memory], style: .text,
                                       snapshot: SystemSnapshot(cpu: cpu(0.07), memory: memory(pressure: .normal)))
    #expect(!words.drawSame(as: other, barSteps: 26))
    // A bar moves only when the fill changes by a device pixel.
    #expect(bars(cpuTotal: 0.300, text: false).drawSame(as: bars(cpuTotal: 0.305, text: false), barSteps: 26))
    #expect(!bars(cpuTotal: 0.30).drawSame(as: bars(cpuTotal: 0.36), barSteps: 26))
    // A different number of segments, or a value arriving where there was none, is a change.
    #expect(!words.drawSame(as: Array(words.dropLast()), barSteps: 26))
    let none = SystemReadout.segments(for: [.cpu], style: .both, snapshot: nil)
    #expect(!none.drawSame(as: bars(cpuTotal: 0.3), barSteps: 26))
    // The tone is part of the picture.
    let calm = SystemReadout.segments(for: [.memory], style: .text, snapshot: SystemSnapshot(memory: memory(pressure: .normal)))
    let tight = SystemReadout.segments(for: [.memory], style: .text, snapshot: SystemSnapshot(memory: memory(pressure: .critical)))
    #expect(!calm.drawSame(as: tight, barSteps: 26))
}
