import AVFoundation
import Foundation

// What passes between the microphone and the speech server, kept free of AppKit and TinkerCore so a
// throwaway command-line probe can compile this file with DictationServerRecognizer.swift and
// TinkerCore's DictationServer.swift and run a sound file through the same pipeline.

/// One piece of the recogniser's output. `isFinal` pieces are settled and never change; the others
/// are the server's current guess for the segment still open and replace each other.
struct DictationPart: Sendable, Equatable {
    var text: String
    var isFinal: Bool
}

/// Reshapes whatever the microphone delivers into the one format the server takes. The converter
/// is rebuilt when the input format changes (a headset connecting mid-session).
final class DictationAudioConverter {
    let outputFormat: AVAudioFormat
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?

    init(outputFormat: AVAudioFormat) { self.outputFormat = outputFormat }

    /// The buffer in `outputFormat`, or nil when the conversion failed or produced nothing.
    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == outputFormat { return buffer }
        if inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: outputFormat)
            inputFormat = buffer.format
        }
        guard let converter else { return nil }
        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return nil }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, out.frameLength > 0 else { return nil }
        return out
    }
}
