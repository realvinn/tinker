import Testing
@testable import TinkerCore

@Test func mirrorRateIsLiveOnlyWhenVisibleAndSomeoneIsThere() {
    #expect(MirrorCaptureRate.forPanel(visible: true, userPresent: true) == .live)
    #expect(MirrorCaptureRate.forPanel(visible: false, userPresent: true) == .throttled)
    #expect(MirrorCaptureRate.forPanel(visible: true, userPresent: false) == .throttled)
    #expect(MirrorCaptureRate.forPanel(visible: false, userPresent: false) == .throttled)
}

@Test func mirrorRateFrameCaps() {
    #expect(MirrorCaptureRate.live.framesPerSecond == 30)
    #expect(MirrorCaptureRate.throttled.framesPerSecond == 1)
}

@Test func reconcilerSendsOnlyRealChanges() {
    var r = MirrorCaptureRateReconciler()
    #expect(r.want(.live) == nil)                 // already live
    #expect(r.want(.throttled) == .throttled)     // covered: send
    #expect(r.inFlight == .throttled)
    #expect(r.finished(success: true) == nil)
    #expect(r.applied == .throttled)
    #expect(r.inFlight == nil)
    #expect(r.want(.throttled) == nil)            // repeated occlusion notification
}

@Test func reconcilerHoldsChangesWhileAnUpdateIsInFlight() {
    var r = MirrorCaptureRateReconciler()
    #expect(r.want(.throttled) == .throttled)
    #expect(r.want(.live) == nil)                 // queued behind the in-flight update
    #expect(r.want(.throttled) == nil)
    #expect(r.finished(success: true) == nil)     // flapped back: the landed rate is the wanted one
    #expect(r.applied == .throttled)

    #expect(r.want(.live) == .live)
    #expect(r.want(.throttled) == nil)
    #expect(r.finished(success: true) == .throttled)   // newest wanted rate goes out next
    #expect(r.applied == .live)
    #expect(r.inFlight == .throttled)
    #expect(r.finished(success: true) == nil)
    #expect(r.applied == .throttled)
}

@Test func reconcilerDoesNotRetryAFailedRateByItself() {
    var r = MirrorCaptureRateReconciler()
    #expect(r.want(.throttled) == .throttled)
    #expect(r.finished(success: false) == nil)
    #expect(r.applied == .live)
    #expect(r.inFlight == nil)
    #expect(r.want(.throttled) == .throttled)     // the next occlusion change tries again
    #expect(r.finished(success: true) == nil)
    #expect(r.applied == .throttled)
}

@Test func reconcilerIgnoresAStrayFinish() {
    var r = MirrorCaptureRateReconciler(initial: .throttled)
    #expect(r.finished(success: true) == nil)
    #expect(r.applied == .throttled)
    #expect(r.want(.live) == .live)
}
