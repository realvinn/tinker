import Foundation

/// What System Monitor can show. A consumer subscribes to a set of these, and the sampler reads
/// only the union of what the due consumers asked for: a menu-bar readout of CPU and memory never
/// pays for the temperature sensors.
public enum SystemReading: String, CaseIterable, Sendable, Hashable {
    case cpu, memory, temperature, battery, network, disk

    public var title: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return "Memory"
        case .temperature: return "Temperature"
        case .battery: return "Battery"
        case .network: return "Network"
        case .disk: return "Disk"
        }
    }

    /// The label in a narrow place (the menu-bar readout).
    public var shortTitle: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return "MEM"
        case .temperature: return "TEMP"
        case .battery: return "BAT"
        case .network: return "NET"
        case .disk: return "DISK"
        }
    }

    /// An SF Symbol that exists on macOS 26 and 27 (checked against the catalogue).
    public var symbol: String {
        switch self {
        case .cpu: return "cpu"
        case .memory: return "memorychip"
        case .temperature: return "thermometer.medium"
        case .battery: return "battery.100percent"
        case .network: return "network"
        case .disk: return "internaldrive"
        }
    }

    /// True when the reading is a rate, so it needs two samples before it has a value.
    public var needsTwoSamples: Bool { self == .cpu || self == .network }

    /// The least time between two reads of this reading from the hardware, however often a
    /// consumer asks: between reads it is handed the last value. Zero for the cheap ones, which
    /// are read every time they are due. The two slow ones change slowly as well: the temperature
    /// sensors take 58-82 ms for one pass over an M1's 57 HID services, and the boot volume's free
    /// space (which asks what macOS could purge) 7-39 ms, against well under a millisecond each
    /// for CPU, memory, network and battery. At the open menu's 1 s that was up to a tenth of a
    /// core spent on two numbers that had not moved.
    public var minimumReadInterval: TimeInterval {
        switch self {
        case .temperature, .disk: return 5
        case .cpu, .memory, .battery, .network: return 0
        }
    }
}

// MARK: Raw counters

/// One core's tick counters from `host_processor_info`. They are free-running 32-bit counts, so a
/// difference is taken with wrapping arithmetic.
public struct CoreTicks: Equatable, Sendable {
    public var user: UInt32, system: UInt32, idle: UInt32, nice: UInt32
    public init(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32) {
        self.user = user; self.system = system; self.idle = idle; self.nice = nice
    }
}

/// The class of a core on Apple Silicon (`cluster-type` in the device tree, or the order of
/// `hw.perflevelN`). Intel and anything unrecognised is `.unknown`, which shows as plain cores.
public enum CoreKind: String, Sendable, Hashable {
    case efficiency, performance, unknown

    public var title: String {
        switch self {
        case .efficiency: return "Efficiency cores"
        case .performance: return "Performance cores"
        case .unknown: return "Cores"
        }
    }

    /// Order in a list: efficiency first, as the cores are numbered.
    var sortOrder: Int {
        switch self { case .efficiency: return 0; case .performance: return 1; case .unknown: return 2 }
    }
}

public struct CPUCounters: Equatable, Sendable {
    public var cores: [CoreTicks]
    /// One kind per core, same order; empty (or the wrong length) means unknown.
    public var kinds: [CoreKind]
    public init(cores: [CoreTicks], kinds: [CoreKind] = []) { self.cores = cores; self.kinds = kinds }
}

/// Memory counters in pages, as `host_statistics64` reports them, plus the sizes and the kernel's
/// pressure level. The collector copies; nothing here interprets.
public struct MemoryCounters: Equatable, Sendable {
    public var pageSize: UInt64
    public var totalBytes: UInt64
    public var freePages: UInt64
    public var activePages: UInt64
    public var inactivePages: UInt64
    public var wiredPages: UInt64
    public var compressedPages: UInt64
    public var purgeablePages: UInt64
    public var internalPages: UInt64
    public var externalPages: UInt64
    public var swapUsedBytes: UInt64
    public var swapTotalBytes: UInt64
    /// `kern.memorystatus_vm_pressure_level`: 1 normal, 2 warning, 4 critical. Nil when unreadable.
    public var pressureLevel: Int?
    /// `kern.memorystatus_level`: the percentage of memory the kernel counts as available.
    public var availablePercent: Int?

    public init(pageSize: UInt64, totalBytes: UInt64, freePages: UInt64, activePages: UInt64,
                inactivePages: UInt64, wiredPages: UInt64, compressedPages: UInt64,
                purgeablePages: UInt64, internalPages: UInt64, externalPages: UInt64,
                swapUsedBytes: UInt64 = 0, swapTotalBytes: UInt64 = 0,
                pressureLevel: Int? = nil, availablePercent: Int? = nil) {
        self.pageSize = pageSize; self.totalBytes = totalBytes; self.freePages = freePages
        self.activePages = activePages; self.inactivePages = inactivePages
        self.wiredPages = wiredPages; self.compressedPages = compressedPages
        self.purgeablePages = purgeablePages; self.internalPages = internalPages
        self.externalPages = externalPages; self.swapUsedBytes = swapUsedBytes
        self.swapTotalBytes = swapTotalBytes; self.pressureLevel = pressureLevel
        self.availablePercent = availablePercent
    }
}

/// Cumulative bytes through one network interface (64-bit, from the routing-table interface list).
public struct InterfaceCounters: Equatable, Sendable {
    public var bytesIn: UInt64, bytesOut: UInt64
    public init(bytesIn: UInt64, bytesOut: UInt64) { self.bytesIn = bytesIn; self.bytesOut = bytesOut }
}

/// Physical interfaces only, keyed by BSD name. Virtual ones (VPN tunnels, bridges, loopback,
/// AirDrop's awdl) are the collector's business to leave out (`NetworkInterfaces.isPhysical`).
public struct NetworkCounters: Equatable, Sendable {
    public var interfaces: [String: InterfaceCounters]
    public init(interfaces: [String: InterfaceCounters]) { self.interfaces = interfaces }
}

/// The battery and the adapter, as read from IOPowerSources and the AppleSmartBattery registry
/// entry. Every optional is nil when the Mac does not say.
public struct BatteryState: Equatable, Sendable {
    public var percent: Int
    public var isCharging: Bool
    public var isOnAdapter: Bool
    public var isFullyCharged: Bool
    /// Minutes the system estimates until empty / full; nil while it is still working it out.
    public var minutesToEmpty: Int?
    public var minutesToFull: Int?
    /// Signed battery power in watts: positive charging, negative discharging.
    public var batteryWatts: Double?
    /// What the whole Mac is drawing from the adapter, in watts, when plugged in.
    public var inputWatts: Double?
    /// The adapter's rating in watts.
    public var adapterWatts: Int?
    public var cycleCount: Int?
    /// Full-charge capacity as a percentage of the design capacity.
    public var healthPercent: Int?

    public init(percent: Int, isCharging: Bool, isOnAdapter: Bool, isFullyCharged: Bool = false,
                minutesToEmpty: Int? = nil, minutesToFull: Int? = nil, batteryWatts: Double? = nil,
                inputWatts: Double? = nil, adapterWatts: Int? = nil, cycleCount: Int? = nil,
                healthPercent: Int? = nil) {
        self.percent = percent; self.isCharging = isCharging; self.isOnAdapter = isOnAdapter
        self.isFullyCharged = isFullyCharged; self.minutesToEmpty = minutesToEmpty
        self.minutesToFull = minutesToFull; self.batteryWatts = batteryWatts
        self.inputWatts = inputWatts; self.adapterWatts = adapterWatts
        self.cycleCount = cycleCount; self.healthPercent = healthPercent
    }
}

public struct DiskCounters: Equatable, Sendable {
    public var availableBytes: UInt64
    public var totalBytes: UInt64
    public init(availableBytes: UInt64, totalBytes: UInt64) {
        self.availableBytes = availableBytes; self.totalBytes = totalBytes
    }
}

/// One temperature sensor service: its product name and the value in degrees Celsius.
public struct SensorValue: Equatable, Sendable {
    public var name: String
    public var celsius: Double
    public init(name: String, celsius: Double) { self.name = name; self.celsius = celsius }
}

/// What one pass of the collector read: only the readings asked for are non-nil, and a reading the
/// Mac cannot give (no battery, no sensors) stays nil too.
public struct RawSample: Equatable, Sendable {
    /// Monotonic seconds when the pass was taken (the scheduler's clock). Only differences matter.
    public var at: TimeInterval
    public var cpu: CPUCounters?
    public var memory: MemoryCounters?
    public var network: NetworkCounters?
    public var battery: BatteryState?
    public var disk: DiskCounters?
    public var sensors: [SensorValue]?

    public init(at: TimeInterval, cpu: CPUCounters? = nil, memory: MemoryCounters? = nil,
                network: NetworkCounters? = nil, battery: BatteryState? = nil,
                disk: DiskCounters? = nil, sensors: [SensorValue]? = nil) {
        self.at = at; self.cpu = cpu; self.memory = memory; self.network = network
        self.battery = battery; self.disk = disk; self.sensors = sensors
    }
}

// MARK: Computed readings

public struct ClusterLoad: Equatable, Sendable {
    public var kind: CoreKind
    /// 0...1, the average of the cluster's cores.
    public var load: Double
    public var coreCount: Int
}

public struct CPULoad: Equatable, Sendable {
    /// 0...1 across all cores.
    public var total: Double
    public var user: Double
    public var system: Double
    /// One load per core (0...1), in core order.
    public var perCore: [Double]
    /// Efficiency before performance; a single `.unknown` cluster when the kinds are not known.
    public var clusters: [ClusterLoad]
}

public enum MemoryPressure: String, Equatable, Sendable {
    case normal, warning, critical

    /// From `kern.memorystatus_vm_pressure_level` (DISPATCH_MEMORYPRESSURE_NORMAL 1, WARN 2,
    /// CRITICAL 4). A level that is missing or not one of those reads as normal rather than as an
    /// alarm: the sysctl has not been seen to say anything else.
    public init(kernelLevel: Int?) {
        switch kernelLevel {
        case 2: self = .warning
        case 4: self = .critical
        default: self = .normal
        }
    }

    public var title: String {
        switch self { case .normal: return "Normal"; case .warning: return "Warning"; case .critical: return "Critical" }
    }
}

public struct MemoryUsage: Equatable, Sendable {
    /// Activity Monitor's "Memory Used": app memory + wired + compressed.
    public var usedBytes: UInt64
    public var totalBytes: UInt64
    /// App memory: anonymous pages less the purgeable ones.
    public var appBytes: UInt64
    public var wiredBytes: UInt64
    public var compressedBytes: UInt64
    /// File cache: pages the system can drop at once.
    public var cachedBytes: UInt64
    public var swapUsedBytes: UInt64
    public var swapTotalBytes: UInt64
    public var pressure: MemoryPressure
    /// 0...1
    public var usedFraction: Double { totalBytes == 0 ? 0 : min(1, Double(usedBytes) / Double(totalBytes)) }
}

public struct NetworkRate: Equatable, Sendable {
    public var downBytesPerSecond: Double
    public var upBytesPerSecond: Double
}

public struct TemperatureReading: Equatable, Sendable {
    /// The CPU or SoC die average, in degrees Celsius.
    public var cpu: Double?
    public var battery: Double?
    /// The hottest sensor of any kind.
    public var hottest: Double?
    public var isEmpty: Bool { cpu == nil && battery == nil && hottest == nil }
}

/// One moment of readings. A property is nil when it was not asked for, cannot be read on this
/// Mac, or (CPU and network) does not have its second sample yet.
public struct SystemSnapshot: Equatable, Sendable {
    public var at: TimeInterval
    public var cpu: CPULoad?
    public var memory: MemoryUsage?
    public var temperature: TemperatureReading?
    public var battery: BatteryState?
    public var network: NetworkRate?
    public var disk: DiskCounters?

    public init(at: TimeInterval = 0, cpu: CPULoad? = nil, memory: MemoryUsage? = nil,
                temperature: TemperatureReading? = nil, battery: BatteryState? = nil,
                network: NetworkRate? = nil, disk: DiskCounters? = nil) {
        self.at = at; self.cpu = cpu; self.memory = memory; self.temperature = temperature
        self.battery = battery; self.network = network; self.disk = disk
    }

    /// The same moment with only `readings` kept: what one subscriber is handed.
    public func restricted(to readings: Set<SystemReading>) -> SystemSnapshot {
        SystemSnapshot(at: at,
                       cpu: readings.contains(.cpu) ? cpu : nil,
                       memory: readings.contains(.memory) ? memory : nil,
                       temperature: readings.contains(.temperature) ? temperature : nil,
                       battery: readings.contains(.battery) ? battery : nil,
                       network: readings.contains(.network) ? network : nil,
                       disk: readings.contains(.disk) ? disk : nil)
    }

    public func has(_ reading: SystemReading) -> Bool {
        switch reading {
        case .cpu: return cpu != nil
        case .memory: return memory != nil
        case .temperature: return temperature != nil
        case .battery: return battery != nil
        case .network: return network != nil
        case .disk: return disk != nil
        }
    }
}
