import Foundation
import Testing
@testable import TinkerCore

private func player(_ pid: Int32, _ bundleID: String?, object: UInt32 = 0) -> AudioPlayer {
    AudioPlayer(pid: pid, bundleID: bundleID, processObject: object == 0 ? UInt32(pid) : object)
}

@Test func audioActivitySilentHasNoPlayers() {
    #expect(!AudioActivity.silent.isOtherAudioPlaying)
    #expect(AudioActivity.silent.pids.isEmpty && AudioActivity.silent.bundleIDs.isEmpty)
}

@Test func audioActivityPrefixMatchesChromeHelpers() {
    let a = AudioActivity(players: [player(10, "com.google.Chrome.helper")])
    #expect(a.isPlaying(bundleIDPrefix: "com.google.Chrome"))
    #expect(!a.isPlaying(bundleIDPrefix: "com.spotify.client"))
}

@Test func audioActivityPrefixIgnoresPlayersWithoutBundleIDs() {
    let a = AudioActivity(players: [player(10, nil)])      // afplay and other command-line tools
    #expect(a.isOtherAudioPlaying)
    #expect(!a.isPlaying(bundleIDPrefix: ""))              // not even the empty prefix
    #expect(a.bundleIDs.isEmpty && a.pids == [10])
}

@Test func audioActivityCollectsPidsAndBundleIDs() {
    let a = AudioActivity(players: [player(10, "com.apple.WebKit.GPU"), player(11, nil),
                                    player(12, "com.spotify.client")])
    #expect(a.pids == [10, 11, 12])
    #expect(a.bundleIDs == ["com.apple.WebKit.GPU", "com.spotify.client"])
}

@Test func audioScanDiffSplitsGoneAndNewObjects() {
    let (removed, added) = AudioActivityScan.diff(known: [5, 1, 3], current: [3, 9, 4, 9])
    #expect(removed == [1, 5])                             // their listeners get dropped
    #expect(added == [9, 4])                               // list order, each once
}

@Test func audioScanDiffOfAnUnchangedListIsEmpty() {
    let (removed, added) = AudioActivityScan.diff(known: [1, 2, 3], current: [3, 2, 1])
    #expect(removed.isEmpty && added.isEmpty)
}

@Test func audioScanDiffFromNothingTracksEverything() {
    let (removed, added) = AudioActivityScan.diff(known: [UInt32](), current: [7, 8])
    #expect(removed.isEmpty && added == [7, 8])
}

@Test func audioScanPlayersAreRunningOutputOnlyAndNeverTinker() {
    let own: Int32 = 100
    let processes: [UInt32: AudioActivityScan.Process] = [
        50: .init(pid: 30, bundleID: "com.spotify.client", runningOutput: true),
        51: .init(pid: 20, bundleID: "com.apple.Music", runningOutput: false),   // stream idle
        52: .init(pid: own, bundleID: "dev.tinker.app", runningOutput: true), // our own IO
        53: .init(pid: 10, bundleID: nil, runningOutput: true),                   // afplay
    ]
    let players = AudioActivityScan.players(processes, excluding: own)
    #expect(players == [AudioPlayer(pid: 10, bundleID: nil, processObject: 53),
                        AudioPlayer(pid: 30, bundleID: "com.spotify.client", processObject: 50)])
}

@Test func audioScanPlayersSortByPidThenObject() {
    let processes: [UInt32: AudioActivityScan.Process] = [
        9: .init(pid: 2, bundleID: "b", runningOutput: true),
        4: .init(pid: 2, bundleID: "b", runningOutput: true),
        7: .init(pid: 1, bundleID: "a", runningOutput: true),
    ]
    let objects = AudioActivityScan.players(processes, excluding: 0).map(\.processObject)
    #expect(objects == [7, 4, 9])
}
