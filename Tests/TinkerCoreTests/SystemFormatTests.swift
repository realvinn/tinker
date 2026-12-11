import Foundation
import Testing
@testable import TinkerCore

@Test func percentRoundsClampsAndSurvivesNaN() {
    #expect(SystemFormat.percent(0) == "0%")
    #expect(SystemFormat.percent(0.234) == "23%")
    #expect(SystemFormat.percent(0.236) == "24%")
    #expect(SystemFormat.percent(1) == "100%")
    #expect(SystemFormat.percent(1.7) == "100%")
    #expect(SystemFormat.percent(-0.2) == "0%")
    #expect(SystemFormat.percent(.nan) == "0%")
    #expect(SystemFormat.percent(.infinity) == "0%")
}

@Test func memorySizesAreBinaryUnitsLabelledGB() {
    #expect(SystemFormat.memory(16 << 30) == "16.0 GB")
    #expect(SystemFormat.memory(13_336_576_000) == "12.4 GB")     // the M1 probe's 12.41 GiB
    #expect(SystemFormat.memory(1 << 30) == "1.0 GB")
    #expect(SystemFormat.memory(512 << 20) == "512 MB")
    #expect(SystemFormat.memory(0) == "0 MB")
}

@Test func diskSizesAreDecimalLikeFinder() {
    #expect(SystemFormat.disk(34_000_000_000) == "34 GB")
    #expect(SystemFormat.disk(245_107_195_904) == "245 GB")
    #expect(SystemFormat.disk(1_234_000_000_000) == "1.2 TB")
    #expect(SystemFormat.disk(512_000_000) == "512 MB")
    #expect(SystemFormat.disk(0) == "0 MB")
}

@Test func ratesScaleThroughTheUnitsWithOneDecimalBelowTen() {
    #expect(SystemFormat.rate(0) == "0 B/s")
    #expect(SystemFormat.rate(832) == "832 B/s")
    #expect(SystemFormat.rate(1_234) == "1.2 KB/s")
    #expect(SystemFormat.rate(14_400) == "14 KB/s")
    #expect(SystemFormat.rate(3_400_000) == "3.4 MB/s")
    #expect(SystemFormat.rate(125_000_000) == "125 MB/s")
    #expect(SystemFormat.rate(2_500_000_000) == "2.5 GB/s")
}

@Test func ratesHandleNegativeAndNonFiniteInput() {
    #expect(SystemFormat.rate(-5) == "0 B/s")
    #expect(SystemFormat.rate(.nan) == "0 B/s")
    #expect(SystemFormat.rate(.infinity) == "0 B/s")
}

@Test func theNineNinePointNineBoundaryDoesNotPrintTenPointZero() {
    // 9.96 KB must not render as "10.0 KB/s": from 9.95 up it is whole numbers.
    #expect(SystemFormat.rate(9_960) == "10 KB/s")
    #expect(SystemFormat.rate(9_940) == "9.9 KB/s")
}

@Test func compactRatesAreOneLetterUnits() {
    #expect(SystemFormat.compactRate(0) == "0B")
    #expect(SystemFormat.compactRate(1_234) == "1.2K")
    #expect(SystemFormat.compactRate(14_400) == "14K")
    #expect(SystemFormat.compactRate(3_400_000) == "3.4M")
}

@Test func temperatureAndWattsAndDurations() {
    #expect(SystemFormat.temperature(51.4) == "51°C")
    #expect(SystemFormat.temperature(51.5) == "52°C")
    #expect(SystemFormat.watts(9.9) == "9.9 W")
    #expect(SystemFormat.watts(-8.14) == "8.1 W")
    #expect(SystemFormat.watts(61.2) == "61 W")
    #expect(SystemFormat.duration(minutes: 0) == "0 min")
    #expect(SystemFormat.duration(minutes: 45) == "45 min")
    #expect(SystemFormat.duration(minutes: 120) == "2 h")
    #expect(SystemFormat.duration(minutes: 135) == "2 h 15 min")
}

@Test func batterySummaryCoversEveryState() {
    var b = BatteryState(percent: 80, isCharging: false, isOnAdapter: true)
    #expect(SystemFormat.batterySummary(b) == "80%, on the power adapter")       // what this Mac says right now
    b = BatteryState(percent: 45, isCharging: false, isOnAdapter: false, minutesToEmpty: 135)
    #expect(SystemFormat.batterySummary(b) == "45%, 2 h 15 min left")
    b.minutesToEmpty = 65_535
    #expect(SystemFormat.batterySummary(b) == "45%")
    b = BatteryState(percent: 62, isCharging: true, isOnAdapter: true, minutesToFull: 40)
    #expect(SystemFormat.batterySummary(b) == "62%, charging, 40 min to full")
    b.minutesToFull = nil
    #expect(SystemFormat.batterySummary(b) == "62%, charging")
    b = BatteryState(percent: 100, isCharging: false, isOnAdapter: true, isFullyCharged: true)
    #expect(SystemFormat.batterySummary(b) == "100%, fully charged")
    b = BatteryState(percent: 100, isCharging: false, isOnAdapter: true)
    #expect(SystemFormat.batterySummary(b) == "100%, fully charged")
}

@Test func batteryFlowNamesDirectionAndIgnoresARestingBattery() {
    var b = BatteryState(percent: 50, isCharging: true, isOnAdapter: true, batteryWatts: 24.1)
    #expect(SystemFormat.batteryFlow(b) == "Charging at 24 W")
    b.batteryWatts = -8.14
    #expect(SystemFormat.batteryFlow(b) == "Using 8.1 W")
    b.batteryWatts = 0.1
    #expect(SystemFormat.batteryFlow(b) == nil)
    b.batteryWatts = nil
    #expect(SystemFormat.batteryFlow(b) == nil)
}

private func snapshot() -> SystemSnapshot {
    SystemSnapshot(
        cpu: CPULoad(total: 0.23, user: 0.15, system: 0.08, perCore: [0.45, 0.4, 0.09, 0.01],
                     clusters: [ClusterLoad(kind: .efficiency, load: 0.43, coreCount: 2),
                                ClusterLoad(kind: .performance, load: 0.05, coreCount: 2)]),
        memory: MemoryUsage(usedBytes: 13_336_576_000, totalBytes: 16 << 30, appBytes: 6 << 30, wiredBytes: 2 << 30,
                            compressedBytes: 4 << 30, cachedBytes: 1 << 30, swapUsedBytes: 3 << 30, swapTotalBytes: 5 << 30,
                            pressure: .warning),
        temperature: TemperatureReading(cpu: 50.4, battery: 30.5, hottest: 51.9),
        battery: BatteryState(percent: 80, isCharging: false, isOnAdapter: true, batteryWatts: 0, inputWatts: 9.9,
                              adapterWatts: 90, cycleCount: 294, healthPercent: 87),
        network: NetworkRate(downBytesPerSecond: 1_234_000, upBytesPerSecond: 40_000),
        disk: DiskCounters(availableBytes: 34_000_000_000, totalBytes: 245_000_000_000))
}

@Test func menuRowsReadTitleDashValue() {
    let s = snapshot()
    #expect(SystemFormat.menuTitle(.cpu, s) == "CPU — 23%")
    #expect(SystemFormat.menuTitle(.memory, s) == "Memory — 12.4 GB of 16.0 GB")
    #expect(SystemFormat.menuTitle(.temperature, s) == "Temperature — CPU 50°C")
    #expect(SystemFormat.menuTitle(.battery, s) == "Battery — 80%, on the power adapter")
    #expect(SystemFormat.menuTitle(.network, s) == "Network — ↓ 1.2 MB/s  ↑ 40 KB/s")
    #expect(SystemFormat.menuTitle(.disk, s) == "Disk — 34 GB free")
}

@Test func missingReadingsShowADashNotAZero() {
    let empty = SystemSnapshot()
    for reading in SystemReading.allCases {
        #expect(SystemFormat.menuValue(reading, empty) == "—", "\(reading)")
        #expect(SystemFormat.details(reading, empty).isEmpty, "\(reading)")
    }
}

@Test func temperatureRowFallsBackWhenThereIsNoCpuFigure() {
    #expect(SystemFormat.menuValue(.temperature, SystemSnapshot(temperature: TemperatureReading(cpu: nil, battery: 30, hottest: 42)))
            == "battery 30°C")
    #expect(SystemFormat.menuValue(.temperature, SystemSnapshot(temperature: TemperatureReading(cpu: nil, battery: nil, hottest: 42)))
            == "42°C hottest")
}

@Test func detailBreakdownsListWhatEachReadingKnows() {
    let s = snapshot()
    #expect(SystemFormat.details(.cpu, s).map(\.title) ==
            ["User — 15%", "System — 8%", "Efficiency cores — 43%", "Performance cores — 5%"])
    #expect(SystemFormat.details(.memory, s).map(\.title) ==
            ["Pressure — Warning", "App memory — 6.0 GB", "Wired — 2.0 GB", "Compressed — 4.0 GB",
             "Cached files — 1.0 GB", "Swap used — 3.0 GB"])
    #expect(SystemFormat.details(.temperature, s).map(\.title) ==
            ["CPU — 50°C", "Battery — 31°C", "Hottest sensor — 52°C"])
    #expect(SystemFormat.details(.network, s).map(\.title) == ["Download — 1.2 MB/s", "Upload — 40 KB/s"])
    #expect(SystemFormat.details(.disk, s).map(\.title) == ["Free — 34 GB", "Total — 245 GB", "Used — 86%"])
}

@Test func batteryDetailsOnTheAdapterShowTheAdapterAndWhatTheMacDraws() {
    let titles = SystemFormat.details(.battery, snapshot()).map(\.title)
    #expect(titles == ["Charge — 80%", "Power source — Power adapter", "Mac is drawing — 9.9 W", "Adapter — 90 W",
                       "Capacity — 87% of new", "Charge cycles — 294"])
}

@Test func batteryDetailsOnBatteryShowTimeRemainingAndTheDrain() {
    let b = BatteryState(percent: 60, isCharging: false, isOnAdapter: false, minutesToEmpty: 200, batteryWatts: -9.5, inputWatts: 0, adapterWatts: nil)
    let titles = SystemFormat.details(.battery, SystemSnapshot(battery: b)).map(\.title)
    #expect(titles == ["Charge — 60%", "Power source — Battery", "Battery — Using 9.5 W", "Time remaining — 3 h 20 min"])
}

@Test func cpuDetailOmitsClustersOnAMacThatHasOnlyOne() {
    let c = CPULoad(total: 0.1, user: 0.06, system: 0.04, perCore: [0.1],
                    clusters: [ClusterLoad(kind: .unknown, load: 0.1, coreCount: 1)])
    #expect(SystemFormat.details(.cpu, SystemSnapshot(cpu: c)).map(\.title) == ["User — 6%", "System — 4%"])
}

@Test func swapRowIsOmittedWhenThereIsNoSwap() {
    var m = snapshot().memory!
    m.swapTotalBytes = 0
    #expect(!SystemFormat.details(.memory, SystemSnapshot(memory: m)).contains { $0.label == "Swap used" })
}

@Test func figuresThatWouldRoundToAThousandStepUpToTheNextUnit() {
    #expect(SystemFormat.rate(999.4) == "999 B/s")
    #expect(SystemFormat.rate(999.6) == "1.0 KB/s")
    #expect(SystemFormat.rate(999_600) == "1.0 MB/s")
    #expect(SystemFormat.rate(999_400) == "999 KB/s")
    #expect(SystemFormat.compactRate(999_600_000) == "1.0G")
    #expect(SystemFormat.disk(999_600_000) == "1 GB")
    #expect(SystemFormat.disk(999_400_000) == "999 MB")
    #expect(SystemFormat.disk(999_600_000_000) == "1.0 TB")
    #expect(SystemFormat.disk(999_400_000_000) == "999 GB")
    #expect(SystemFormat.memory(UInt64(1_073_741_824 * 0.9999)) == "1.0 GB")
    #expect(SystemFormat.memory(1_073_741_824 / 2) == "512 MB")
    #expect(SystemReadout.compactDisk(999_600_000_000) == "1.0T")
    #expect(SystemReadout.compactDisk(999_400_000_000) == "999G")
    #expect(SystemReadout.compactDisk(999_600_000) == "1G")
}
