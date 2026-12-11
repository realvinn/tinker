import CoreAudioTypes
import Foundation

/// The sample-level half of a tap's render pass, kept pure over raw pointers so
/// the channel arithmetic is testable without a running device.
///
/// Real-time discipline: no allocation, no locks, no ARC traffic — every entry
/// point here runs on an IOProc thread. Loops are plain `while` loops over
/// pointers: a `map`, a `for-in` over a Collection, or an Array anywhere here
/// allocates or goes through unspecialised generic dispatch on the audio thread.
public enum AudioRender {
    /// Copy one interleaved input block into one interleaved output block,
    /// applying `gain`. Shorthand for a ramp that starts and ends at `gain`.
    public static func mix(input: UnsafePointer<Float>,
                           inChannels: Int,
                           inFrames: Int,
                           output: UnsafeMutablePointer<Float>,
                           outChannels: Int,
                           outFrames: Int,
                           gain: Float) {
        mix(input: input, inChannels: inChannels, inFrames: inFrames,
            output: output, outChannels: outChannels, outFrames: outFrames,
            startGain: gain, endGain: gain)
    }

    /// Copy one interleaved input block into one interleaved output block,
    /// moving the gain linearly from `startGain` on the first frame written to
    /// `endGain` on the last.
    ///
    /// The ramp is what keeps gain changes inaudible as changes: a slider drag
    /// applied as one step per buffer is a staircase (zipper noise at the IO
    /// rate), and mute as a step is a click. The caller feeds this buffer's
    /// `endGain` in as the next buffer's `startGain`, so the level is continuous
    /// across buffers and a change always takes exactly one buffer.
    ///
    /// Both blocks are addressed in *frames*, not floats. A tap is a stereo
    /// mixdown while the device it renders to can be anything the HAL offers
    /// (an 8-channel AV receiver over HDMI, a mono headset), so treating a
    /// buffer's float count as its frame count writes the wrong samples into
    /// the wrong channels — the audio comes out chopped and pitch-shifted.
    ///
    /// Channel mapping is positional (the tap's render uses `renderPair`, which places the stereo
    /// mix on the device's preferred pair instead): channel *i* of the input drives channel
    /// *i* of the output, output channels the input doesn't reach are silenced
    /// (an HDMI receiver's surround channels stay quiet rather than repeating
    /// the front pair), and a multichannel input into a mono device is averaged
    /// so one side of the mix isn't simply dropped.
    ///
    /// Frames the input doesn't cover are zeroed, so a short input block never
    /// leaves the tail of the output buffer replaying stale audio.
    ///
    /// `limiter`: a boosted gain (above 1) goes through it, so the boost can't clip. Frames at or
    /// below 1 are never pulled down by it, only let back up while an earlier boost's reduction
    /// releases, so they never come out louder than the input or the gain asks; once it has
    /// released, the limiter is bypassed and the copy is bit-exact.
    public static func mix(input: UnsafePointer<Float>,
                           inChannels: Int,
                           inFrames: Int,
                           output: UnsafeMutablePointer<Float>,
                           outChannels: Int,
                           outFrames: Int,
                           startGain: Float,
                           endGain: Float,
                           limiter: inout Limiter) {
        guard outChannels > 0, outFrames > 0 else { return }
        let total = outFrames * outChannels
        guard inChannels > 0, inFrames > 0 else {
            silence(output, count: total)
            return
        }
        let frames = min(inFrames, outFrames)
        // Exact endpoints: frame 0 gets `startGain`, frame `frames - 1` gets `endGain`. The
        // next buffer starts where this one ended, so the ramp repeats one gain for one frame,
        // which is inaudible, and a constant gain stays bit-exact.
        let step = frames > 1 ? (endGain - startGain) / Float(frames - 1) : 0
        let first = frames > 1 ? startGain : endGain
        let limiting = limiter.isEngaged(startGain: startGain, endGain: endGain)

        if outChannels == 1 && inChannels > 1 {
            // Fold to mono: taking channel 0 alone would lose everything panned right.
            let fold = 1 / Float(inChannels)
            var f = 0
            while f < frames {
                var g = first + step * Float(f)
                let base = f * inChannels
                let boosted = g > 1
                if limiting {
                    // As below: only a boosted frame is pulled down; the rest only release.
                    g *= limiter.gain(forPeak: boosted ? peak(input + base, count: inChannels) * g : 0,
                                      boosted: boosted)
                }
                var sum: Float = 0
                var c = 0
                while c < inChannels { sum += input[base + c]; c += 1 }
                output[f] = limiting && boosted ? Limiter.clamp(sum * fold * g) : sum * (g * fold)
                f += 1
            }
        } else {
            let copy = min(inChannels, outChannels)
            var f = 0
            while f < frames {
                var g = first + step * Float(f)
                let outBase = f * outChannels
                let inBase = f * inChannels
                var c = 0
                if limiting && g > 1 {
                    // Linked: one gain for every channel of the frame, set by the loudest, so
                    // limiting never moves the stereo image.
                    g *= limiter.gain(forPeak: peak(input + inBase, count: inChannels) * g, boosted: true)
                    while c < copy { output[outBase + c] = Limiter.clamp(input[inBase + c] * g); c += 1 }
                } else {
                    // Not boosted: at most the release of an earlier reduction, never a new one,
                    // so a loud app back at 100% isn't held under the ceiling.
                    if limiting { g *= limiter.gain(forPeak: 0, boosted: false) }
                    while c < copy { output[outBase + c] = input[inBase + c] * g; c += 1 }
                }
                while c < outChannels { output[outBase + c] = 0; c += 1 }
                f += 1
            }
        }
        silence(output + frames * outChannels, count: total - frames * outChannels)
    }

    /// `mix` with no boost headroom to guard: gains at or below 1 only.
    public static func mix(input: UnsafePointer<Float>,
                           inChannels: Int,
                           inFrames: Int,
                           output: UnsafeMutablePointer<Float>,
                           outChannels: Int,
                           outFrames: Int,
                           startGain: Float,
                           endGain: Float) {
        var limiter = Limiter(releaseCoefficient: 0)
        mix(input: input, inChannels: inChannels, inFrames: inFrames,
            output: output, outChannels: outChannels, outFrames: outFrames,
            startGain: startGain, endGain: endGain, limiter: &limiter)
    }

    // MARK: The device's stereo pair

    /// The two output channels a stereo tap plays on, 0-based across every output channel of the
    /// device (all its buffers, in buffer order). `left` / `right` are the device's preferred
    /// stereo pair (`kAudioDevicePropertyPreferredChannelsForStereo`, made 0-based; -1 when it has
    /// none): Audio MIDI Setup's "Configure Speakers", which on an interface or AV receiver is often
    /// not 1–2. Used when both are channels the device has; otherwise its first two, and a
    /// one-channel device carries both sides on its only channel. The same choice the HAL makes
    /// for a stereo app playing there on its own, so a routed or turned-down app comes out of the
    /// speakers it would have used.
    @inline(__always)
    public static func stereoPair(left: Int, right: Int, totalChannels: Int) -> (left: Int, right: Int) {
        if totalChannels <= 1 { return (0, 0) }
        if left >= 0, right >= 0, left < totalChannels, right < totalChannels { return (left, right) }
        return (0, 1)
    }

    /// A stereo pair (`left`, `right`; -1 for none) as one word, so a pair that changes while IO
    /// runs is published with one atomic store and read with one load: two separate atomics let a
    /// cycle see the new left with the old right (2 and 1, between pairs 1–2 and 3–4). Each side
    /// keeps its low 32 bits, far more channels than any device has.
    @inline(__always)
    public static func packPair(left: Int, right: Int) -> UInt64 {
        UInt64(UInt32(truncatingIfNeeded: left)) << 32 | UInt64(UInt32(truncatingIfNeeded: right))
    }

    /// `packPair`'s pair back.
    @inline(__always)
    public static func unpackPair(_ bits: UInt64) -> (left: Int, right: Int) {
        (Int(Int32(truncatingIfNeeded: bits >> 32)), Int(Int32(truncatingIfNeeded: bits)))
    }

    /// One IO cycle's output: the tap's stereo frames into the device's stereo pair
    /// (`stereoPair`), ramped and limited as in `mix`, with every other channel of every output
    /// buffer silent. The pair may lie in one buffer or span two (a device with one stream per
    /// channel); a buffer holding neither side is zeroed whole.
    ///
    /// Positional copying into every buffer is what this replaces: on a device with several
    /// streams it repeated the app on each stream's first two channels, and it ignored a pair set
    /// to anything but 1–2.
    ///
    /// The limiter's course depends only on the tap's frames and the gains, so every buffer that
    /// renders starts from `limiter` and ends on the same reduction, which is handed back.
    public static func renderPair(input: UnsafePointer<Float>,
                                  inChannels: Int,
                                  inFrames: Int,
                                  outputs: AudioBuffers,
                                  left: Int,
                                  right: Int,
                                  startGain: Float,
                                  endGain: Float,
                                  limiter: inout Limiter) {
        let count = outputs.count
        var total = 0
        var i = 0
        while i < count { total += Int(outputs[i].mNumberChannels); i += 1 }
        let pair = stereoPair(left: left, right: right, totalChannels: total)
        let before = limiter
        var base = 0
        i = 0
        while i < count {
            let buffer = outputs[i]
            i += 1
            let channels = Int(buffer.mNumberChannels)
            let first = base
            base += channels
            guard let data = buffer.mData else { continue }
            let l = pair.left >= first && pair.left < base ? pair.left - first : -1
            let r = pair.right >= first && pair.right < base ? pair.right - first : -1
            guard channels > 0, l >= 0 || r >= 0 else {
                memset(data, 0, Int(buffer.mDataByteSize))
                continue
            }
            var bufferLimiter = before
            mixPair(input: input, inChannels: inChannels, inFrames: inFrames,
                    output: data.assumingMemoryBound(to: Float.self), outChannels: channels,
                    outFrames: Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels),
                    left: l, right: r, startGain: startGain, endGain: endGain, limiter: &bufferLimiter)
            limiter = bufferLimiter
        }
    }

    /// One output block: the input's first channel to output channel `left`, its second (its
    /// first again, for mono input) to `right`, every other channel silent. -1 leaves that side
    /// out (it lies in another buffer); `left == right` folds both sides onto that one channel.
    /// Gains, ramp and limiter work as in `mix`: a frame at or below 1 is never pulled down, and
    /// an unramped unity copy is bit-exact.
    public static func mixPair(input: UnsafePointer<Float>,
                               inChannels: Int,
                               inFrames: Int,
                               output: UnsafeMutablePointer<Float>,
                               outChannels: Int,
                               outFrames: Int,
                               left: Int,
                               right: Int,
                               startGain: Float,
                               endGain: Float,
                               limiter: inout Limiter) {
        guard outChannels > 0, outFrames > 0 else { return }
        let total = outFrames * outChannels
        guard inChannels > 0, inFrames > 0 else {
            silence(output, count: total)
            return
        }
        let frames = min(inFrames, outFrames)
        let step = frames > 1 ? (endGain - startGain) / Float(frames - 1) : 0
        let first = frames > 1 ? startGain : endGain
        let limiting = limiter.isEngaged(startGain: startGain, endGain: endGain)
        let second = inChannels > 1 ? 1 : 0
        let folded = left >= 0 && left == right
        var f = 0
        while f < frames {
            var g = first + step * Float(f)
            let inBase = f * inChannels
            let outBase = f * outChannels
            let boosted = g > 1
            if limiting {
                // As in `mix`: linked across the input's channels, and only a boosted frame is
                // pulled down; the rest only release.
                g *= limiter.gain(forPeak: boosted ? peak(input + inBase, count: inChannels) * g : 0,
                                  boosted: boosted)
            }
            let clamped = limiting && boosted
            var c = 0
            while c < outChannels { output[outBase + c] = 0; c += 1 }
            if folded {
                let v = (input[inBase] + input[inBase + second]) * (g * 0.5)
                output[outBase + left] = clamped ? Limiter.clamp(v) : v
            } else {
                if left >= 0 {
                    let v = input[inBase] * g
                    output[outBase + left] = clamped ? Limiter.clamp(v) : v
                }
                if right >= 0 {
                    let v = input[inBase + second] * g
                    output[outBase + right] = clamped ? Limiter.clamp(v) : v
                }
            }
            f += 1
        }
        silence(output + frames * outChannels, count: total - frames * outChannels)
    }

    /// The largest absolute sample among `count`: a peak meter's reading. 0 for digital silence.
    @inline(__always)
    public static func peak(_ samples: UnsafePointer<Float>, count: Int) -> Float {
        var peak: Float = 0
        var i = 0
        while i < count {
            let v = samples[i].magnitude
            if v > peak { peak = v }
            i += 1
        }
        return peak
    }

    /// Which input buffer of an aggregate device carries the process tap. Allocation-free:
    /// the IOProc calls it every cycle.
    ///
    /// An aggregate presents its sub-device's own input streams first and the tap after them,
    /// so buffer 0 is only the tap when the output device records nothing. On anything that
    /// also exposes an input — a USB headset, most displays with audio, a Studio Display —
    /// buffer 0 is the *microphone*, and pairing input to output positionally re-renders mic
    /// audio into the user's speakers while the app it was supposed to carry stays muted.
    ///
    /// The tap announces its own channel count (`kAudioTapPropertyFormat`), so match on that.
    /// Ambiguity is resolved by preferring the last match, because the tap is appended after
    /// the sub-device's streams.
    ///
    /// `cached` is the index this returned last cycle (or -1). It is re-checked rather than
    /// trusted, because the aggregate's stream layout can change under a running IOProc (a
    /// device reconfiguring, a headset's mic appearing): a cached index that no longer points at
    /// the last buffer of the tap's channel count triggers a fresh backwards scan. Returns nil
    /// when nothing matches, which the caller must treat as "no audio this pass" rather than
    /// falling back to a guess.
    public static func tapBufferIndex(_ buffers: AudioBuffers, tapChannels: Int, cached: Int) -> Int? {
        guard tapChannels > 0 else { return nil }
        let count = buffers.count
        if cached >= 0, cached < count, Int(buffers[cached].mNumberChannels) == tapChannels {
            // Still right only while it is the *last* match: a stream of the tap's width
            // appended behind it (the layout grew) would be the tap now.
            var later = cached + 1
            while later < count, Int(buffers[later].mNumberChannels) != tapChannels { later += 1 }
            if later == count { return cached }
        }
        var i = count - 1
        while i >= 0 {
            if Int(buffers[i].mNumberChannels) == tapChannels { return i }
            i -= 1
        }
        return nil
    }

    /// Which of a tap aggregate's input streams the IOProc keeps on, from the streams' channel
    /// counts: only the tap's, the last stream of its width (as `tapBufferIndex` finds it). Every
    /// other input stream belongs to the output device (a headset's or display's microphone) and
    /// is marked off, so starting the IO doesn't start that microphone for samples the render
    /// never reads. Nil when no stream has the tap's width: then nothing is changed.
    public static func inputStreamUsage(streamChannels: [Int], tapChannels: Int) -> [Bool]? {
        guard tapChannels > 0, let tap = streamChannels.lastIndex(of: tapChannels) else { return nil }
        return streamChannels.indices.map { $0 == tap }
    }

    /// True if any of `count` samples is not exactly zero. Stops at the first one, so audible
    /// audio costs a sample or two. Exact digital zero, not a loudness threshold: the tap bug
    /// this watches for delivers all-zero buffers, while a quiet passage, dither or a paused
    /// player's noise floor is still live audio.
    public static func hasSignal(_ samples: UnsafePointer<Float>, count: Int) -> Bool {
        var i = 0
        while i < count {
            if samples[i] != 0 { return true }
            i += 1
        }
        return false
    }

    private static func silence(_ output: UnsafeMutablePointer<Float>, count: Int) {
        var i = 0
        while i < count { output[i] = 0; i += 1 }
    }
}

/// The peak limiter behind the boost. A gain above 1 can push a loud app past full scale, and
/// clipped samples crackle; this pulls each frame back under `ceiling` instead.
///
/// - Instant attack: a frame that would exceed the ceiling is scaled down on that very frame,
///   so no sample ever passes it (no look-ahead, so no added latency).
/// - Exponential release (`releaseTime`), so the gain comes back smoothly rather than pumping.
/// - Linked: one gain per frame for every channel.
/// - Only boosted frames (gain above 1) are pulled down. A frame at or below 1 only lets an earlier
///   reduction release: a loud app back at 100% must not stay held under the ceiling (a master
///   peaking at 0.99 would re-arm it on every buffer). Once released, the render bypasses it
///   and stays bit-exact.
///
/// A plain value the render keeps between buffers (`RenderState` stores `reduction`); nothing here
/// allocates, locks or calls out, so it runs on the IO thread.
public struct Limiter {
    /// The highest level a boosted sample may reach: a little under full scale, leaving room for
    /// the output device's own resampling and conversion.
    public static let ceiling: Float = 0.95
    /// Time constant of the gain's recovery after a peak.
    public static let releaseTime: Double = 0.18

    /// How far the gain is pulled down (0: not at all; the gain applied is `1 - reduction`).
    /// Jumps up on a peak, decays per frame. Kept as the reduction rather than the gain, because
    /// a gain creeping back to 1 in Float stalls about 2.6e-4 short of it (each frame's step drops
    /// below the spacing of floats near 1), and the bypass would never take over again.
    public var reduction: Float
    /// Per-frame decay factor of `reduction` for the sample rate in use (`coefficient(sampleRate:)`).
    public var releaseCoefficient: Float

    public init(reduction: Float = 0, releaseCoefficient: Float) {
        self.reduction = reduction
        self.releaseCoefficient = releaseCoefficient
    }

    public init(sampleRate: Double) {
        self.init(releaseCoefficient: Self.coefficient(sampleRate: sampleRate))
    }

    /// The gain in force (1: no reduction).
    public var envelope: Float { 1 - reduction }

    /// The per-frame decay factor: `reduction` shrinks by this each frame, giving `releaseTime`
    /// as the time constant at `sampleRate`. Recalculated when the rate changes (a tap is rebuilt
    /// on a new sample rate).
    public static func coefficient(sampleRate: Double) -> Float {
        guard sampleRate > 0 else { return 0 }
        return Float(exp(-1 / (releaseTime * sampleRate)))
    }

    /// Whether a buffer ramping between these gains must go through the limiter: it is boosted,
    /// or the limiter is still releasing from an earlier peak (dropping it mid-release would
    /// jump the level).
    @inline(__always)
    public func isEngaged(startGain: Float, endGain: Float) -> Bool {
        startGain > 1 || endGain > 1 || reduction > 0
    }

    /// Advance one frame whose loudest channel would reach `peak` at the requested gain, and
    /// return the gain to apply to it. `boosted`: the requested gain is above 1. Only then may
    /// the frame pull the gain down; otherwise it only releases.
    @inline(__always)
    public mutating func gain(forPeak peak: Float, boosted: Bool = true) -> Float {
        // Release first; drop the last 0.0001 dB so the bit-exact bypass can take over.
        var r = reduction * releaseCoefficient
        if r < 1e-5 { r = 0 }
        // Instant attack: never let a boosted frame past the ceiling.
        if boosted && peak * (1 - r) > Self.ceiling { r = 1 - Self.ceiling / peak }
        reduction = r
        return 1 - r
    }

    /// Float rounding of `ceiling / peak × sample` can land a hair above the ceiling; the limited
    /// path clamps so "never exceeds" holds exactly.
    @inline(__always)
    public static func clamp(_ v: Float) -> Float { min(ceiling, max(-ceiling, v)) }
}

/// An `AudioBufferList` as the IOProc sees it, read with plain pointer arithmetic.
///
/// The CoreAudio overlay's `UnsafeMutableAudioBufferListPointer` is the usual way in, but none
/// of it is inlinable: every `count` and subscript is a call into `libswiftCoreAudio` through
/// its metadata accessor, value witnesses and a `_read` coroutine. That has no place on the
/// audio thread. The C layout is fixed (`UInt32 mNumberBuffers`, then `mNumberBuffers`
/// `AudioBuffer`s at the struct's alignment), so this reads it directly.
public struct AudioBuffers {
    public let count: Int
    public let base: UnsafeMutablePointer<AudioBuffer>

    @inlinable @inline(__always)
    public init(_ list: UnsafePointer<AudioBufferList>) {
        count = Int(list.pointee.mNumberBuffers)
        // The array follows the UInt32 count, rounded up to AudioBuffer's alignment (8 on
        // 64-bit): the same arithmetic the C compiler did, folded to a constant.
        let align = MemoryLayout<AudioBuffer>.alignment
        let offset = (MemoryLayout<UInt32>.size + align - 1) & ~(align - 1)
        base = UnsafeMutableRawPointer(mutating: list).advanced(by: offset)
            .assumingMemoryBound(to: AudioBuffer.self)
    }

    @inlinable @inline(__always)
    public init(_ list: UnsafeMutablePointer<AudioBufferList>) {
        self.init(UnsafePointer(list))
    }

    @inlinable @inline(__always)
    public subscript(index: Int) -> AudioBuffer { base[index] }
}
