import Darwin
import Foundation
import IOKit
import IOKit.ps
import TinkerCore

/// The raw readings behind System Monitor: thin wrappers over host_processor_info, host_statistics64,
/// sysctl, the IFMIB interface table, IOPowerSources, the AppleSmartBattery registry entry, volume
/// resource values and the HID temperature sensors. Everything arithmetic is `SystemMath`'s; this
/// file only reads and copies.
///
/// Called only on the sampler's queue (never main), so a slow read (the sensors take a few tens
/// of milliseconds, the disk about ten) costs the UI nothing, and the sampler asks for those two
/// no more than about every 5 s (`SystemReading.minimumReadInterval`). A reading the Mac cannot give is nil and stays nil: no
/// retries, no warnings in the UI. Verified on an Apple M1 running macOS 27.2 with throwaway
/// read-only probes; see the unit's report for the numbers.
final class HardwareCollector: SystemCollecting {
    /// One send right for the whole run: each `mach_host_self()` call adds a reference.
    private let host = mach_host_self()
    private var coreKinds: [CoreKind]?
    private var sensors: HIDTemperatureSensors?
    /// The sensors could not be opened this run: do not retry (a dlopen, a client and a service
    /// scan) on every pass of a Mac that has none. Cleared by `end()`, so a fresh run tries again.
    private var sensorsUnavailable = false

    func begin() {}

    deinit { mach_port_deallocate(mach_task_self_, host) }

    /// Drops the handles opened for sampling (the HID client and its services). The core kinds
    /// are not a handle, just a few bytes read once, and stay for the next run.
    func end() {
        sensors = nil   // releases the client and its services with it
        sensorsUnavailable = false
    }

    func collect(_ readings: Set<SystemReading>, at: TimeInterval) -> RawSample {
        var raw = RawSample(at: at)
        if readings.contains(.cpu) { raw.cpu = readCPU() }
        if readings.contains(.memory) { raw.memory = readMemory() }
        if readings.contains(.network) { raw.network = readNetwork() }
        if readings.contains(.battery) { raw.battery = BatteryReader.read() }
        if readings.contains(.disk) { raw.disk = readDisk() }
        if readings.contains(.temperature) { raw.sensors = readTemperatures() }
        return raw
    }

    // MARK: CPU

    private func readCPU() -> CPUCounters? {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer {
            // The array is mapped into this process by the call and is ours to free.
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                          vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.size))
        }
        let stride = Int(CPU_STATE_MAX)
        let cores = (0..<Int(count)).map { core in
            CoreTicks(user: UInt32(bitPattern: info[core * stride + Int(CPU_STATE_USER)]),
                      system: UInt32(bitPattern: info[core * stride + Int(CPU_STATE_SYSTEM)]),
                      idle: UInt32(bitPattern: info[core * stride + Int(CPU_STATE_IDLE)]),
                      nice: UInt32(bitPattern: info[core * stride + Int(CPU_STATE_NICE)]))
        }
        if coreKinds == nil { coreKinds = Self.readCoreKinds(count: cores.count) }
        return CPUCounters(cores: cores, kinds: coreKinds ?? [])
    }

    /// Which cores are efficiency and which performance. The device tree names each CPU's cluster
    /// (`cluster-type` "E" or "P" on `IODeviceTree:/cpus/cpuN`), which also covers a chip whose
    /// efficiency cores are not numbered first. Nil when it says nothing (Intel): the cores then
    /// show as one group.
    private static func readCoreKinds(count: Int) -> [CoreKind] {
        var kinds: [CoreKind] = []
        for index in 0..<count {
            let entry = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus/cpu\(index)")
            guard entry != 0 else { return [] }
            defer { IOObjectRelease(entry) }
            let value = IORegistryEntryCreateCFProperty(entry, "cluster-type" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Data
            switch value?.first {
            case UInt8(ascii: "E"): kinds.append(.efficiency)
            case UInt8(ascii: "P"): kinds.append(.performance)
            default: kinds.append(.unknown)
            }
        }
        return kinds
    }

    // MARK: Memory

    private func readMemory() -> MemoryCounters? {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let pageSize: UInt64 = Self.sysctlValue("hw.pagesize") ?? 16_384
        let total: UInt64 = Self.sysctlValue("hw.memsize") ?? 0
        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        let haveSwap = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0
        let level: Int32? = Self.sysctlValue("kern.memorystatus_vm_pressure_level")
        let available: Int32? = Self.sysctlValue("kern.memorystatus_level")
        return MemoryCounters(
            pageSize: pageSize, totalBytes: total,
            freePages: UInt64(stats.free_count), activePages: UInt64(stats.active_count),
            inactivePages: UInt64(stats.inactive_count), wiredPages: UInt64(stats.wire_count),
            compressedPages: UInt64(stats.compressor_page_count), purgeablePages: UInt64(stats.purgeable_count),
            internalPages: UInt64(stats.internal_page_count), externalPages: UInt64(stats.external_page_count),
            swapUsedBytes: haveSwap ? swap.xsu_used : 0, swapTotalBytes: haveSwap ? swap.xsu_total : 0,
            pressureLevel: level.map(Int.init), availablePercent: available.map(Int.init))
    }

    private static func sysctlValue<T: FixedWidthInteger>(_ name: String) -> T? {
        var value: T = 0
        var size = MemoryLayout<T>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? value : nil
    }

    // MARK: Network

    /// Cumulative bytes per physical interface from the IFMIB table. Not `getifaddrs`: its counters
    /// are 32-bit and wrap every 4 GiB (seen on this Mac, mid-download), and the interface-list
    /// routing message turned out to carry the same 32-bit layout. IFMIB's `if_data64` matches
    /// `netstat -ib`.
    private func readNetwork() -> NetworkCounters? {
        guard let count: Int32 = Self.sysctlValue("net.link.generic.system.ifcount"), count > 0 else { return nil }
        var interfaces: [String: InterfaceCounters] = [:]
        var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
        for index in 1...Int(count) {
            // The name first, so the virtual interfaces cost one cheap lookup, not a table read.
            guard if_indextoname(UInt32(index), &name) != nil,
                  NetworkInterfaces.isPhysical(name: String(cString: name)) else { continue }
            var mib: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, Int32(index), IFDATA_GENERAL]
            var data = ifmibdata()
            var size = MemoryLayout<ifmibdata>.size
            guard sysctl(&mib, UInt32(mib.count), &data, &size, nil, 0) == 0 else { continue }
            interfaces[String(cString: name)] = InterfaceCounters(bytesIn: data.ifmd_data.ifi_ibytes,
                                                                  bytesOut: data.ifmd_data.ifi_obytes)
        }
        return NetworkCounters(interfaces: interfaces)
    }

    // MARK: Disk

    /// The boot volume's space, "available for important usage" (what Finder counts: free plus
    /// what macOS would purge). Falls back to plain available space.
    private func readDisk() -> DiskCounters? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
              let total = values.volumeTotalCapacity, total > 0 else { return nil }
        let available = values.volumeAvailableCapacityForImportantUsage
            ?? values.volumeAvailableCapacity.map(Int64.init) ?? 0
        return DiskCounters(availableBytes: UInt64(max(0, available)), totalBytes: UInt64(total))
    }

    // MARK: Temperature

    private func readTemperatures() -> [SensorValue]? {
        if sensors == nil, !sensorsUnavailable {
            sensors = HIDTemperatureSensors.open()
            sensorsUnavailable = sensors == nil
        }
        return sensors?.read()
    }
}

// MARK: - Battery

/// IOPowerSources for the percentage, state and time estimates; the AppleSmartBattery registry
/// entry for what it does not carry (current and voltage for watts, the adapter's input power,
/// cycles, capacity). Each read is a cached-property lookup, not a hardware round trip.
enum BatteryReader {
    static func read() -> BatteryState? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        var description: [String: Any]?
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  d[kIOPSIsPresentKey] as? Bool ?? true else { continue }
            description = d
            break
        }
        guard let description else { return nil }   // a Mac without a battery
        let current = description[kIOPSCurrentCapacityKey] as? Int ?? 0
        let maximum = max(1, description[kIOPSMaxCapacityKey] as? Int ?? 100)
        let onAdapter = (description[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
        let registry = registryProperties()

        var state = BatteryState(
            percent: min(100, max(0, Int((Double(current) / Double(maximum) * 100).rounded()))),
            isCharging: description[kIOPSIsChargingKey] as? Bool ?? false,
            isOnAdapter: onAdapter,
            isFullyCharged: description[kIOPSIsChargedKey] as? Bool ?? false,
            minutesToEmpty: SystemMath.validMinutes(description[kIOPSTimeToEmptyKey] as? Int),
            minutesToFull: SystemMath.validMinutes(description[kIOPSTimeToFullChargeKey] as? Int))

        if let registry {
            if let amps = (registry["Amperage"] as? NSNumber)?.uint64Value,
               let volts = (registry["Voltage"] as? NSNumber)?.int64Value, volts > 0 {
                state.batteryWatts = SystemMath.batteryWatts(milliamps: SystemMath.signedCurrent(amps), millivolts: volts)
            }
            state.cycleCount = (registry["CycleCount"] as? NSNumber)?.intValue
            if let telemetry = registry["PowerTelemetryData"] as? [String: Any],
               let milliwatts = (telemetry["SystemPowerIn"] as? NSNumber)?.doubleValue, onAdapter {
                state.inputWatts = milliwatts / 1_000
            }
            if let data = registry["BatteryData"] as? [String: Any],
               let design = (data["DesignCapacity"] as? NSNumber)?.doubleValue, design > 0,
               let full = (data["NominalChargeCapacity"] as? NSNumber)?.doubleValue
                ?? (data["AppleRawMaxCapacity"] as? NSNumber)?.doubleValue, full > 0 {
                state.healthPercent = min(100, Int((full / design * 100).rounded()))
            }
        }
        if onAdapter, let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] {
            state.adapterWatts = (adapter[kIOPSPowerAdapterWattsKey] as? NSNumber)?.intValue
        }
        return state
    }

    private static func registryProperties() -> [String: Any]? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dictionary = properties?.takeRetainedValue() as? [String: Any] else { return nil }
        return dictionary
    }
}

// MARK: - Temperature sensors

/// The Apple Silicon temperature sensors, through the HID event system. Private API: the functions
/// are looked up with `dlsym` at run time, so a macOS that drops or renames one just leaves the
/// temperature reading absent (`open()` returns nil) and Tinker still launches. The services stay
/// open for as long as someone is sampling (the sampler ends the collector with its last
/// subscriber, which drops this object and with it the client and the services).
///
/// What it reads: services with primary usage page 0xFF00 and usage 5 (temperature sensors),
/// `kIOHIDEventTypeTemperature` (15), field `15 << 16`. On the M1 that is 57 sensors; the
/// `tdie` ones are the CPU/SoC dies and the `gas gauge battery` ones the battery.
final class HIDTemperatureSensors {
    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias SetMatchingFn = @convention(c) (CFTypeRef, CFDictionary) -> Int32
    private typealias CopyServicesFn = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias CopyEventFn = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    private typealias GetFloatFn = @convention(c) (CFTypeRef, Int32) -> Double
    private typealias CopyPropertyFn = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?

    private static let temperatureEventType: Int64 = 15
    private static let temperatureField: Int32 = 15 << 16

    private let client: CFTypeRef
    private let services: [(service: CFTypeRef, name: String)]
    private let copyEvent: CopyEventFn
    private let getFloat: GetFloatFn

    private init(client: CFTypeRef, services: [(CFTypeRef, String)], copyEvent: @escaping CopyEventFn,
                 getFloat: @escaping GetFloatFn) {
        self.client = client
        self.services = services
        self.copyEvent = copyEvent
        self.getFloat = getFloat
    }

    static func open() -> HIDTemperatureSensors? {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else { return nil }
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: type) }
        }
        guard let create = symbol("IOHIDEventSystemClientCreate", as: CreateFn.self),
              let setMatching = symbol("IOHIDEventSystemClientSetMatching", as: SetMatchingFn.self),
              let copyServices = symbol("IOHIDEventSystemClientCopyServices", as: CopyServicesFn.self),
              let copyEvent = symbol("IOHIDServiceClientCopyEvent", as: CopyEventFn.self),
              let getFloat = symbol("IOHIDEventGetFloatValue", as: GetFloatFn.self),
              let copyProperty = symbol("IOHIDServiceClientCopyProperty", as: CopyPropertyFn.self),
              let client = create(kCFAllocatorDefault)?.takeRetainedValue() else { return nil }
        let matching: [String: Any] = ["PrimaryUsagePage": 0xFF00, "PrimaryUsage": 5]
        _ = setMatching(client, matching as CFDictionary)
        guard let found = copyServices(client)?.takeRetainedValue() as [AnyObject]?, !found.isEmpty else { return nil }
        let services = found.map { service -> (CFTypeRef, String) in
            let name = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String ?? ""
            return (service, name)
        }
        return HIDTemperatureSensors(client: client, services: services, copyEvent: copyEvent, getFloat: getFloat)
    }

    func read() -> [SensorValue] {
        services.compactMap { entry in
            guard let event = copyEvent(entry.service, Self.temperatureEventType, 0, 0)?.takeRetainedValue() else { return nil }
            return SensorValue(name: entry.name, celsius: getFloat(event, Self.temperatureField))
        }
    }
}
