import Testing
@testable import TinkerCore

@Test func firstAcquireTransitionsToRegular() {
    var c = ActivationRefCount()
    #expect(c.acquire() == true)   // 0 -> 1 : become regular
    #expect(c.count == 1)
}

@Test func secondAcquireDoesNotRetransition() {
    var c = ActivationRefCount()
    _ = c.acquire()
    #expect(c.acquire() == false)  // 1 -> 2 : already regular
    #expect(c.count == 2)
}

@Test func releaseTransitionsToAccessoryOnlyOnLast() {
    var c = ActivationRefCount()
    _ = c.acquire(); _ = c.acquire()   // count 2
    #expect(c.release() == false)  // 2 -> 1 : still a window open
    #expect(c.release() == true)   // 1 -> 0 : become accessory
    #expect(c.count == 0)
}

@Test func releaseBelowZeroIsClampedAndDoesNotTransition() {
    var c = ActivationRefCount()
    #expect(c.release() == false)  // already 0, no transition
    #expect(c.count == 0)
}
