import CoreAudio
import Foundation
import Testing
@testable import TinkerCore

/// Run `AudioRender.mix` over plain arrays and hand back the output block.
private func mix(_ input: [Float], inChannels: Int,
                 outChannels: Int, outFrames: Int,
                 gain: Float = 1) -> [Float] {
    mix(input, inChannels: inChannels, outChannels: outChannels, outFrames: outFrames,
        from: gain, to: gain)
}

/// The ramped form: gain moves from `start` (first frame) to `end` (last frame written).
private func mix(_ input: [Float], inChannels: Int,
                 outChannels: Int, outFrames: Int,
                 from start: Float, to end: Float) -> [Float] {
    let inFrames = inChannels > 0 ? input.count / inChannels : 0
    var output = [Float](repeating: .nan, count: outFrames * outChannels)   // NaN: nothing may be left unwritten
    input.withUnsafeBufferPointer { inBuf in
        output.withUnsafeMutableBufferPointer { outBuf in
            AudioRender.mix(input: inBuf.baseAddress!, inChannels: inChannels, inFrames: inFrames,
                            output: outBuf.baseAddress!, outChannels: outChannels, outFrames: outFrames,
                            startGain: start, endGain: end)
        }
    }
    return output
}

@Test func renderStereoToStereoIsAStraightCopy() {
    let input: [Float] = [1, -1, 0.5, -0.5, 0.25, -0.25]   // 3 frames of L/R
    #expect(mix(input, inChannels: 2, outChannels: 2, outFrames: 3) == input)
}

@Test func renderAppliesGain() {
    #expect(mix([1, -1, 0.5, -0.5], inChannels: 2, outChannels: 2, outFrames: 2, gain: 0.5)
            == [0.5, -0.5, 0.25, -0.25])
}

/// The HDMI/pro-interface case: a stereo tap into a device that presents more
/// channels. L/R must land on the first pair of every frame — not get smeared
/// across all channels at N/2× the rate, leaving the tail of the buffer silent.
@Test func renderStereoIntoMultichannelDeviceKeepsFramesAligned() {
    // 4 frames of stereo -> a 6-channel device.
    let input: [Float] = [1, 2, 3, 4, 5, 6, 7, 8]
    let out = mix(input, inChannels: 2, outChannels: 6, outFrames: 4)
    #expect(out == [1, 2, 0, 0, 0, 0,
                    3, 4, 0, 0, 0, 0,
                    5, 6, 0, 0, 0, 0,
                    7, 8, 0, 0, 0, 0])
}

@Test func renderStereoIntoMultichannelUsesEveryOutputFrame() {
    // 512 frames of stereo into an 8-channel device: every frame carries audio,
    // and no frame is left over (the byte-count pairing filled only 1 in 4).
    let frames = 512
    let input = (0..<(frames * 2)).map { Float($0 % 97) / 97 }
    let out = mix(input, inChannels: 2, outChannels: 8, outFrames: frames)
    #expect(out.count == frames * 8)
    for f in 0..<frames {
        #expect(out[f * 8] == input[f * 2])
        #expect(out[f * 8 + 1] == input[f * 2 + 1])
        for c in 2..<8 { #expect(out[f * 8 + c] == 0) }
    }
}

@Test func renderZeroesFramesTheInputDoesNotCover() {
    // 2 frames of stereo into a 4-frame output block.
    let out = mix([1, 2, 3, 4], inChannels: 2, outChannels: 2, outFrames: 4)
    #expect(out == [1, 2, 3, 4, 0, 0, 0, 0])
}

@Test func renderIgnoresInputFramesBeyondTheOutputBlock() {
    let out = mix([1, 2, 3, 4, 5, 6], inChannels: 2, outChannels: 2, outFrames: 2)
    #expect(out == [1, 2, 3, 4])
}

@Test func renderFoldsStereoIntoAMonoDevice() {
    // Averaged, not left-only: a hard-right signal must survive.
    let out = mix([1, 0, 0, 1, 0.5, 0.5], inChannels: 2, outChannels: 1, outFrames: 3)
    #expect(out == [0.5, 0.5, 0.5])
}

@Test func renderMonoIntoStereoLeavesTheSecondChannelSilent() {
    let out = mix([1, 0.5], inChannels: 1, outChannels: 2, outFrames: 2)
    #expect(out == [1, 0, 0.5, 0])
}

@Test func renderSilencesOutputWhenThereIsNoInput() {
    var output = [Float](repeating: 7, count: 6)
    output.withUnsafeMutableBufferPointer { outBuf in
        var nothing: Float = 0
        AudioRender.mix(input: &nothing, inChannels: 2, inFrames: 0,
                        output: outBuf.baseAddress!, outChannels: 2, outFrames: 3, gain: 1)
    }
    #expect(output == [0, 0, 0, 0, 0, 0])
}

@Test func renderToleratesAZeroChannelOutputBuffer() {
    var input: [Float] = [1, 2]
    var untouched: Float = 42
    input.withUnsafeMutableBufferPointer { inBuf in
        AudioRender.mix(input: inBuf.baseAddress!, inChannels: 2, inFrames: 1,
                        output: &untouched, outChannels: 0, outFrames: 4, gain: 1)
    }
    #expect(untouched == 42)
}

@Test func renderMutesByGainZero() {
    #expect(mix([1, -1, 0.5, -0.5], inChannels: 2, outChannels: 2, outFrames: 2, gain: 0)
            == [0, 0, 0, 0])
}

// MARK: - Gain ramps

@Test func rampStartsAtTheStartGainAndEndsAtTheEndGain() {
    // 5 frames of a constant stereo signal: the gain per frame is the output itself.
    let input = [Float](repeating: 1, count: 10)
    let out = mix(input, inChannels: 2, outChannels: 2, outFrames: 5, from: 1, to: 0)
    #expect(out[0] == 1 && out[1] == 1)          // first frame: exactly the start gain
    #expect(out[8] == 0 && out[9] == 0)          // last frame: exactly the end gain
    #expect(out == [1, 1, 0.75, 0.75, 0.5, 0.5, 0.25, 0.25, 0, 0])
}

@Test func rampRisesMonotonicallyForAnUnmute() {
    let frames = 512
    let input = [Float](repeating: 0.5, count: frames * 2)
    let out = mix(input, inChannels: 2, outChannels: 2, outFrames: frames, from: 0, to: 1)
    #expect(out[0] == 0)
    #expect(out[(frames - 1) * 2] == 0.5)
    for f in 1..<frames { #expect(out[f * 2] >= out[(f - 1) * 2]) }
}

@Test func rampEndsOnTheLastFrameTheInputCovers() {
    // A short input: the ramp spans the frames actually written, the rest is silence.
    let out = mix([1, 1, 1, 1, 1, 1], inChannels: 2, outChannels: 2, outFrames: 5, from: 0, to: 1)
    #expect(out == [0, 0, 0.5, 0.5, 1, 1, 0, 0, 0, 0])
}

@Test func rampAlsoAppliesWhenFoldingToMono() {
    let out = mix([1, 1, 1, 1, 1, 1], inChannels: 2, outChannels: 1, outFrames: 3, from: 1, to: 0)
    #expect(out == [1, 0.5, 0])
}

@Test func aOneFrameRampLandsOnTheEndGain() {
    // No room to ramp: the one frame gets the target, so a mute is never left undone.
    #expect(mix([1, 1], inChannels: 2, outChannels: 2, outFrames: 1, from: 1, to: 0) == [0, 0])
}

@Test func aFlatRampIsBitExact() {
    let input: [Float] = [0.3, -0.7, 0.11, 0.9]
    #expect(mix(input, inChannels: 2, outChannels: 2, outFrames: 2, from: 0.8, to: 0.8)
            == input.map { $0 * 0.8 })
}

// MARK: - Locating the tap among an aggregate's input buffers

/// An `AudioBufferList` whose buffers carry these channel counts (no sample data: the index
/// search reads only the layout).
private func withBufferList<R>(_ channels: [Int], _ body: (AudioBuffers) -> R) -> R {
    let list = AudioBufferList.allocate(maximumBuffers: max(1, channels.count))
    defer { free(list.unsafeMutablePointer) }
    list.count = channels.count
    for (i, c) in channels.enumerated() {
        list[i] = AudioBuffer(mNumberChannels: UInt32(c), mDataByteSize: 0, mData: nil)
    }
    return body(AudioBuffers(list.unsafeMutablePointer))
}

private func tapIndex(_ channels: [Int], tapChannels: Int, cached: Int = -1) -> Int? {
    withBufferList(channels) { AudioRender.tapBufferIndex($0, tapChannels: tapChannels, cached: cached) }
}

@Test func tapIsBufferZeroOnAnOutputOnlyDevice() {
    // Speakers record nothing, so the tap is the only input stream.
    #expect(tapIndex([2], tapChannels: 2) == 0)
}

@Test func onlyTheTapsStreamStaysOnBehindAHeadsetsMicrophone() {
    // A headset's mono mic comes first; only the tap (the last 2-channel stream) is read.
    #expect(AudioRender.inputStreamUsage(streamChannels: [1, 2], tapChannels: 2) == [false, true])
    // A 2-channel mic ahead of the tap: the tap is still the last match.
    #expect(AudioRender.inputStreamUsage(streamChannels: [2, 2], tapChannels: 2) == [false, true])
    // Speakers record nothing: the tap is the only stream, and stays on.
    #expect(AudioRender.inputStreamUsage(streamChannels: [2], tapChannels: 2) == [true])
}

@Test func streamUsageChangesNothingWithoutTheTapsWidth() {
    #expect(AudioRender.inputStreamUsage(streamChannels: [1, 4], tapChannels: 2) == nil)
    #expect(AudioRender.inputStreamUsage(streamChannels: [], tapChannels: 2) == nil)
    #expect(AudioRender.inputStreamUsage(streamChannels: [2], tapChannels: 0) == nil)
}

@Test func tapIsFoundBehindADevicesOwnMicrophone() {
    // A USB headset presents its mono mic first; buffer 0 is NOT the app.
    #expect(tapIndex([1, 2], tapChannels: 2) == 1)
}

@Test func tapWinsOverAnEqualChannelMicrophone() {
    // A stereo input device is ambiguous by channel count alone; the tap is appended
    // after the sub-device's streams, so the later match is the right one.
    #expect(tapIndex([2, 2], tapChannels: 2) == 1)
}

@Test func noBufferMatchesTheTapFormat() {
    #expect(tapIndex([1, 4], tapChannels: 2) == nil)
}

@Test func unknownTapFormatNeverGuessesABuffer() {
    // tapChannels == 0 means kAudioTapPropertyFormat failed; rendering the microphone
    // would be worse than rendering nothing.
    #expect(tapIndex([2], tapChannels: 0) == nil)
    #expect(tapIndex([2], tapChannels: 0, cached: 0) == nil)
}

@Test func noInputBuffersAtAll() {
    #expect(tapIndex([], tapChannels: 2) == nil)
    #expect(tapIndex([], tapChannels: 2, cached: 0) == nil)
}

@Test func aStillValidCachedIndexIsKept() {
    #expect(tapIndex([1, 2], tapChannels: 2, cached: 1) == 1)
}

@Test func aCachedIndexPastTheEndIsRescanned() {
    // The layout shrank (the headset's mic went away): the tap moved to buffer 0.
    #expect(tapIndex([2], tapChannels: 2, cached: 1) == 0)
}

@Test func aCachedIndexOnTheWrongFormatIsRescanned() {
    // Same buffer count, different layout: buffer 1 is now a 4-channel stream.
    #expect(tapIndex([2, 4], tapChannels: 2, cached: 1) == 0)
}

@Test func theBufferViewReadsTheCLayout() {
    // AudioBuffers must agree with the CoreAudio overlay on every field of every buffer.
    let list = AudioBufferList.allocate(maximumBuffers: 3)
    defer { free(list.unsafeMutablePointer) }
    var storage: [Float] = [1, 2, 3]
    storage.withUnsafeMutableBytes { raw in
        list[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 4, mData: raw.baseAddress)
        list[1] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 8, mData: raw.baseAddress! + 4)
        list[2] = AudioBuffer(mNumberChannels: 6, mDataByteSize: 0, mData: nil)
        let view = AudioBuffers(list.unsafeMutablePointer)
        #expect(view.count == 3)
        for i in 0..<3 {
            #expect(view[i].mNumberChannels == list[i].mNumberChannels)
            #expect(view[i].mDataByteSize == list[i].mDataByteSize)
            #expect(view[i].mData == list[i].mData)
        }
    }
}

@Test func aCachedIndexThatIsNoLongerTheLastMatchMovesToTheLater() {
    // A stream of the tap's width appeared behind the cached one: that one is the tap now.
    #expect(tapIndex([2, 2], tapChannels: 2, cached: 0) == 1)
}

// MARK: - Detecting a live signal

@Test func digitalSilenceHasNoSignal() {
    let zeros = [Float](repeating: 0, count: 64)
    #expect(zeros.withUnsafeBufferPointer { AudioRender.hasSignal($0.baseAddress!, count: 64) } == false)
    let negativeZeros = [Float](repeating: -0.0, count: 8)
    #expect(negativeZeros.withUnsafeBufferPointer { AudioRender.hasSignal($0.baseAddress!, count: 8) } == false)
}

@Test func anyNonZeroSampleIsASignalHoweverQuiet() {
    // Below the old -92 dBFS threshold, but not digital silence: live audio.
    var samples = [Float](repeating: 0, count: 64)
    samples[63] = 1e-7
    #expect(samples.withUnsafeBufferPointer { AudioRender.hasSignal($0.baseAddress!, count: 64) })
}

@Test func anEmptyBufferHasNoSignal() {
    var nothing: Float = 1
    #expect(AudioRender.hasSignal(&nothing, count: 0) == false)
}

// MARK: - Boost and the limiter

/// `mix` with a limiter, over plain arrays; returns the output and the limiter after it.
private func boost(_ input: [Float], channels: Int = 2, from start: Float, to end: Float,
                   limiter: Limiter = Limiter(sampleRate: 48_000)) -> (out: [Float], limiter: Limiter) {
    var lim = limiter
    let frames = input.count / channels
    var output = [Float](repeating: .nan, count: input.count)
    input.withUnsafeBufferPointer { inBuf in
        output.withUnsafeMutableBufferPointer { outBuf in
            AudioRender.mix(input: inBuf.baseAddress!, inChannels: channels, inFrames: frames,
                            output: outBuf.baseAddress!, outChannels: channels, outFrames: frames,
                            startGain: start, endGain: end, limiter: &lim)
        }
    }
    return (output, lim)
}

/// A loud stereo sine: peaks at 0.9 before any boost.
private func sine(frames: Int, amplitude: Float = 0.9) -> [Float] {
    (0..<frames).flatMap { f -> [Float] in
        let v = amplitude * Float(sin(Double(f) * 2 * .pi * 440 / 48_000))
        return [v, -v]
    }
}

@Test func aBoostedSignalNeverExceedsTheCeiling() {
    var lim = Limiter(sampleRate: 48_000)
    for (start, end) in [(Float(1), Float(2)), (2, 2), (2, 1.5), (1.5, 1)] {
        let r = boost(sine(frames: 512), from: start, to: end, limiter: lim)
        lim = r.limiter
        #expect(r.out.allSatisfy { abs($0) <= Limiter.ceiling })
    }
}

@Test func theLimiterHoldsAgainstFullScaleAndBeyond() {
    // Input already over full scale (a float mix can be), boosted ×2.
    let input: [Float] = [1.5, -1.5, 1, -1, 0.99, 0.2, -3, 3]
    let r = boost(input, from: 2, to: 2)
    #expect(r.out.allSatisfy { abs($0) <= Limiter.ceiling })
    #expect(r.limiter.envelope < 1)
}

@Test func unityAndBelowAreBitExactWithTheLimiterPresent() {
    let input = sine(frames: 256)
    for (start, end) in [(Float(1), Float(1)), (0.5, 0.5), (1, 0.3), (0, 1)] {
        var plain = [Float](repeating: .nan, count: input.count)
        input.withUnsafeBufferPointer { inBuf in
            plain.withUnsafeMutableBufferPointer { outBuf in
                AudioRender.mix(input: inBuf.baseAddress!, inChannels: 2, inFrames: 256,
                                output: outBuf.baseAddress!, outChannels: 2, outFrames: 256,
                                startGain: start, endGain: end)
            }
        }
        let limited = boost(input, from: start, to: end)
        #expect(limited.out == plain)                     // the bypass: not even rounding differs
        #expect(limited.limiter.envelope == 1)
    }
    #expect(boost(input, from: 1, to: 1).out == input)   // unity is a straight copy
}

@Test func aQuietBoostIsNotLimited() {
    // 0.3 × 2 = 0.6 stays under the ceiling: plain gain, no reduction.
    let input: [Float] = [0.3, -0.3, 0.1, 0.2]
    let r = boost(input, from: 2, to: 2)
    #expect(r.out == [0.6, -0.6, 0.2, 0.4])
    #expect(r.limiter.envelope == 1)
}

@Test func theLimiterIsLinkedAcrossChannels() {
    // Left peaks, right is quiet: both get the same reduction, so the image doesn't shift.
    let r = boost([0.9, 0.1], from: 2, to: 2)
    let g = r.out[0] / (0.9 * 2)
    #expect(abs(r.out[1] - 0.1 * 2 * g) < 1e-6)
    #expect(abs(r.out[0] - Limiter.ceiling) < 1e-6)
}

@Test func theLimiterReleasesOverAboutTheReleaseTime() {
    // One loud frame, then quiet: the reduction recovers with a ~180 ms time constant.
    let rate = 48_000.0
    var lim = Limiter(sampleRate: rate)
    _ = lim.gain(forPeak: 1.9)
    let reduced = lim.envelope
    #expect(abs(reduced - Limiter.ceiling / 1.9) < 1e-6)
    for _ in 0..<Int(Limiter.releaseTime * rate) { _ = lim.gain(forPeak: 0.1) }
    // After one time constant, 1/e of the reduction remains.
    let remaining = (1 - lim.envelope) / (1 - reduced)
    #expect(abs(remaining - Float(exp(-1.0))) < 0.01)
    // It snaps back to exactly 1 eventually, handing over to the bit-exact bypass.
    for _ in 0..<Int(3 * rate) { _ = lim.gain(forPeak: 0.1) }
    #expect(lim.envelope == 1)
}

@Test func theReleaseScalesWithTheSampleRate() {
    // The same time constant at 44.1 and 96 kHz: the per-frame factor differs.
    #expect(Limiter.coefficient(sampleRate: 96_000) > Limiter.coefficient(sampleRate: 44_100))
    #expect(Limiter.coefficient(sampleRate: 0) == 0)
    for rate in [44_100.0, 96_000.0] {
        var lim = Limiter(sampleRate: rate)
        _ = lim.gain(forPeak: 1.9)
        let reduced = lim.envelope
        for _ in 0..<Int(Limiter.releaseTime * rate) { _ = lim.gain(forPeak: 0.1) }
        #expect(abs((1 - lim.envelope) / (1 - reduced) - Float(exp(-1.0))) < 0.01)
    }
}

@Test func aReleasingLimiterStaysEngagedAfterTheBoostEnds() {
    // Dropping back to 1 mid-release must not jump the level: the limiter finishes releasing.
    let loud = boost(sine(frames: 256), from: 2, to: 2)
    #expect(loud.limiter.envelope < 1)
    let after = boost(sine(frames: 64, amplitude: 0.5), from: 1, to: 1, limiter: loud.limiter)
    #expect(after.limiter.envelope > loud.limiter.envelope)
    #expect(after.out.allSatisfy { abs($0) <= Limiter.ceiling })
}

@Test func aLoudAppBackAtUnityIsReleasedAndBitExactAgain() {
    // A master peaking at 0.99: 1 s boosted to 150%, then back at 100%. The limiter must let go
    // (not re-arm on every 0.99 peak) and hand back to the bit-exact copy within about 2 s.
    let input = sine(frames: 512, amplitude: 0.99)
    var lim = Limiter(sampleRate: 48_000)
    for _ in 0..<94 { lim = boost(input, from: 1.5, to: 1.5, limiter: lim).limiter }
    #expect(lim.reduction > 0.3)
    var buffers = 0
    var neverLouder = true
    while lim.reduction > 0 && buffers < 400 {
        let r = boost(input, from: 1, to: 1, limiter: lim)
        lim = r.limiter
        // Releasing, a unity frame comes out at most as loud as it went in: never attacked
        // again, never clamped.
        neverLouder = neverLouder && zip(r.out, input).allSatisfy { abs($0) <= abs($1) }
        buffers += 1
    }
    #expect(neverLouder)
    #expect(Double(buffers * 512) / 48_000 < 2)
    #expect(boost(input, from: 1, to: 1, limiter: lim).out == input)
}

@Test func anUnboostedFrameNeverDeepensTheReduction() {
    // Mid-release, a turned-down app's loud frame only continues the release.
    let released = Limiter(reduction: 0.2, releaseCoefficient: Limiter.coefficient(sampleRate: 48_000))
    let r = boost([0.99, -0.99, 0.99, -0.99], from: 0.9, to: 0.9, limiter: released)
    #expect(r.limiter.reduction < 0.2)
    #expect(r.out.allSatisfy { abs($0) <= 0.99 * 0.9 })
}

@Test func foldingToMonoIsLimitedToo() {
    var lim = Limiter(sampleRate: 48_000)
    let input: [Float] = [0.9, 0.9, -0.9, -0.9]
    var output = [Float](repeating: .nan, count: 2)
    input.withUnsafeBufferPointer { inBuf in
        output.withUnsafeMutableBufferPointer { outBuf in
            AudioRender.mix(input: inBuf.baseAddress!, inChannels: 2, inFrames: 2,
                            output: outBuf.baseAddress!, outChannels: 1, outFrames: 2,
                            startGain: 2, endGain: 2, limiter: &lim)
        }
    }
    #expect(output.allSatisfy { abs($0) <= Limiter.ceiling })
}

// MARK: - Metering

@Test func peakIsTheLargestMagnitude() {
    let samples: [Float] = [0.1, -0.7, 0.3, 0]
    #expect(samples.withUnsafeBufferPointer { AudioRender.peak($0.baseAddress!, count: 4) } == 0.7)
    #expect([Float](repeating: 0, count: 8).withUnsafeBufferPointer { AudioRender.peak($0.baseAddress!, count: 8) } == 0)
}

// MARK: - The device's preferred stereo pair

@Test func aValidPreferredPairIsUsed() {
    #expect(AudioRender.stereoPair(left: 2, right: 3, totalChannels: 8) == (2, 3))
    // Reversed or doubled pairs are the user's speaker setup, taken as given.
    #expect(AudioRender.stereoPair(left: 1, right: 0, totalChannels: 2) == (1, 0))
    #expect(AudioRender.stereoPair(left: 4, right: 4, totalChannels: 8) == (4, 4))
}

@Test func noPreferredPairMeansTheFirstTwoChannels() {
    #expect(AudioRender.stereoPair(left: -1, right: -1, totalChannels: 8) == (0, 1))
    #expect(AudioRender.stereoPair(left: 2, right: -1, totalChannels: 8) == (0, 1))
}

@Test func aPairOutsideTheDeviceFallsBackToTheFirstTwo() {
    // The configuration names outputs 7–8 but the stream now has two channels.
    #expect(AudioRender.stereoPair(left: 6, right: 7, totalChannels: 2) == (0, 1))
}

@Test func aOneChannelDeviceTakesBothSides() {
    #expect(AudioRender.stereoPair(left: 0, right: 1, totalChannels: 1) == (0, 0))
    #expect(AudioRender.stereoPair(left: -1, right: -1, totalChannels: 0) == (0, 0))
}

@Test func aPairPacksIntoOneWordAndBack() {
    // One word, so the IO thread reads both sides of the same pair.
    for pair in [(0, 1), (2, 3), (1, 0), (4, 4), (-1, -1), (2, -1), (-1, 7), (65_535, 1 << 20)] {
        #expect(AudioRender.unpackPair(AudioRender.packPair(left: pair.0, right: pair.1)) == pair)
    }
    #expect(AudioRender.packPair(left: -1, right: -1) == UInt64.max)
    #expect(AudioRender.packPair(left: 2, right: 3) == 2 << 32 | 3)
}

/// Runs `AudioRender.renderPair` over output buffers of these channel counts, each `frames` long
/// and prefilled with NaN (nothing may be left unwritten); returns every buffer's samples and the
/// limiter after the pass.
private func renderPair(_ input: [Float], inChannels: Int = 2, into channels: [Int], frames: Int,
                        pair: (Int, Int) = (-1, -1), from start: Float = 1, to end: Float = 1,
                        limiter: Limiter = Limiter(sampleRate: 48_000)) -> (out: [[Float]], limiter: Limiter) {
    var storage = channels.map { [Float](repeating: .nan, count: $0 * frames) }
    let list = AudioBufferList.allocate(maximumBuffers: max(1, channels.count))
    defer { free(list.unsafeMutablePointer) }
    list.count = channels.count
    let pointers = storage.indices.map { i in
        UnsafeMutablePointer<Float>.allocate(capacity: max(1, storage[i].count))
    }
    defer { pointers.forEach { $0.deallocate() } }
    for (i, c) in channels.enumerated() {
        pointers[i].initialize(from: storage[i], count: storage[i].count)
        list[i] = AudioBuffer(mNumberChannels: UInt32(c), mDataByteSize: UInt32(storage[i].count * 4),
                              mData: UnsafeMutableRawPointer(pointers[i]))
    }
    var lim = limiter
    input.withUnsafeBufferPointer { inBuf in
        AudioRender.renderPair(input: inBuf.baseAddress!, inChannels: inChannels,
                               inFrames: input.count / inChannels, outputs: AudioBuffers(list.unsafeMutablePointer),
                               left: pair.0, right: pair.1, startGain: start, endGain: end, limiter: &lim)
    }
    for i in storage.indices { storage[i] = Array(UnsafeBufferPointer(start: pointers[i], count: storage[i].count)) }
    return (storage, lim)
}

@Test func aStereoDeviceGetsAStraightCopy() {
    let input: [Float] = [1, -1, 0.5, -0.5, 0.25, -0.25]
    #expect(renderPair(input, into: [2], frames: 3).out == [input])
}

@Test func thePreferredPairCarriesTheAppOnAMultichannelStream() {
    // An interface whose speakers sit on outputs 3–4: nothing on 1–2 or 5–8.
    let out = renderPair([1, -1, 0.5, -0.5], into: [8], frames: 2, pair: (2, 3)).out[0]
    #expect(out == [0, 0, 1, -1, 0, 0, 0, 0,
                    0, 0, 0.5, -0.5, 0, 0, 0, 0])
}

@Test func onlyTheStreamHoldingThePairPlays() {
    // Four stereo streams, pair 5–6: the third stream plays, the rest are silent. (Positional
    // copying played the app on every stream's first two channels.)
    let out = renderPair([1, -1], into: [2, 2, 2, 2], frames: 1, pair: (4, 5)).out
    #expect(out == [[0, 0], [0, 0], [1, -1], [0, 0]])
}

@Test func withNoPreferenceOnlyTheFirstTwoChannelsPlay() {
    let out = renderPair([1, -1], into: [2, 2], frames: 1).out
    #expect(out == [[1, -1], [0, 0]])
}

@Test func aPairCanSpanTwoStreams() {
    // One stream per channel: left in the first, right in the second.
    let out = renderPair([1, -1, 0.5, -0.5], into: [1, 1, 1], frames: 2).out
    #expect(out == [[1, 0.5], [-1, -0.5], [0, 0]])
}

@Test func aMonoDeviceGetsBothSidesFolded() {
    let out = renderPair([1, 0, 0.5, 0.5], into: [1], frames: 2).out[0]
    #expect(out == [0.5, 0.5])
}

@Test func monoInputReachesBothSidesOfThePair() {
    let out = renderPair([0.5, 0.25], inChannels: 1, into: [4], frames: 2, pair: (2, 3)).out[0]
    #expect(out == [0, 0, 0.5, 0.5, 0, 0, 0.25, 0.25])
}

@Test func thePairRenderZeroesFramesTheInputDoesNotCover() {
    let out = renderPair([1, -1], into: [4], frames: 3, pair: (0, 1)).out[0]
    #expect(out == [1, -1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
}

@Test func thePairRenderRampsAndLimitsLikeMix() {
    // Same frames, same gains: the pair's two channels match `mix` sample for sample, and the
    // limiter ends on the same reduction in every stream that rendered.
    let input = sine(frames: 256)
    let reference = boost(input, from: 1, to: 2)
    let paired = renderPair(input, into: [2, 2], frames: 256, pair: (2, 3), from: 1, to: 2)
    #expect(paired.out[1] == reference.out)
    #expect(paired.out[0].allSatisfy { $0 == 0 })
    #expect(paired.limiter.reduction == reference.limiter.reduction)
    #expect(paired.out[1].allSatisfy { abs($0) <= Limiter.ceiling })
}

@Test func aPairSpanningStreamsEndsOnOneLimiterState() {
    let input = sine(frames: 128)
    let split = renderPair(input, into: [1, 1], frames: 128, from: 2, to: 2)
    let whole = renderPair(input, into: [2], frames: 128, from: 2, to: 2)
    #expect(split.limiter.reduction == whole.limiter.reduction)
    #expect(split.out[0] == stride(from: 0, to: 256, by: 2).map { whole.out[0][$0] })
    #expect(split.out[1] == stride(from: 1, to: 256, by: 2).map { whole.out[0][$0] })
}
