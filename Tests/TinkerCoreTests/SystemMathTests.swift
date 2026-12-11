import Foundation
import Testing
@testable import TinkerCore

private func ticks(_ user: UInt32, _ system: UInt32, _ idle: UInt32, _ nice: UInt32 = 0) -> CoreTicks {
    CoreTicks(user: user, system: system, idle: idle, nice: nice)
}

// MARK: CPU

@Test func cpuLoadIsBusyTicksOverAllTicksPerCoreAndOverall() {
    let before = CPUCounters(cores: [ticks(0, 0, 0), ticks(0, 0, 0)])
    // Core 0: 30 user + 20 system, 50 idle (50% busy). Core 1: all idle.
    let after = CPUCounters(cores: [ticks(30, 20, 50), ticks(0, 0, 100)])
    let load = SystemMath.cpuLoad(from: before, to: after)!
    #expect(load.perCore == [0.5, 0])
    #expect(load.total == 0.25)
    #expect(load.user == 0.15)
    #expect(load.system == 0.10)
}

@Test func cpuNiceTicksCountAsBusyAndAsUserTime() {
    let before = CPUCounters(cores: [ticks(0, 0, 0)])
    let after = CPUCounters(cores: [ticks(10, 0, 80, 10)])
    let load = SystemMath.cpuLoad(from: before, to: after)!
    #expect(load.total == 0.2)
    #expect(load.user == 0.2)
}

@Test func cpuLoadSurvivesA32BitCounterWrap() {
    // The counters are free-running: 4_294_967_290 + 20 wraps to 14.
    let before = CPUCounters(cores: [ticks(UInt32.max - 5, 0, 100)])
    let after = CPUCounters(cores: [ticks(14, 0, 100)])
    let load = SystemMath.cpuLoad(from: before, to: after)!
    #expect(load.perCore == [1.0])          // 20 busy ticks, 0 idle
}

@Test func cpuLoadWithNoTicksElapsedIsIdleNotNaN() {
    let same = CPUCounters(cores: [ticks(5, 5, 5), ticks(1, 2, 3)])
    let load = SystemMath.cpuLoad(from: same, to: same)!
    #expect(load.total == 0 && load.perCore == [0, 0] && load.user == 0 && load.system == 0)
}

@Test func cpuLoadNeedsMatchingNonEmptyCoreLists() {
    let one = CPUCounters(cores: [ticks(0, 0, 0)])
    let two = CPUCounters(cores: [ticks(0, 0, 0), ticks(0, 0, 0)])
    #expect(SystemMath.cpuLoad(from: one, to: two) == nil)
    #expect(SystemMath.cpuLoad(from: CPUCounters(cores: []), to: CPUCounters(cores: [])) == nil)
}

@Test func cpuClustersGroupEfficiencyFirstAndAverageTheirCores() {
    let kinds: [CoreKind] = [.efficiency, .efficiency, .performance, .performance]
    let clusters = SystemMath.clusters(perCore: [0.4, 0.2, 0.1, 0.0], kinds: kinds)
    #expect(clusters.map(\.kind) == [.efficiency, .performance])
    #expect(clusters[0].coreCount == 2 && abs(clusters[0].load - 0.3) < 1e-9)
    #expect(clusters[1].coreCount == 2 && abs(clusters[1].load - 0.05) < 1e-9)
}

@Test func cpuClustersSortEfficiencyFirstWhateverTheCoreOrder() {
    let clusters = SystemMath.clusters(perCore: [1, 0], kinds: [.performance, .efficiency])
    #expect(clusters.map(\.kind) == [.efficiency, .performance])
}

@Test func cpuClustersFallBackToOneGroupWhenKindsAreMissingOrMismatched() {
    for kinds in [[CoreKind](), [.efficiency], [.unknown, .unknown, .unknown]] {
        let clusters = SystemMath.clusters(perCore: [0.2, 0.4, 0.6], kinds: kinds)
        #expect(clusters.count == 1 && clusters[0].kind == .unknown && clusters[0].coreCount == 3)
        #expect(abs(clusters[0].load - 0.4) < 1e-9)
    }
    #expect(SystemMath.clusters(perCore: [], kinds: []).isEmpty)
}

// MARK: Memory

private func counters(pressure: Int? = 1) -> MemoryCounters {
    // 16 KiB pages; 1 GiB = 65536 pages. Total 16 GiB.
    MemoryCounters(pageSize: 16384, totalBytes: 16 << 30, freePages: 10_000, activePages: 276_000,
                   inactivePages: 275_000, wiredPages: 130_000, compressedPages: 320_000,
                   purgeablePages: 4_000, internalPages: 368_000, externalPages: 185_000,
                   swapUsedBytes: 3 << 30, swapTotalBytes: 5 << 30, pressureLevel: pressure)
}

@Test func memoryUsedIsAppPlusWiredPlusCompressedLikeActivityMonitor() {
    let m = SystemMath.memoryUsage(counters())
    #expect(m.appBytes == (368_000 - 4_000) * 16384)
    #expect(m.usedBytes == (364_000 + 130_000 + 320_000) * 16384)
    #expect(m.wiredBytes == 130_000 * 16384 && m.compressedBytes == 320_000 * 16384)
    #expect(m.cachedBytes == (185_000 + 4_000) * 16384)
    #expect(m.swapUsedBytes == 3 << 30 && m.swapTotalBytes == 5 << 30)
    #expect(m.usedFraction > 0.7 && m.usedFraction < 0.8)
}

@Test func memoryPurgeableAboveInternalClampsInsteadOfUnderflowing() {
    var c = counters()
    c.purgeablePages = c.internalPages + 5
    #expect(SystemMath.memoryUsage(c).appBytes == 0)
}

@Test func memoryUsedFractionIsBoundedAndSafeWithNoTotal() {
    var c = counters()
    c.totalBytes = 0
    #expect(SystemMath.memoryUsage(c).usedFraction == 0)
    c.totalBytes = 1 << 20
    #expect(SystemMath.memoryUsage(c).usedFraction == 1)
}

@Test func pressureMapsTheKernelLevels() {
    #expect(MemoryPressure(kernelLevel: 1) == .normal)
    #expect(MemoryPressure(kernelLevel: 2) == .warning)
    #expect(MemoryPressure(kernelLevel: 4) == .critical)
    #expect(MemoryPressure(kernelLevel: nil) == .normal)
    #expect(MemoryPressure(kernelLevel: 3) == .normal)      // not a level the kernel reports
    #expect(MemoryPressure(kernelLevel: -1) == .normal)
    #expect(SystemMath.memoryUsage(counters(pressure: 4)).pressure == .critical)
    #expect(SystemMath.memoryUsage(counters(pressure: 2)).pressure == .warning)
}

// MARK: Network

private func net(at: TimeInterval, _ interfaces: [String: (UInt64, UInt64)]) -> RawSample {
    RawSample(at: at, network: NetworkCounters(
        interfaces: interfaces.mapValues { InterfaceCounters(bytesIn: $0.0, bytesOut: $0.1) }))
}

@Test func networkRateIsByteDeltaOverElapsedSecondsSummedAcrossInterfaces() {
    let a = net(at: 10, ["en0": (1_000, 500), "en1": (0, 0)])
    let b = net(at: 12, ["en0": (5_000, 900), "en1": (2_000, 100)])
    let rate = SystemMath.networkRate(from: a, to: b)!
    #expect(rate.downBytesPerSecond == 3_000)       // (4000 + 2000) / 2
    #expect(rate.upBytesPerSecond == 250)           // (400 + 100) / 2
}

@Test func networkRateIgnoresInterfacesThatAppearedOrVanished() {
    let a = net(at: 0, ["en0": (100, 100), "en5": (9_999, 9_999)])
    let b = net(at: 1, ["en0": (200, 150), "en7": (1_000_000, 1_000_000)])
    let rate = SystemMath.networkRate(from: a, to: b)!
    #expect(rate.downBytesPerSecond == 100 && rate.upBytesPerSecond == 50)
}

@Test func networkCounterThatWentDownIsAResetNotAHugeSpike() {
    let a = net(at: 0, ["en0": (1_000_000, 1_000_000), "en1": (0, 0)])
    let b = net(at: 1, ["en0": (10, 2_000_000), "en1": (50, 0)])
    let rate = SystemMath.networkRate(from: a, to: b)!
    #expect(rate.downBytesPerSecond == 50)           // en0's reset contributes nothing
    #expect(rate.upBytesPerSecond == 1_000_000)      // en0's out counter still moved forward
}

@Test func networkRateNeedsTimeToHavePassedAndBothCounters() {
    let a = net(at: 5, ["en0": (0, 0)])
    #expect(SystemMath.networkRate(from: a, to: net(at: 5, ["en0": (9, 9)])) == nil)
    #expect(SystemMath.networkRate(from: a, to: net(at: 4, ["en0": (9, 9)])) == nil)
    #expect(SystemMath.networkRate(from: a, to: RawSample(at: 6)) == nil)
}

@Test func onlyEnNumberInterfacesAreTreatedAsPhysical() {
    for name in ["en0", "en1", "en12"] { #expect(NetworkInterfaces.isPhysical(name: name), "\(name)") }
    for name in ["lo0", "utun4", "bridge0", "awdl0", "llw0", "ap1", "gif0", "stf0", "anpi0", "en", "enx", "en0:1", ""] {
        #expect(!NetworkInterfaces.isPhysical(name: name), "\(name)")
    }
}

// MARK: Temperature

@Test func cpuTemperatureAveragesTheTdieSensorsAndBatteryTheGasGauge() {
    let t = SystemMath.temperature(from: [
        SensorValue(name: "PMU tdie1", celsius: 50), SensorValue(name: "PMU2 tdie1", celsius: 52),
        SensorValue(name: "gas gauge battery", celsius: 30), SensorValue(name: "gas gauge battery", celsius: 32),
        SensorValue(name: "NAND CH0 temp", celsius: 42),
        SensorValue(name: "pACC MTR Temp Sensor2", celsius: 99),
    ])!
    #expect(t.cpu == 51)
    #expect(t.battery == 31)
    #expect(t.hottest == 99)
}

@Test func cpuTemperatureFallsBackToClusterSensorsThenSoc() {
    let acc = SystemMath.temperature(from: [
        SensorValue(name: "pACC MTR Temp Sensor2", celsius: 60), SensorValue(name: "eACC MTR Temp Sensor0", celsius: 40),
        SensorValue(name: "SOC MTR Temp Sensor0", celsius: 10),
    ])!
    #expect(acc.cpu == 50)
    let soc = SystemMath.temperature(from: [SensorValue(name: "PMGR SOC Die Temp Sensor0", celsius: 46)])!
    #expect(soc.cpu == 46 && soc.battery == nil && soc.hottest == 46)
}

@Test func implausibleSensorValuesAreDropped() {
    // Real values from an M1: unwired tdev sensors read minus 21.
    let t = SystemMath.temperature(from: [
        SensorValue(name: "PMU tdie1", celsius: 50), SensorValue(name: "PMU tdie2", celsius: -21.1),
        SensorValue(name: "PMU tdie3", celsius: .nan), SensorValue(name: "PMU tdie4", celsius: 0),
        SensorValue(name: "PMU tdie5", celsius: 400),
    ])!
    #expect(t.cpu == 50 && t.hottest == 50)
}

@Test func noUsableSensorsMeansNoTemperatureReading() {
    #expect(SystemMath.temperature(from: []) == nil)
    #expect(SystemMath.temperature(from: [SensorValue(name: "x", celsius: -21)]) == nil)
}

// MARK: Battery numbers

@Test func registryCurrentStoredAsUnsignedIsSignedAgain() {
    // Real value seen in AppleSmartBattery's AccumulatedBatteryDischarge-style fields.
    #expect(SystemMath.signedCurrent(18_446_744_073_709_525_775) == -25_841)
    #expect(SystemMath.signedCurrent(1_500) == 1_500)
    #expect(SystemMath.signedCurrent(0) == 0)
}

@Test func batteryWattsAreAmpsTimesVolts() {
    #expect(abs(SystemMath.batteryWatts(milliamps: -1_500, millivolts: 12_000) - -18) < 1e-9)
    #expect(abs(SystemMath.batteryWatts(milliamps: 2_000, millivolts: 12_073) - 24.146) < 1e-9)
    #expect(SystemMath.batteryWatts(milliamps: 0, millivolts: 12_073) == 0)
}

@Test func stillCalculatingMinutesAreNotAnEstimate() {
    #expect(SystemMath.validMinutes(65_535) == nil)
    #expect(SystemMath.validMinutes(0) == nil)
    #expect(SystemMath.validMinutes(-1) == nil)
    #expect(SystemMath.validMinutes(nil) == nil)
    #expect(SystemMath.validMinutes(135) == 135)
}

// MARK: Builder

private func cpuSample(at: TimeInterval, busy: UInt32, idle: UInt32) -> RawSample {
    RawSample(at: at, cpu: CPUCounters(cores: [ticks(busy, 0, idle)], kinds: [.performance]))
}

@Test func builderRatesNeedASecondSampleButInstantReadingsDoNot() {
    var b = SystemSnapshotBuilder()
    let first = b.ingest(RawSample(at: 0, cpu: cpuSample(at: 0, busy: 0, idle: 0).cpu,
                                   memory: counters(), disk: DiskCounters(availableBytes: 1, totalBytes: 2)),
                         wanted: [.cpu, .memory, .disk])
    #expect(first.cpu == nil)
    #expect(first.memory != nil && first.disk != nil)
    let second = b.ingest(cpuSample(at: 1, busy: 25, idle: 75), wanted: [.cpu])
    #expect(second.cpu?.total == 0.25)
    #expect(second.memory != nil, "a reading outside `wanted` keeps its last value")
}

@Test func builderKeepsTheLastRateForPassesCloserThanTheMinimumWindow() {
    var b = SystemSnapshotBuilder()
    b.ingest(cpuSample(at: 0, busy: 0, idle: 0), wanted: [.cpu])
    b.ingest(cpuSample(at: 1, busy: 50, idle: 50), wanted: [.cpu])
    let quick = b.ingest(cpuSample(at: 1.05, busy: 51, idle: 54), wanted: [.cpu])
    #expect(quick.cpu?.total == 0.5)
    // The baseline did not move, so the next fair pass measures from t = 1.
    let later = b.ingest(cpuSample(at: 2, busy: 60, idle: 140), wanted: [.cpu])
    #expect(later.cpu?.total == 0.1)
}

@Test func builderStartsARateOverAfterAStaleBaseline() {
    var b = SystemSnapshotBuilder()
    b.ingest(cpuSample(at: 0, busy: 0, idle: 0), wanted: [.cpu])
    b.ingest(cpuSample(at: 1, busy: 10, idle: 90), wanted: [.cpu])
    let afterGap = b.ingest(cpuSample(at: 1 + SystemSnapshotBuilder.maxBaselineAge + 1, busy: 500, idle: 500), wanted: [.cpu])
    #expect(afterGap.cpu == nil, "an average over a long gap would be a lie")
}

@Test func builderComputesNetworkRateFromConsecutivePasses() {
    var b = SystemSnapshotBuilder()
    #expect(b.ingest(net(at: 0, ["en0": (0, 0)]), wanted: [.network]).network == nil)
    let s = b.ingest(net(at: 2, ["en0": (4_000, 2_000)]), wanted: [.network])
    #expect(s.network == NetworkRate(downBytesPerSecond: 2_000, upBytesPerSecond: 1_000))
}

@Test func builderForgetDropsABaselineAndAValue() {
    var b = SystemSnapshotBuilder()
    b.ingest(net(at: 0, ["en0": (0, 0)]), wanted: [.network])
    b.ingest(net(at: 1, ["en0": (10, 10)]), wanted: [.network])
    b.forget(.network)
    #expect(b.latest.network == nil)
    #expect(b.ingest(net(at: 2, ["en0": (20, 20)]), wanted: [.network]).network == nil)
}

@Test func missingHardwareLeavesTheReadingNil() {
    var b = SystemSnapshotBuilder()
    let s = b.ingest(RawSample(at: 0), wanted: Set(SystemReading.allCases))
    #expect(s.cpu == nil && s.memory == nil && s.temperature == nil && s.battery == nil && s.network == nil && s.disk == nil)
}

@Test func snapshotRestrictedKeepsOnlyTheAskedForReadings() {
    let s = SystemSnapshot(at: 3, memory: SystemMath.memoryUsage(counters()), disk: DiskCounters(availableBytes: 1, totalBytes: 2))
    let r = s.restricted(to: [.disk])
    #expect(r.disk != nil && r.memory == nil && r.at == 3)
    #expect(s.has(.memory) && !s.has(.cpu))
}
