import Testing
@testable import TinkerCore

@Test func parsesTwoProcessesKeepingFirstPathEach() {
    let output = """
    p111
    cfoo
    n/dev/disk2s1
    p222
    cbar
    n/dev/disk2s1
    n/dev/disk2s2
    """
    let result = LSOFParser.parse(output)
    #expect(result.count == 2)
    #expect(result[0].pid == 111)
    #expect(result[0].name == "foo")
    #expect(result[0].openPath == "/dev/disk2s1")
    #expect(result[1].pid == 222)
    #expect(result[1].name == "bar")
    #expect(result[1].openPath == "/dev/disk2s1")
}

@Test func preservesCommandNameContainingSpace() {
    let output = """
    p333
    cGoogle Chrome
    n/dev/disk2s1
    """
    let result = LSOFParser.parse(output)
    #expect(result.count == 1)
    #expect(result[0].name == "Google Chrome")
}

@Test func ignoresBlankLinesAndOtherFields() {
    let output = """
    p444

    f3
    cbaz

    n/dev/disk2s1
    """
    let result = LSOFParser.parse(output)
    #expect(result.count == 1)
    #expect(result[0].name == "baz")
    #expect(result[0].openPath == "/dev/disk2s1")
}

@Test func emptyInputProducesNoResults() {
    #expect(LSOFParser.parse("").isEmpty)
}

@Test func malformedPidLineSkipsRecord() {
    let output = """
    pNaN
    cbogus
    n/dev/disk2s1
    p555
    cgood
    n/dev/disk2s1
    """
    let result = LSOFParser.parse(output)
    #expect(result.count == 1)
    #expect(result[0].pid == 555)
    #expect(result[0].name == "good")
}

// Mount-point scans (`lsof -F 0pcfn -- <mount>`) list every open file on the volume's file
// system, including working directories inside folders that were deleted: a tree walk (`+D`)
// can't reach those, which is why it found none of the 38 real blockers on the NVMe volume.

/// `lsof -F 0pcfn` output: NUL after every field, a newline after every set.
private func nulOutput(_ sets: [[String]]) -> String {
    sets.map { $0.map { $0 + "\0" }.joined() + "\n" }.joined()
}

@Test func parsesNulTerminatedMountPointScan() {
    let output = nulOutput([
        ["p24891", "cnode"], ["fcwd", "n/Volumes/External (1TB)/Code/webapp"],
        ["p24902", "cclaude"], ["fcwd", "n/Volumes/External (1TB)/Code/webapp"],
        ["f12", "n/Volumes/External (1TB)/Code/webapp/.git/index"],
    ])
    let result = LSOFParser.parse(output)
    #expect(result.map(\.pid) == [24891, 24902])
    #expect(result[0].name == "node")
    #expect(result[0].usage == .workingDirectory)
    #expect(result[0].openPath == "/Volumes/External (1TB)/Code/webapp")
    #expect(result[0].fileCount == 1)
    #expect(result[1].usage == .workingDirectory)          // the first record wins the row
    #expect(result[1].fileCount == 2)                      // but every record counts
}

@Test func nulModeKeepsNewlinesInsidePaths() {
    let output = nulOutput([["p7", "csh"], ["f3", "n/Volumes/USB/odd\nname.txt"]])
    let result = LSOFParser.parse(output)
    #expect(result.count == 1)
    #expect(result[0].openPath == "/Volumes/USB/odd\nname.txt")
    #expect(result[0].usage == .openFile)
}

@Test func classifiesDescriptorKinds() {
    #expect(BlockerUsage(lsofDescriptor: "cwd") == .workingDirectory)
    #expect(BlockerUsage(lsofDescriptor: "rtd") == .rootDirectory)
    #expect(BlockerUsage(lsofDescriptor: "txt") == .program)
    #expect(BlockerUsage(lsofDescriptor: "17") == .openFile)
    #expect(BlockerUsage(lsofDescriptor: "twd") == .other("twd"))
    #expect(BlockerUsage(lsofDescriptor: "") == .other(""))
}

@Test func programRecordFromNewlineOutput() {
    let output = """
    p900
    cMyTool
    ftxt
    n/Volumes/USB/bin/MyTool
    f4
    n/Volumes/USB/data.db
    """
    let result = LSOFParser.parse(output)
    #expect(result[0].usage == .program)
    #expect(result[0].openPath == "/Volumes/USB/bin/MyTool")
    #expect(result[0].fileCount == 2)
}

@Test func descriptorKindDoesNotLeakIntoTheNextProcess() {
    let output = nulOutput([["p1", "ca"], ["fcwd", "n/Volumes/X"],
                            ["p2", "cb"], ["n/Volumes/X/f"]])   // no f field for p2's record
    let result = LSOFParser.parse(output)
    #expect(result[1].usage == .openFile)
}

@Test func repeatedPidSetsMergeIntoOneRow() {
    let output = nulOutput([["p5", "cfirst"], ["fcwd", "n/Volumes/X"],
                            ["p5", "csecond"], ["f9", "n/Volumes/X/y"]])
    let result = LSOFParser.parse(output)
    #expect(result.count == 1)
    #expect(result[0].name == "second")
    #expect(result[0].openPath == "/Volumes/X")
    #expect(result[0].fileCount == 2)
}
