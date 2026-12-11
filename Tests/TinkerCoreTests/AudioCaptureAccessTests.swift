import Testing
@testable import TinkerCore

private let notPermitted: Int32 = 0x6E6F_7065   // 'nope', a stand-in for a refusal
private let gone: Int32 = 0x216F_626A           // '!obj': the process exited meanwhile

@Test func preflightCodesMapToAccess() {
    #expect(AudioCaptureState.access(preflightCode: 0) == .granted)
    #expect(AudioCaptureState.access(preflightCode: 1) == .denied)
    #expect(AudioCaptureState.access(preflightCode: 2) == .unknown)
    #expect(AudioCaptureState.access(preflightCode: 7) == .unknown)
}

@Test func nothingKnownIsUnknownNotGranted() {
    // Today's PermissionsManager said "granted" here; the honest answer is "don't know".
    #expect(AudioCaptureState().access == .unknown)
    #expect(AudioCaptureNotice.notice(for: AudioCaptureState()) == nil)
}

@Test func theTCCAnswerWinsOverTapResults() {
    var state = AudioCaptureState(preflight: .granted)
    state.record(TapStartReport(stage: .createTap, status: notPermitted))
    #expect(state.access == .granted)
    #expect(AudioCaptureNotice.notice(for: state) == nil)

    state.preflight = .denied
    state.record(.started)
    #expect(state.access == .denied)
    #expect(AudioCaptureNotice.notice(for: state) == .denied)
}

@Test func withoutTCCARefusedTapStartMeansDenied() {
    var state = AudioCaptureState(preflight: nil)
    state.record(TapStartReport(stage: .startDevice, status: notPermitted))
    #expect(state.access == .denied)
    #expect(AudioCaptureNotice.notice(for: state) == .denied)
}

@Test func aStartThatWorksClearsTheFailure() {
    var state = AudioCaptureState(preflight: nil)
    state.record(TapStartReport(stage: .createTap, status: notPermitted))
    state.record(.started)
    #expect(state.lastFailure == nil)
    #expect(state.access == .unknown)
}

@Test func aProcessThatExitedMidBuildIsNotRecorded() {
    var state = AudioCaptureState(preflight: nil)
    state.record(TapStartReport(stage: .createTap, status: gone))
    #expect(state.lastFailure == nil)
    #expect(AudioCaptureNotice.notice(for: state) == nil)
    // ...and doesn't wipe a real failure either.
    state.record(TapStartReport(stage: .startDevice, status: notPermitted))
    state.record(TapStartReport(stage: .startDevice, status: gone))
    #expect(state.lastFailure == TapStartReport(stage: .startDevice, status: notPermitted))
}

@Test func failuresThatCantBeThePermissionAreNotDenials() {
    var state = AudioCaptureState(preflight: nil)
    state.record(TapStartReport(stage: .createAggregate, status: notPermitted))
    #expect(state.access == .unknown)
    // Still worth showing: nothing in the mixer will work, and the log is the only other place.
    #expect(AudioCaptureNotice.notice(for: state) == .failed(status: notPermitted))
}

@Test func notYetAskedWithAFailureShowsTheError() {
    var state = AudioCaptureState(preflight: .unknown)
    state.record(TapStartReport(stage: .startDevice, status: notPermitted))
    #expect(state.access == .unknown)
    #expect(AudioCaptureNotice.notice(for: state) == .failed(status: notPermitted))
}

@Test func onlyTapCreationAndDeviceStartCanBeRefusals() {
    #expect(TapStartReport(stage: .createTap, status: notPermitted).couldBeRefusal)
    #expect(TapStartReport(stage: .startDevice, status: notPermitted).couldBeRefusal)
    #expect(!TapStartReport(stage: .createIOProc, status: notPermitted).couldBeRefusal)
    #expect(!TapStartReport(stage: .createAggregate, status: notPermitted).couldBeRefusal)
    #expect(!TapStartReport(stage: .startDevice, status: gone).couldBeRefusal)
    #expect(!TapStartReport.started.couldBeRefusal)
    #expect(!TapStartReport.started.failed)
}

@Test func statusTextSpellsFourCharCodesAndSignedNumbers() {
    #expect(AudioCaptureNotice.statusText(notPermitted) == "'nope'")
    #expect(AudioCaptureNotice.statusText(gone) == "'!obj'")
    // paramErr: not printable, and not the UInt32 bit pattern 4294967246 either.
    #expect(AudioCaptureNotice.statusText(-50) == "-50")
    #expect(AudioCaptureNotice.statusText(0) == "0")
    #expect(AudioCaptureNotice.statusText(Int32.min) == "-2147483648")
}
