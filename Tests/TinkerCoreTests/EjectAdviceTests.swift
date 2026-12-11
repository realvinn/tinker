import Testing
@testable import TinkerCore

@Test func physicalDiskOfAnAPFSVolumeIsTheDriveUnderItsContainer() {
    // /Volumes/External (1TB), as IOKit lists it: volume, container disk, partition, drive.
    let chain: [(bsdName: String?, isWhole: Bool)] = [
        ("disk5s1", false), ("disk5", true), ("disk4s2", false), ("disk4", true),
    ]
    #expect(EjectAdvice.physicalDisk(mediaChain: chain) == "disk4")
}

@Test func physicalDiskOfAPlainPartitionIsItsWholeDisk() {
    #expect(EjectAdvice.physicalDisk(mediaChain: [("disk6s1", false), ("disk6", true)]) == "disk6")
    #expect(EjectAdvice.physicalDisk(mediaChain: [("disk6s1", false)]) == nil)
    #expect(EjectAdvice.physicalDisk(mediaChain: []) == nil)
}

@Test func unmountedOnlyIsSafeToUnplugOnlyWithNothingElseMounted() {
    let alone = EjectAdvice.unmountedOnlyMessage(volume: "STICK", otherVolumes: [], isDiskImage: false)
    #expect(alone.contains("safe to unplug"))
    for others in [["BACKUP"], ["BACKUP", "PHOTOS", "EFI Tools"]] {
        let message = EjectAdvice.unmountedOnlyMessage(volume: "STICK", otherVolumes: others, isDiskImage: false)
        #expect(!message.contains("safe to unplug"))
        #expect(message.contains("before unplugging"))
    }
    let unknown = EjectAdvice.unmountedOnlyMessage(volume: "STICK", otherVolumes: nil, isDiskImage: false)
    #expect(!unknown.contains("safe to unplug"))
    #expect(unknown.contains("other volumes"))
}

@Test func unmountedOnlyNamesTheVolumesStillMounted() {
    #expect(EjectAdvice.unmountedOnlyMessage(volume: "A", otherVolumes: ["B"], isDiskImage: false)
        == "Unmounted A, but the drive wasn't ejected: B on it is still mounted. Eject it too before unplugging the drive.")
    #expect(EjectAdvice.unmountedOnlyMessage(volume: "A", otherVolumes: ["B", "C", "D"], isDiskImage: false)
        .contains("B, C and D on it are still mounted. Eject them too"))
}

@Test func unmountedOnlyNeverTalksAboutUnpluggingADiskImage() {
    for others in [nil, [], ["B"]] as [[String]?] {
        let message = EjectAdvice.unmountedOnlyMessage(volume: "Installer", otherVolumes: others, isDiskImage: true)
        #expect(!message.contains("unplug"))
        #expect(message.contains("disk image"))
    }
}
