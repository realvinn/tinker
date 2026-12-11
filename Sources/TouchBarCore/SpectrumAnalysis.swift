import Accelerate
import Foundation
import Synchronization

/// The hand-off between the visualizer's audio IOProc and its 20 Hz analysis: a single-producer,
/// single-consumer ring of mono samples.
///
/// The IO thread writes through a `Writer`, a plain struct of pointers, so the IOProc captures no
/// class reference (no retain/release per cycle), takes no lock and allocates nothing. It folds each
/// frame to mono (the average of its channels) and publishes the new frame count with a release
/// store. The reader copies the newest frames and then re-checks the count: if the writer could have
/// reached the copied span meanwhile, the copy is reported torn and the caller skips that frame.
///
/// Memory is allocated once, in `init`, and freed in `deinit`. Keep the ring alive for as long as any
/// IOProc may still write to it (the app's `SpectrumService` owns one for the whole process).
public final class SpectrumRing: @unchecked Sendable {
    /// Frames the ring holds. A power of two.
    public let capacity: Int
    /// The most one write keeps (the newest frames of a larger buffer), and the most one read may
    /// ask for. Half the capacity each, so a read can't overlap a write in flight.
    public var maxFrames: Int { capacity / 2 }

    /// The IO-thread side. Copy it into the IOProc; it stays valid while the ring lives.
    public struct Writer: @unchecked Sendable {
        fileprivate let samples: UnsafeMutablePointer<Float>
        fileprivate let counters: UnsafeMutablePointer<Counters>
        fileprivate let mask: Int

        /// Appends `frames` interleaved frames of `channels` Float samples, each folded to the average
        /// of its channels. Real-time safe.
        public func write(interleaved source: UnsafePointer<Float>, frames: Int, channels: Int) {
            guard frames > 0, channels > 0 else { return }
            let kept = min(frames, (mask + 1) / 2)
            var input = source + (frames - kept) * channels
            let scale = 1 / Float(channels)
            let start = counters.pointee.written.load(ordering: .relaxed)
            var peak: Float = 0
            for i in 0..<kept {
                var sum: Float = 0
                for channel in 0..<channels { sum += input[channel] }
                let mono = sum * scale
                samples[(start &+ i) & mask] = mono
                peak = max(peak, abs(mono))
                input += channels
            }
            publish(start: start, kept: kept, peak: peak)
        }

        /// Appends `frames` non-interleaved frames: the average of `left` and `right` (just `left`
        /// when there is no second channel). Real-time safe.
        public func write(left: UnsafePointer<Float>, right: UnsafePointer<Float>?, frames: Int) {
            guard frames > 0 else { return }
            let kept = min(frames, (mask + 1) / 2)
            let skip = frames - kept
            let start = counters.pointee.written.load(ordering: .relaxed)
            var peak: Float = 0
            if let right {
                for i in 0..<kept {
                    let mono = (left[skip + i] + right[skip + i]) * 0.5
                    samples[(start &+ i) & mask] = mono
                    peak = max(peak, abs(mono))
                }
            } else {
                for i in 0..<kept {
                    let mono = left[skip + i]
                    samples[(start &+ i) & mask] = mono
                    peak = max(peak, abs(mono))
                }
            }
            publish(start: start, kept: kept, peak: peak)
        }

        private func publish(start: Int, kept: Int, peak: Float) {
            counters.pointee.peakBits.store(peak.bitPattern, ordering: .relaxed)
            counters.pointee.written.store(start &+ kept, ordering: .releasing)
        }
    }

    fileprivate struct Counters: ~Copyable {
        /// Frames ever written. Only the writer stores it.
        let written = Atomic<Int>(0)
        /// The peak |sample| of the latest write, as Float bits.
        let peakBits = Atomic<UInt32>(0)
    }

    private let samples: UnsafeMutablePointer<Float>
    private let counters: UnsafeMutablePointer<Counters>

    public let writer: Writer

    /// `capacity` is rounded up to a power of two, at least 64.
    public init(capacity: Int = 8192) {
        var size = 64
        while size < capacity { size <<= 1 }
        self.capacity = size
        samples = .allocate(capacity: size)
        samples.initialize(repeating: 0, count: size)
        counters = .allocate(capacity: 1)
        counters.initialize(to: Counters())
        writer = Writer(samples: samples, counters: counters, mask: size - 1)
    }

    deinit {
        samples.deallocate()
        counters.deinitialize(count: 1)
        counters.deallocate()
    }

    /// Frames written since the ring was made. Changes only when new audio arrives.
    public var framesWritten: Int { counters.pointee.written.load(ordering: .acquiring) }

    /// The peak |sample| of the most recent write (0…1 at full scale).
    public var latestPeak: Float { Float(bitPattern: counters.pointee.peakBits.load(ordering: .relaxed)) }

    /// Copies the newest `count` frames, oldest first, into `destination`. Zero-fills the front when
    /// fewer have ever been written. Returns false when the writer may have overwritten part of the
    /// span during the copy; the caller should drop the result. `count` is at most `maxFrames`.
    @discardableResult
    public func copyLatest(_ count: Int, into destination: UnsafeMutablePointer<Float>) -> Bool {
        precondition(count >= 0 && count <= maxFrames, "SpectrumRing: read larger than maxFrames")
        let end = counters.pointee.written.load(ordering: .acquiring)
        let available = min(count, end)
        let padding = count - available
        if padding > 0 { destination.update(repeating: 0, count: padding) }
        let first = end &- available
        let slot = first & (capacity - 1)
        let head = min(available, capacity - slot)
        (destination + padding).update(from: samples + slot, count: head)
        if available > head { (destination + padding + head).update(from: samples, count: available - head) }
        // The copy's loads must finish before the count is read again (the seqlock reader's fence).
        atomicMemoryFence(ordering: .acquiring)
        let after = counters.pointee.written.load(ordering: .relaxed)
        // A write in flight may run up to maxFrames past `after`; the span is intact while that stays
        // short of the first copied frame's next lap.
        return after &+ maxFrames <= first &+ capacity
    }
}

/// The visualizer's FFT, with every buffer allocated once: a Hann-windowed real FFT of the newest
/// `fftSize` mono frames, reduced to one amplitude per bin, plus a short downsampled trace for the
/// oscilloscope. Not thread-safe; the app runs it on the main thread at the 20 Hz frame rate.
///
/// A full-scale sine centred on bin k reads about 0.82 in `magnitudes[k]` (normalised Hann window,
/// scaled by 1 / fftSize), the scale `spectrumBins` was tuned on. At 48 kHz and 1024 points a bin is
/// 46.875 Hz wide.
public final class SpectrumAnalyzer {
    public let fftSize: Int
    /// Points in `wave`.
    public let waveCount: Int
    /// Frames the oscilloscope trace spans: the newest half of the window, about 10 ms at 48 kHz.
    public var waveSpan: Int { fftSize / 2 }

    /// Amplitude per bin, `fftSize / 2` of them (bin 0 is DC). Rewritten in place by each analysis.
    public private(set) var magnitudes: [Float]
    /// The newest `waveSpan` frames as `waveCount` raw samples (−1…1 at full scale), oldest first.
    public private(set) var wave: [Float]
    /// The peak |sample| of the analysed window.
    public private(set) var peak: Float = 0

    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private let input: UnsafeMutablePointer<Float>
    private let window: UnsafeMutablePointer<Float>
    private let windowed: UnsafeMutablePointer<Float>
    private let real: UnsafeMutablePointer<Float>
    private let imag: UnsafeMutablePointer<Float>
    private let power: UnsafeMutablePointer<Float>
    private var lastAnalysed = -1

    /// `fftSize` must be a power of two, at least 16.
    public init(fftSize: Int = 1024, waveCount: Int = 96) {
        precondition(fftSize >= 16 && fftSize & (fftSize - 1) == 0, "SpectrumAnalyzer: fftSize must be a power of two")
        self.fftSize = fftSize
        self.waveCount = max(2, min(waveCount, fftSize / 2))
        log2n = vDSP_Length(fftSize.trailingZeroBitCount)
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            fatalError("SpectrumAnalyzer: vDSP_create_fftsetup failed")
        }
        self.setup = setup
        let half = fftSize / 2
        input = .allocate(capacity: fftSize); input.initialize(repeating: 0, count: fftSize)
        window = .allocate(capacity: fftSize); window.initialize(repeating: 0, count: fftSize)
        windowed = .allocate(capacity: fftSize); windowed.initialize(repeating: 0, count: fftSize)
        real = .allocate(capacity: half); real.initialize(repeating: 0, count: half)
        imag = .allocate(capacity: half); imag.initialize(repeating: 0, count: half)
        power = .allocate(capacity: half); power.initialize(repeating: 0, count: half)
        vDSP_hann_window(window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        magnitudes = [Float](repeating: 0, count: half)
        wave = [Float](repeating: 0, count: self.waveCount)
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
        for buffer in [input, window, windowed, real, imag, power] { buffer.deallocate() }
    }

    /// Analyses the newest `fftSize` frames in `ring` when audio arrived since the last call. Returns
    /// false, keeping the previous results, when nothing new arrived or the copy was torn.
    @discardableResult
    public func analyze(_ ring: SpectrumRing) -> Bool {
        let written = ring.framesWritten
        guard written != lastAnalysed, ring.copyLatest(fftSize, into: input) else { return false }
        lastAnalysed = written
        run()
        return true
    }

    /// Analyses `samples` (mono) directly: the newest `fftSize` of them, zero-padded at the front
    /// when shorter. For tests and one-off use.
    public func analyze(samples: [Float]) {
        let count = min(samples.count, fftSize)
        let padding = fftSize - count
        input.update(repeating: 0, count: padding)
        samples.withUnsafeBufferPointer { source in
            (input + padding).update(from: source.baseAddress! + (source.count - count), count: count)
        }
        run()
    }

    private func run() {
        let n = vDSP_Length(fftSize)
        let half = fftSize / 2
        vDSP_maxmgv(input, 1, &peak, n)

        let span = waveSpan
        let step = max(1, span / waveCount)
        let waveStart = fftSize - step * waveCount
        wave.withUnsafeMutableBufferPointer { out in
            for i in 0..<out.count { out[i] = input[waveStart + i * step] }
        }

        vDSP_vmul(input, 1, window, 1, windowed, 1, n)
        var split = DSPSplitComplex(realp: real, imagp: imag)
        windowed.withMemoryRebound(to: DSPComplex.self, capacity: half) { complex in
            vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(half))
        }
        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
        vDSP_zvmags(&split, 1, power, 1, vDSP_Length(half))
        // zvmags gives power; the square root is amplitude, and 1 / fftSize undoes the FFT's gain.
        magnitudes.withUnsafeMutableBufferPointer { out in
            var count = Int32(half)
            vvsqrtf(out.baseAddress!, power, &count)
            var scale = 1 / Float(fftSize)
            vDSP_vsmul(out.baseAddress!, 1, &scale, out.baseAddress!, 1, vDSP_Length(half))
        }
    }
}
