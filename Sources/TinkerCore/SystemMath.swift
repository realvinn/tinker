import Foundation

/// The arithmetic behind System Monitor's readings: ticks to load, page counts to bytes, byte
/// counters to rates, sensor lists to temperatures. Pure, so every edge (a wrapped counter, a
/// core that did nothing, a sensor reading minus 21) is a test and none of it needs a Mac.
public enum SystemMath {
    // MARK: CPU

    /// Load between two tick snapshots. Nil when the two disagree about the core count (nothing
    /// sensible to compare) or there are no cores. A core whose counters did not move at all
    /// (a sample taken twice in the same tick) reads as idle rather than dividing by zero.
    public static func cpuLoad(from previous: CPUCounters, to current: CPUCounters) -> CPULoad? {
        guard !current.cores.isEmpty, previous.cores.count == current.cores.count else { return nil }
        var perCore: [Double] = []
        var user: UInt64 = 0, system: UInt64 = 0, total: UInt64 = 0
        for (before, after) in zip(previous.cores, current.cores) {
            // Free-running 32-bit counters: the wrapped difference is right across a rollover.
            let u = UInt64(after.user &- before.user)
            let s = UInt64(after.system &- before.system)
            let i = UInt64(after.idle &- before.idle)
            let n = UInt64(after.nice &- before.nice)
            let all = u + s + i + n
            perCore.append(all == 0 ? 0 : Double(u + s + n) / Double(all))
            user += u + n; system += s; total += all
        }
        let overall = total == 0 ? 0 : Double(user + system) / Double(total)
        return CPULoad(total: overall,
                       user: total == 0 ? 0 : Double(user) / Double(total),
                       system: total == 0 ? 0 : Double(system) / Double(total),
                       perCore: perCore,
                       clusters: clusters(perCore: perCore, kinds: current.kinds))
    }

    /// Cores grouped by kind, efficiency first, each cluster's load the mean of its cores. When the
    /// kinds are not known for every core there is one `.unknown` cluster holding them all.
    public static func clusters(perCore: [Double], kinds: [CoreKind]) -> [ClusterLoad] {
        guard !perCore.isEmpty else { return [] }
        guard kinds.count == perCore.count, kinds.contains(where: { $0 != .unknown }) else {
            return [ClusterLoad(kind: .unknown, load: mean(perCore), coreCount: perCore.count)]
        }
        return Dictionary(grouping: zip(kinds, perCore).map { ($0, $1) }, by: { $0.0 })
            .map { ClusterLoad(kind: $0.key, load: mean($0.value.map(\.1)), coreCount: $0.value.count) }
            .sorted { $0.kind.sortOrder < $1.kind.sortOrder }
    }

    // MARK: Memory

    /// Activity Monitor's breakdown. App memory is the anonymous pages less the purgeable ones, and
    /// "used" adds the wired and compressed pages; the file cache (`external` plus purgeable) is
    /// reported apart because the system gives it back on demand. A counter that would underflow
    /// (purgeable above internal in a torn read) clamps to zero.
    public static func memoryUsage(_ c: MemoryCounters) -> MemoryUsage {
        let page = c.pageSize
        let app = c.internalPages >= c.purgeablePages ? c.internalPages - c.purgeablePages : 0
        let used = (app + c.wiredPages + c.compressedPages) * page
        return MemoryUsage(usedBytes: used,
                           totalBytes: c.totalBytes,
                           appBytes: app * page,
                           wiredBytes: c.wiredPages * page,
                           compressedBytes: c.compressedPages * page,
                           cachedBytes: (c.externalPages + c.purgeablePages) * page,
                           swapUsedBytes: c.swapUsedBytes,
                           swapTotalBytes: c.swapTotalBytes,
                           pressure: MemoryPressure(kernelLevel: c.pressureLevel))
    }

    // MARK: Network

    /// Bytes per second between two samples, summed over the interfaces present in both. An
    /// interface that appeared or vanished in between is left out of the sum, and one whose counter
    /// went down (it was reset) contributes nothing, so a cable pulled mid-download never produces
    /// a huge negative-turned-positive spike. Nil when the clock did not move forward.
    public static func networkRate(from previous: RawSample, to current: RawSample) -> NetworkRate? {
        guard let before = previous.network, let after = current.network else { return nil }
        let dt = current.at - previous.at
        guard dt > 0 else { return nil }
        var down: UInt64 = 0, up: UInt64 = 0
        for (name, now) in after.interfaces {
            guard let was = before.interfaces[name] else { continue }
            if now.bytesIn >= was.bytesIn { down += now.bytesIn - was.bytesIn }
            if now.bytesOut >= was.bytesOut { up += now.bytesOut - was.bytesOut }
        }
        return NetworkRate(downBytesPerSecond: Double(down) / dt, upBytesPerSecond: Double(up) / dt)
    }

    // MARK: Temperature

    /// A plausible die temperature. The HID service list includes sensors that read minus 21 when
    /// they are not wired on a given chip, and NaN for one that failed.
    static func isPlausible(_ celsius: Double) -> Bool { celsius.isFinite && celsius > 0 && celsius < 150 }

    /// CPU/SoC and battery temperatures from the sensor list. The CPU figure is the mean of the
    /// `tdie` sensors where the chip has them (M1 through M2), else of the per-cluster `ACC MTR`
    /// sensors (later chips), else of the SoC die sensors; the battery figure is the mean of the
    /// gas gauge's. Nil when no sensor gave a usable value.
    public static func temperature(from sensors: [SensorValue]) -> TemperatureReading? {
        let valid = sensors.filter { isPlausible($0.celsius) }
        guard !valid.isEmpty else { return nil }
        func average(where match: (String) -> Bool) -> Double? {
            let values = valid.filter { match($0.name.lowercased()) }.map(\.celsius)
            return values.isEmpty ? nil : mean(values)
        }
        let cpu = average { $0.contains("tdie") }
            ?? average { $0.contains("acc mtr temp") }
            ?? average { $0.contains("soc") }
        let battery = average { $0.contains("gas gauge battery") }
        let reading = TemperatureReading(cpu: cpu, battery: battery, hottest: valid.map(\.celsius).max())
        return reading.isEmpty ? nil : reading
    }

    // MARK: Battery

    /// Signed watts from the registry's current (mA, signed) and voltage (mV). The registry
    /// reports a negative current as a huge unsigned number, so callers pass the raw bit pattern
    /// through `signedCurrent(_:)` first.
    public static func batteryWatts(milliamps: Int64, millivolts: Int64) -> Double {
        Double(milliamps) * Double(millivolts) / 1_000_000
    }

    /// A registry integer that may have been stored as an unsigned 64-bit value for a negative
    /// number (`18446744073709525775` is minus 25841).
    public static func signedCurrent(_ raw: UInt64) -> Int64 { Int64(bitPattern: raw) }

    /// The registry reports 65535 minutes for "still calculating"; the power source says -1 or 0.
    /// Nil for anything that is not a real estimate.
    public static func validMinutes(_ minutes: Int?) -> Int? {
        guard let minutes, minutes > 0, minutes < 65_535 else { return nil }
        return minutes
    }

    static func mean(_ values: [Double]) -> Double {
        values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
    }
}

/// Which network interfaces count as the Mac's own links. Wi-Fi, Ethernet, Thunderbolt and USB
/// adapters are `en` plus a number; everything else (loopback, VPN tunnels, bridges, AirDrop's
/// awdl, the personal-hotspot ap) either carries the same bytes a second time or is not a link
/// the user thinks of, so counting it would double what a VPN download shows.
public enum NetworkInterfaces {
    public static func isPhysical(name: String) -> Bool {
        guard name.hasPrefix("en"), name.count > 2 else { return false }
        return name.dropFirst(2).allSatisfy(\.isNumber)
    }
}

/// Turns raw samples into snapshots. Memory, battery, disk and temperature need one sample; CPU
/// and network need the one before, so their first pass produces nothing and the sampler asks for
/// a second soon after (`SystemSampler`'s warm-up). Holds the previous counters only: drop the
/// builder and nothing of the past remains.
public struct SystemSnapshotBuilder {
    /// A previous sample older than this is not a fair baseline: the next rate starts over instead
    /// of averaging across the gap. It must outlast the slowest refresh the menu-bar readout offers
    /// (60 s) with room to spare, or that readout's CPU and network would read "—" on every tick;
    /// a reading nobody wants any more is dropped by `forget` long before this matters.
    public static let maxBaselineAge: TimeInterval = 2 * TimeInterval(SystemMonitorSettings.maxRefreshSeconds) + 10
    /// Two passes closer than this keep the last rate: a difference over a few milliseconds is
    /// noise (one tick is 10 ms).
    public static let minRateWindow: TimeInterval = 0.2

    private var previousCPU: (at: TimeInterval, counters: CPUCounters)?
    private var previousNetwork: RawSample?
    public private(set) var latest = SystemSnapshot()

    public init() {}

    /// Fold one raw sample in. `wanted` is what the pass was for: a reading outside it keeps its
    /// last value untouched. Returns the updated latest snapshot.
    @discardableResult
    public mutating func ingest(_ raw: RawSample, wanted: Set<SystemReading>) -> SystemSnapshot {
        latest.at = raw.at
        if wanted.contains(.memory) { latest.memory = raw.memory.map(SystemMath.memoryUsage) }
        if wanted.contains(.battery) { latest.battery = raw.battery }
        if wanted.contains(.disk) { latest.disk = raw.disk }
        if wanted.contains(.temperature) {
            latest.temperature = raw.sensors.flatMap(SystemMath.temperature)
        }
        if wanted.contains(.cpu) { ingestCPU(raw) }
        if wanted.contains(.network) { ingestNetwork(raw) }
        return latest
    }

    private mutating func ingestCPU(_ raw: RawSample) {
        guard let counters = raw.cpu else { latest.cpu = nil; previousCPU = nil; return }
        guard let before = previousCPU, raw.at - before.at <= Self.maxBaselineAge else {
            latest.cpu = nil
            previousCPU = (raw.at, counters)
            return
        }
        guard raw.at - before.at >= Self.minRateWindow else { return }
        latest.cpu = SystemMath.cpuLoad(from: before.counters, to: counters)
        previousCPU = (raw.at, counters)
    }

    private mutating func ingestNetwork(_ raw: RawSample) {
        guard raw.network != nil else { latest.network = nil; previousNetwork = nil; return }
        guard let before = previousNetwork, raw.at - before.at <= Self.maxBaselineAge else {
            latest.network = nil
            previousNetwork = raw
            return
        }
        guard raw.at - before.at >= Self.minRateWindow else { return }
        latest.network = SystemMath.networkRate(from: before, to: raw)
        previousNetwork = raw
    }

    /// Forget everything, as when the last subscriber leaves.
    public mutating func reset() { self = SystemSnapshotBuilder() }

    /// Forget one reading's history and value (nobody wants it any more), so a later
    /// subscriber starts its rate from scratch rather than from a stale baseline.
    public mutating func forget(_ reading: SystemReading) {
        switch reading {
        case .cpu: previousCPU = nil; latest.cpu = nil
        case .network: previousNetwork = nil; latest.network = nil
        case .memory: latest.memory = nil
        case .battery: latest.battery = nil
        case .disk: latest.disk = nil
        case .temperature: latest.temperature = nil
        }
    }
}
