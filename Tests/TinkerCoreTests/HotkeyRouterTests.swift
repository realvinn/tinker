import Testing
@testable import TinkerCore

@MainActor @Test func routesToEnabledToy() {
    let mgr = ToyManager(store: InMemoryStore())
    mgr.register(SpyA.self) { SpyA() }
    mgr.bootstrap(firstRun: ToyPreset(name: "", enabledIDs: ["a"]))
    let router = HotkeyRouter(manager: mgr)
    router.route(globalId: router.globalId(toyId: "a", shortcutId: "toggle"))
    #expect(mgr.toy(SpyA.self)?.handledShortcuts == ["toggle"])
}

@MainActor @Test func ignoresDisabledToy() {
    let mgr = ToyManager(store: InMemoryStore())
    let a = SpyA()
    mgr.register(SpyA.self) { a }
    mgr.bootstrap()   // not enabled
    let router = HotkeyRouter(manager: mgr)
    router.route(globalId: router.globalId(toyId: "a", shortcutId: "toggle"))
    #expect(a.handledShortcuts.isEmpty)
}

@Test func parsesAtTheFirstSlashOnly() {
    #expect(HotkeyRouter.parse("a/toggle")! == ("a", "toggle"))
    #expect(HotkeyRouter.parse("a/volume/up")! == ("a", "volume/up"))
    #expect(HotkeyRouter.parse("a") == nil)
    #expect(HotkeyRouter.parse("/toggle") == nil)
    #expect(HotkeyRouter.parse("a/") == nil)
    #expect(HotkeyRouter.globalId(toyId: "a", shortcutId: "toggle") == "a/toggle")
}

@MainActor @Test func routerDoesNotKeepTheManagerAlive() {
    var mgr: ToyManager? = ToyManager(store: InMemoryStore())
    weak let weakManager = mgr
    let router = HotkeyRouter(manager: mgr!)
    mgr = nil
    #expect(weakManager == nil)
    router.route(globalId: "a/toggle")   // no manager: nothing happens
}
