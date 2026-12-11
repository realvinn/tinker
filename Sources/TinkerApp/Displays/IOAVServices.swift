import CoreFoundation
import Foundation
import IOKit
import TinkerCore

/// IOAVService, the private IOKit interface Apple Silicon Macs send DDC/CI through (the old
/// `IOFBCopyI2CInterfaceForBus` has no equivalent there). The four functions are resolved with
/// `dlsym` when first asked, so a macOS that renames or drops one only switches the Displays toy
/// off (`isAvailable` is false, every display is "no DDC over this connection"); nothing links to
/// them, so nothing stops Tinker launching.
///
/// Signatures as IOKit.tbd exports them (no header ships):
///
///     IOAVServiceRef IOAVServiceCreateWithService(CFAllocatorRef, io_service_t)   // +1
///     IOReturn IOAVServiceCopyEDID(IOAVServiceRef, CFDataRef *)                   // +1 out
///     IOReturn IOAVServiceReadI2C(IOAVServiceRef, uint32_t chip, uint32_t offset, void *, uint32_t)
///     IOReturn IOAVServiceWriteI2C(IOAVServiceRef, uint32_t chip, uint32_t offset, const void *, uint32_t)
enum IOAVServiceAPI {
    typealias CreateFn = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    typealias CopyEDIDFn = @convention(c) (CFTypeRef, UnsafeMutablePointer<Unmanaged<CFData>?>) -> IOReturn
    typealias ReadFn = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    typealias WriteFn = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeRawPointer, UInt32) -> IOReturn

    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        guard let address = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }   // RTLD_DEFAULT
        return unsafeBitCast(address, to: type)
    }

    static let create = symbol("IOAVServiceCreateWithService", as: CreateFn.self)
    static let copyEDID = symbol("IOAVServiceCopyEDID", as: CopyEDIDFn.self)
    static let readI2C = symbol("IOAVServiceReadI2C", as: ReadFn.self)
    static let writeI2C = symbol("IOAVServiceWriteI2C", as: WriteFn.self)

    static var isAvailable: Bool { create != nil && readI2C != nil && writeI2C != nil }
}

/// One IOAVService, wired to DDC. Not thread-safe: the monitor's own serial queue is the only
/// thing that may call it after creation.
final class IOAVServiceTransport: DDCTransport {
    private let service: CFTypeRef

    fileprivate init(service: CFTypeRef) { self.service = service }

    func write(_ bytes: [UInt8]) -> Bool {
        guard let writeI2C = IOAVServiceAPI.writeI2C else { return false }
        return bytes.withUnsafeBytes {
            guard let base = $0.baseAddress else { return false }
            return writeI2C(service, DDCPacket.chipAddress, DDCPacket.hostAddress, base, UInt32(bytes.count)) == kIOReturnSuccess
        }
    }

    func read(count: Int) -> [UInt8]? {
        guard let readI2C = IOAVServiceAPI.readI2C, count > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: count)
        let status = buffer.withUnsafeMutableBytes {
            readI2C(service, DDCPacket.chipAddress, DDCPacket.hostAddress, $0.baseAddress!, UInt32(count))
        }
        return status == kIOReturnSuccess ? buffer : nil
    }

    /// The service's EDID, as the service itself reports it (what the monitor sent).
    func edid() -> [UInt8]? {
        guard let copyEDID = IOAVServiceAPI.copyEDID else { return nil }
        var data: Unmanaged<CFData>?
        guard copyEDID(service, &data) == kIOReturnSuccess, let data else { return nil }
        return [UInt8](data.takeRetainedValue() as Data)
    }
}

/// A DDC-capable service found in the registry, with the facts the matcher needs.
struct FoundAVService {
    let transport: IOAVServiceTransport
    let facts: AVServiceFacts
}

enum IOAVServices {
    /// Every `DCPAVServiceProxy` now, with its pipe (`dispext0`), whether it is behind a connector,
    /// and its EDID. A registry walk of a handful of nodes plus one EDID read per service, so call
    /// it off the main thread. Empty when the private API is missing.
    static func enumerate() -> [FoundAVService] {
        guard IOAVServiceAPI.isAvailable, let create = IOAVServiceAPI.create else { return [] }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var found: [FoundAVService] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let handle = create(kCFAllocatorDefault, entry)?.takeRetainedValue() else { continue }
            let location = IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String
            let transport = IOAVServiceTransport(service: handle)
            let edid = transport.edid().flatMap(EDIDIdentity.parse)
            found.append(FoundAVService(
                transport: transport,
                facts: AVServiceFacts(index: found.count, endpointName: parentName(of: entry) ?? "",
                                      isExternal: location == "External", edid: edid)))
        }
        return found
    }

    /// The registry name of an entry's parent in the service plane.
    private static func parentName(of entry: io_registry_entry_t) -> String? {
        var parent: io_registry_entry_t = 0
        guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(parent) }
        var name = [CChar](repeating: 0, count: 128)
        guard IORegistryEntryGetName(parent, &name) == KERN_SUCCESS else { return nil }
        return String(cString: name)
    }
}
