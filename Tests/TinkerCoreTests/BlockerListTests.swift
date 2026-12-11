import Testing
@testable import TinkerCore

private func blocker(_ pid: Int32, _ name: String, usage: BlockerUsage? = .openFile,
                     otherUser: Bool = false, missing: Bool = false) -> BlockingProcess {
    BlockingProcess(pid: pid, name: name, openPath: usage == nil ? "" : "/Volumes/X/f", usage: usage,
                    isOtherUser: otherUser, isPathMissing: missing)
}

@Test func mergeWithoutRefusalKeepsTheScan() {
    let scanned = [blocker(1, "a"), blocker(2, "b")]
    #expect(BlockerList.merge(refusing: nil, scanned: scanned) == scanned)
}

@Test func refusingProcessUnseenByLsofGoesFirst() {
    let mds = blocker(578, "mds", usage: nil, otherUser: true)
    let merged = BlockerList.merge(refusing: mds, scanned: [blocker(1, "a")])
    #expect(merged.map(\.pid) == [578, 1])
    #expect(merged[0].refusedUnmount)
    #expect(!merged[1].refusedUnmount)
}

@Test func refusingProcessSeenByLsofIsFoldedIntoItsRow() {
    var refusing = blocker(2, "Photos", usage: nil)
    refusing.refusalMessage = "Photos is importing."
    let merged = BlockerList.merge(refusing: refusing, scanned: [blocker(1, "a"), blocker(2, "Photos")])
    #expect(merged.map(\.pid) == [2, 1])                   // one row per pid, the refuser first
    #expect(merged[0].refusedUnmount)
    #expect(merged[0].usage == .openFile)                  // keeps what lsof saw
    #expect(merged[0].openPath == "/Volumes/X/f")
    #expect(merged[0].refusalMessage == "Photos is importing.")
}

@Test func killAllSkipsOtherUsersProcesses() {
    let list = [blocker(578, "mds", usage: nil, otherUser: true), blocker(1, "node")]
    #expect(BlockerList.signallable(list).map(\.pid) == [1])
}

@Test func usageLabelsDescribeTheRecord() {
    #expect(BlockerAdvice.usageLabel(for: blocker(1, "zsh", usage: .workingDirectory)) == "Working folder")
    #expect(BlockerAdvice.usageLabel(for: blocker(1, "node", usage: .workingDirectory, missing: true))
            == "Working folder (deleted)")
    #expect(BlockerAdvice.usageLabel(for: blocker(1, "tool", usage: .program)) == "Running from the volume")
    #expect(BlockerAdvice.usageLabel(for: blocker(1, "x", usage: .other("twd"))) == "Open (twd)")
    var refusing = blocker(1, "mds", usage: nil)
    refusing.refusedUnmount = true
    #expect(BlockerAdvice.usageLabel(for: refusing) == "Refused the unmount")
}

@Test func spotlightGetsASpecificNote() {
    let note = BlockerAdvice.note(for: blocker(578, "mds", usage: nil, otherUser: true))
    #expect(note?.contains("Spotlight") == true)
}

@Test func otherUsersProcessGetsTheAdminNote() {
    let note = BlockerAdvice.note(for: blocker(90, "someagent", otherUser: true))
    #expect(note?.contains("admin") == true)
}

@Test func deletedWorkingFolderGetsANote() {
    #expect(BlockerAdvice.note(for: blocker(5, "node", usage: .workingDirectory, missing: true)) != nil)
    #expect(BlockerAdvice.note(for: blocker(5, "node", usage: .workingDirectory)) == nil)
    #expect(BlockerAdvice.note(for: blocker(5, "Preview")) == nil)
}

@Test func tinkerAndMacOSServicesAreNeverSignalled() {
    var tinker = blocker(40, "Tinker", usage: .program)
    tinker.isSelf = true
    var thumbnails = blocker(41, "com.apple.quicklook.ThumbnailsAgent")
    thumbnails.isSystem = true
    let list = [tinker, thumbnails, blocker(42, "zsh", usage: .workingDirectory)]
    #expect(!tinker.canSignal && !thumbnails.canSignal)
    #expect(BlockerList.signallable(list).map(\.pid) == [42])
    #expect(BlockerAdvice.note(for: tinker)?.contains("Quit Tinker") == true)
    #expect(BlockerAdvice.note(for: thumbnails)?.contains("macOS service") == true)
    // Spotlight's own note wins over the generic one.
    var mdworker = blocker(43, "mdworker_shared")
    mdworker.isSystem = true
    #expect(BlockerAdvice.note(for: mdworker)?.contains("Spotlight") == true)
}

@Test func mergeKeepsWhetherTheRefuserIsTinkerOrAService() {
    var refusing = blocker(7, "fileproviderd", usage: nil)
    refusing.isSystem = true
    let merged = BlockerList.merge(refusing: refusing, scanned: [blocker(7, "fileproviderd")])
    #expect(merged.count == 1 && merged[0].isSystem && !merged[0].canSignal)
}

@Test func systemServicesAreMacOSAgentsNotToolsOrApps() {
    for service in ["/System/Library/Frameworks/CoreServices.framework/Frameworks/Metadata.framework/Versions/A/Support/mdworker_shared",
                    "/System/Library/Frameworks/QuickLookThumbnailing.framework/Support/com.apple.quicklook.ThumbnailsAgent",
                    "/usr/libexec/fileproviderd", "/private/usr/libexec/fileproviderd"] {
        #expect(BlockingProcess.isSystemService(executablePath: service, isRegularApp: false), "\(service)")
    }
    // What people run themselves: shells and tools (/bin, /usr/bin), apps with a Dock icon (even
    // those macOS ships), and anything not under the system's folders.
    for user in ["/bin/zsh", "/usr/bin/vim", "/usr/bin/python3", "/opt/homebrew/bin/node",
                 "/usr/local/bin/rg", "/Applications/Photos.app/Contents/MacOS/Photos"] {
        #expect(!BlockingProcess.isSystemService(executablePath: user, isRegularApp: false), "\(user)")
    }
    #expect(!BlockingProcess.isSystemService(executablePath: "/System/Applications/Preview.app/Contents/MacOS/Preview",
                                             isRegularApp: true))
}
