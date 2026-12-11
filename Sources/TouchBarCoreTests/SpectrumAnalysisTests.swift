import Foundation
import TouchBarCore

/// `count` samples of a sine at `frequency` Hz, sampled at `rate`.
private func sine(_ frequency: Double, count: Int, rate: Double = 48_000, amplitude: Float = 1) -> [Float] {
    (0..<count).map { amplitude * Float(sin(2 * Double.pi * frequency * Double($0) / rate)) }
}

private func interleave(_ left: [Float], _ right: [Float]) -> [Float] {
    zip(left, right).flatMap { [$0, $1] }
}

private func loudestBin(_ magnitudes: [Float]) -> Int {
    // Skip DC: vDSP packs Nyquist into bin 0's imaginary part.
    magnitudes.indices.dropFirst().max { magnitudes[$0] < magnitudes[$1] } ?? 0
}

private func copyLatest(_ ring: SpectrumRing, _ count: Int) -> (ok: Bool, frames: [Float]) {
    var out = [Float](repeating: .nan, count: count)
    let ok = out.withUnsafeMutableBufferPointer { ring.copyLatest(count, into: $0.baseAddress!) }
    return (ok, out)
}

private func write(_ ring: SpectrumRing, interleaved samples: [Float], channels: Int) {
    samples.withUnsafeBufferPointer {
        ring.writer.write(interleaved: $0.baseAddress!, frames: samples.count / channels, channels: channels)
    }
}

func runSpectrumAnalysisTests() {
    suite("SpectrumRing: de-interleave")

    let ring = SpectrumRing(capacity: 64)
    expect(ring.capacity == 64 && ring.maxFrames == 32, "capacity is kept, reads/writes cap at half")
    expect(SpectrumRing(capacity: 100).capacity == 128, "capacity rounds up to a power of two")
    expect(copyLatest(ring, 4).frames == [0, 0, 0, 0], "an empty ring reads as silence")

    // L/R interleaved: each frame becomes (L + R) / 2.
    write(ring, interleaved: interleave([1, 3, 5], [3, 5, 7]), channels: 2)
    expect(ring.framesWritten == 3, "counts frames, not samples", "\(ring.framesWritten)")
    let (ok, frames) = copyLatest(ring, 3)
    expect(ok && frames == [2, 4, 6], "interleaved stereo folds to the L+R average", "\(frames)")
    expect(copyLatest(ring, 5).frames == [0, 0, 2, 4, 6], "a longer read zero-pads the front")
    expect(ring.latestPeak == 6, "latest peak is the loudest mono sample of the last write", "\(ring.latestPeak)")

    // Opposite channels cancel: the mono fold is an average, not "channel 0".
    write(ring, interleaved: interleave([0.5, -0.5], [-0.5, 0.5]), channels: 2)
    expect(copyLatest(ring, 2).frames == [0, 0], "phase-inverted L/R average to silence")
    expect(ring.latestPeak == 0, "and report a zero peak")

    let planar = SpectrumRing(capacity: 64)
    let left: [Float] = [1, 2, 3], right: [Float] = [3, 4, 5]
    left.withUnsafeBufferPointer { l in right.withUnsafeBufferPointer { r in
        planar.writer.write(left: l.baseAddress!, right: r.baseAddress!, frames: 3)
    } }
    expect(copyLatest(planar, 3).frames == [2, 3, 4], "non-interleaved L/R also average")
    left.withUnsafeBufferPointer { planar.writer.write(left: $0.baseAddress!, right: nil, frames: 3) }
    expect(copyLatest(planar, 3).frames == [1, 2, 3], "a lone channel is copied as is")

    let quad = SpectrumRing(capacity: 64)
    write(quad, interleaved: [1, 2, 3, 6], channels: 4)
    expect(copyLatest(quad, 1).frames == [3], "more channels average too")

    suite("SpectrumRing: wrap and overflow")

    let wrap = SpectrumRing(capacity: 64)
    var next: Float = 0
    for _ in 0..<30 {   // 210 frames through a 64-frame ring, in odd-sized writes
        let chunk = (0..<7).map { _ -> Float in next += 1; return next }
        write(wrap, interleaved: chunk, channels: 1)
    }
    let latest = copyLatest(wrap, 32)
    expect(latest.ok && latest.frames == (179...210).map(Float.init), "reads the newest frames across the wrap",
           "\(latest.frames.first ?? -1)…\(latest.frames.last ?? -1)")

    let big = SpectrumRing(capacity: 64)
    write(big, interleaved: (1...100).map(Float.init), channels: 1)
    expect(big.framesWritten == 32, "a write larger than maxFrames keeps only the newest maxFrames")
    expect(copyLatest(big, 32).frames == (69...100).map(Float.init), "and they are the newest ones")

    suite("SpectrumRing: concurrent reader never sees a torn span")

    // One thread writes a ramp as fast as it can; the reader checks every span it accepts is a run of
    // consecutive values. Rejected (torn) reads are allowed; accepted torn ones are not.
    let race = SpectrumRing(capacity: 1024)
    let done = DispatchSemaphore(value: 0)
    let writerRing = race
    Thread.detachNewThread {
        var chunk = [Float](repeating: 0, count: 256)
        var value: Float = 0
        for _ in 0..<20_000 {
            for i in chunk.indices { value += 1; if value >= 8_000_000 { value = 1 }; chunk[i] = value }
            chunk.withUnsafeBufferPointer { writerRing.writer.write(interleaved: $0.baseAddress!, frames: 256, channels: 1) }
        }
        done.signal()
    }
    var accepted = 0, broken = 0, rejected = 0
    var span = [Float](repeating: 0, count: 256)
    while done.wait(timeout: .now()) == .timedOut {
        let before = race.framesWritten   // under 256, the span is zero-padded, not a ramp
        let good = span.withUnsafeMutableBufferPointer { race.copyLatest(256, into: $0.baseAddress!) }
        guard good else { rejected += 1; continue }
        guard before >= 256 else { continue }
        accepted += 1
        for i in 1..<span.count where span[i] != span[i - 1] + 1 && span[i] != 1 { broken += 1; break }
    }
    expect(accepted > 0, "the reader got through while the writer ran", "accepted \(accepted), rejected \(rejected)")
    expect(broken == 0, "no accepted span is torn", "\(broken) of \(accepted)")

    suite("SpectrumAnalyzer: a sine lands in its bin")

    let analyzer = SpectrumAnalyzer(fftSize: 1024, waveCount: 96)
    expect(analyzer.magnitudes.count == 512 && analyzer.wave.count == 96, "buffer sizes follow fftSize and waveCount")

    // 1500 Hz at 48 kHz is exactly bin 32 of 1024 (46.875 Hz per bin).
    analyzer.analyze(samples: sine(1500, count: 1024))
    expect(loudestBin(analyzer.magnitudes) == 32, "1500 Hz peaks in bin 32", "\(loudestBin(analyzer.magnitudes))")
    let fullScale = analyzer.magnitudes[32]
    expect(fullScale > 0.75 && fullScale < 0.9, "a full-scale sine reads about 0.82 (normalised Hann)", "\(fullScale)")
    expect(abs(analyzer.peak - 1) < 0.01, "peak is the window's loudest sample", "\(analyzer.peak)")

    analyzer.analyze(samples: sine(1000, count: 1024))
    expect(loudestBin(analyzer.magnitudes) == 21, "1000 Hz peaks in bin 21 (21.3 bins)", "\(loudestBin(analyzer.magnitudes))")
    analyzer.analyze(samples: sine(6000, count: 1024, amplitude: 0.1))
    expect(loudestBin(analyzer.magnitudes) == 128, "6 kHz peaks in bin 128", "\(loudestBin(analyzer.magnitudes))")
    expect(abs(analyzer.magnitudes[128] - fullScale * 0.1) < 0.01, "amplitude scales linearly")

    analyzer.analyze(samples: [Float](repeating: 0, count: 1024))
    expect(analyzer.magnitudes.allSatisfy { $0 == 0 } && analyzer.peak == 0, "silence analyses to all-zero bins")

    suite("SpectrumAnalyzer: stereo through the ring keeps its frequency (the octave bug)")

    // Before the fix the IOProc fed interleaved L/R to the FFT as if it were mono, so every tone read
    // an octave low: 1500 Hz landed in bin 16.
    let stereo = interleave(sine(1500, count: 1024), sine(1500, count: 1024))
    analyzer.analyze(samples: Array(stereo.suffix(1024)))
    expect(loudestBin(analyzer.magnitudes) == 16, "(interleaved read as mono lands an octave low: bin 16)",
           "\(loudestBin(analyzer.magnitudes))")

    let stereoRing = SpectrumRing(capacity: 4096)
    write(stereoRing, interleaved: stereo, channels: 2)
    expect(analyzer.analyze(stereoRing), "analyses when new frames arrived")
    expect(loudestBin(analyzer.magnitudes) == 32, "de-interleaved stereo 1500 Hz peaks in bin 32",
           "\(loudestBin(analyzer.magnitudes))")
    expect(!analyzer.analyze(stereoRing), "nothing new since the last analysis: skipped")
    write(stereoRing, interleaved: interleave(sine(3000, count: 1024), sine(3000, count: 1024)), channels: 2)
    expect(analyzer.analyze(stereoRing) && loudestBin(analyzer.magnitudes) == 64, "a new block is analysed (3 kHz, bin 64)")

    suite("SpectrumAnalyzer: wave trace")

    analyzer.analyze(samples: (0..<1024).map { Float($0) / 1024 })
    // The trace spans the newest half of the window: 96 points, 5 frames apart, ending near the end.
    expect(analyzer.wave.count == 96, "wave has waveCount points")
    expect(analyzer.wave.last == Float(1024 - 5) / 1024, "the last point is the newest sampled frame",
           "\(analyzer.wave.last ?? -1)")
    expect(zip(analyzer.wave, analyzer.wave.dropFirst()).allSatisfy { abs($1 - $0 - 5.0 / 1024) < 1e-6 },
           "points are evenly spaced")

    suite("spectrumBins on a real spectrum")

    analyzer.analyze(samples: sine(120, count: 1024, amplitude: 0.3))
    let bass = spectrumBins(analyzer.magnitudes, count: 8)
    analyzer.analyze(samples: sine(9000, count: 1024, amplitude: 0.3))
    let treble = spectrumBins(analyzer.magnitudes, count: 8)
    let bassBar = bass.indices.max { bass[$0] < bass[$1] } ?? -1
    let trebleBar = treble.indices.max { treble[$0] < treble[$1] } ?? -1
    // Bands are log-spaced from bin 2 (94 Hz) with a +4 dB/band tilt, so 120 Hz (bins 2–3) tops bar 0 or 1.
    expect(bassBar <= 1, "a 120 Hz tone lights the left quarter", "\(bass)")
    expect(trebleBar >= 6, "a 9 kHz tone lights a right-hand bar", "\(treble)")

    suite("VisualizerRest (flat detection)")

    expect(isVisuallyFlat([0, 0.009, -0.009]), "values under the threshold are flat")
    expect(!isVisuallyFlat([0, 0.02]), "one visible value is not flat")
    expect(isVisuallyFlat([]), "nothing is flat")

    var rest = VisualizerRest(historyLength: 3)
    expect(rest.isFlat && rest.historyIsFlat, "starts at rest: nothing drawn yet is blank")
    rest.note(bars: [0.5, 0], wave: [0])
    expect(!rest.isFlat, "a visible bar is not flat")
    rest.note(bars: [0, 0], wave: [0.2])
    expect(!rest.isFlat, "a visible wave is not flat")
    rest.note(bars: [0.005, 0], wave: [0.001])
    expect(rest.isFlat && !rest.historyIsFlat, "one flat frame rests bars and wave, not the spectrogram")
    rest.note(bars: [0, 0], wave: [0]); rest.note(bars: [0, 0], wave: [0])
    expect(rest.historyIsFlat && rest.flatFrames == 3, "historyLength flat frames rest the spectrogram too")
    rest.note(bars: [0, 0], wave: [0])
    expect(rest.flatFrames == 3, "the count is capped")
    rest.note(bars: [0.3, 0], wave: [0])
    expect(!rest.isFlat && rest.flatFrames == 0, "sound resets it")
    rest.note(bars: [0, 0], wave: [0])
    rest.historyCleared()
    expect(rest.historyIsFlat, "clearing the history rests the spectrogram at once")
    var loud = VisualizerRest(historyLength: 3)
    loud.note(bars: [0.4], wave: [0]); loud.historyCleared()
    expect(!loud.isFlat, "clearing the history doesn't rest a visible frame")
}
