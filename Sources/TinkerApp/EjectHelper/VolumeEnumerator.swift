import Foundation

/// A mounted volume that looks safe to offer for ejecting (removable/ejectable media,
/// not internal fixed disks).
struct EjectableVolume: Identifiable, Equatable {
    let name: String
    let mountURL: URL
    var id: String { mountURL.path }
}

/// Enumerates currently-mounted volumes and filters down to the ones a user could
/// reasonably want to eject (USB drives, SD cards, disk images, network shares, …).
struct VolumeEnumerator {
    func ejectableVolumes() -> [EjectableVolume] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsEjectableKey,
                                      .volumeIsRemovableKey, .volumeIsInternalKey]
        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) else {
            return []
        }

        var volumes: [EjectableVolume] = []
        for url in urls {
            guard url.path != "/" else { continue }   // never offer the boot volume
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            let isEjectable = values.volumeIsEjectable ?? false
            let isRemovable = values.volumeIsRemovable ?? false
            // External SSD/NVMe enclosures aren't flagged removable/ejectable by
            // macOS, but they're external and safe to eject — key off "not internal".
            let isExternal = (values.volumeIsInternal == false)
            guard isEjectable || isRemovable || isExternal else { continue }

            let name = values.volumeName ?? url.lastPathComponent
            volumes.append(EjectableVolume(name: name, mountURL: url))
        }
        return volumes
    }
}
