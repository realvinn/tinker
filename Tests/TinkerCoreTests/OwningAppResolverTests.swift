import Testing
@testable import TinkerCore

/// A process table: pid → (parent, is a top-level app), plus an optional responsibility map.
private func resolver(parents: [Int32: Int32], apps: Set<Int32>,
                      responsible: [Int32: Int32]? = nil) -> OwningAppResolver {
    OwningAppResolver(responsiblePID: { pid in responsible.flatMap { $0[pid] } },
                      parentPID: { parents[$0] },
                      isTopLevelApp: { apps.contains($0) })
}

@Test func theResponsibleProcessOwnsAHelper() {
    // Chrome's audio service (34160) is launched by launchd, but Chrome (33792) is responsible.
    let r = resolver(parents: [34160: 1], apps: [33792], responsible: [34160: 33792])
    #expect(r.owner(of: 34160) == 33792)
}

@Test func anAppIsResponsibleForItself() {
    let r = resolver(parents: [500: 1], apps: [500], responsible: [500: 500])
    #expect(r.owner(of: 500) == 500)
}

@Test func anAppLaunchedByAnotherAppOwnsItself() {
    // Spotify (600) run from Terminal (500): Terminal is responsible for it, but it is an app of
    // its own, so its audio and its saved settings stay Spotify's.
    let r = resolver(parents: [600: 500, 500: 1], apps: [500, 600], responsible: [600: 500])
    #expect(r.owner(of: 600) == 600)
    // A command-line tool Terminal started is still Terminal's.
    let tool = resolver(parents: [700: 500, 500: 1], apps: [500], responsible: [700: 500])
    #expect(tool.owner(of: 700) == 500)
}

@Test func withoutTheLookupTheParentChainFindsTheApp() {
    // renderer (300) → helper (200) → app (100) → launchd.
    let r = resolver(parents: [300: 200, 200: 100, 100: 1], apps: [100])
    #expect(r.owner(of: 300) == 100)
}

@Test func anAppWithoutTheLookupOwnsItself() {
    let r = resolver(parents: [100: 1], apps: [100])
    #expect(r.owner(of: 100) == 100)
}

@Test func aFailedLookupFallsBackToTheParentChain() {
    // 0 and -1 are what the private call returns on failure.
    let zero = resolver(parents: [300: 100], apps: [100], responsible: [300: 0])
    #expect(zero.owner(of: 300) == 100)
    let minusOne = resolver(parents: [300: 100], apps: [100], responsible: [300: -1])
    #expect(minusOne.owner(of: 300) == 100)
}

@Test func theWalkStopsAtLaunchdAndKeepsTheProcess() {
    // A daemon with no app above it owns itself; launchd (1) is never an owner.
    let r = resolver(parents: [700: 1], apps: [1])
    #expect(r.owner(of: 700) == 700)
}

@Test func theWalkGivesUpAfterSixLevels() {
    // 10 → 9 → … → 1, with the only app seven levels up: out of reach.
    var parents: [Int32: Int32] = [:]
    for pid in Int32(3)...10 { parents[pid] = pid - 1 }
    let r = resolver(parents: parents, apps: [3])
    #expect(r.owner(of: 10) == 10)
    // Six levels up is still found.
    #expect(r.owner(of: 9) == 3)
}

@Test func aParentLoopCannotHang() {
    let r = resolver(parents: [5: 6, 6: 5], apps: [])
    #expect(r.owner(of: 5) == 5)
    let selfParent = resolver(parents: [5: 5], apps: [])
    #expect(selfParent.owner(of: 5) == 5)
}

// MARK: - Top-level apps, from the executable's path

@Test func anAppsMainBinaryIsATopLevelApp() {
    #expect(OwningAppResolver.isTopLevelApp(executablePath: "/Applications/Spotify.app/Contents/MacOS/Spotify"))
    #expect(OwningAppResolver.isTopLevelApp(
        executablePath: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari"))
    #expect(OwningAppResolver.isTopLevelApp(
        executablePath: "/Users/me/Library/Developer/Xcode/DerivedData/X/Build/Products/Debug/My App.app/Contents/MacOS/My App"))
}

@Test func helperAppsInsideAnotherBundleAreNot() {
    #expect(!OwningAppResolver.isTopLevelApp(executablePath:
        "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/140.0.7339.80"
        + "/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"))
    #expect(!OwningAppResolver.isTopLevelApp(executablePath:
        "/Applications/Discord.app/Contents/Frameworks/Discord Helper (Renderer).app/Contents/MacOS/Discord Helper (Renderer)"))
    // Framework Python re-executes itself as the Python.app inside Python.framework.
    #expect(!OwningAppResolver.isTopLevelApp(executablePath:
        "/Library/Frameworks/Python.framework/Versions/3.13/Resources/Python.app/Contents/MacOS/Python"))
}

@Test func xpcServicesAndToolsAreNotApps() {
    #expect(!OwningAppResolver.isTopLevelApp(executablePath:
        "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.GPU.xpc/Contents/MacOS/com.apple.WebKit.GPU"))
    #expect(!OwningAppResolver.isTopLevelApp(executablePath: "/usr/bin/afplay"))
    #expect(!OwningAppResolver.isTopLevelApp(executablePath: "/usr/sbin/systemsoundserverd"))
    #expect(!OwningAppResolver.isTopLevelApp(executablePath: "/Applications/Spotify.app/Contents/Resources/tool"))
    #expect(!OwningAppResolver.isTopLevelApp(executablePath: ""))
}
