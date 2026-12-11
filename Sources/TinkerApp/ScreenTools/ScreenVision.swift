import Foundation
import Vision
import os

private let log = Logger(subsystem: "dev.tinker.app", category: "screen-tools")

/// The Vision request Screen Tools runs against a captured PNG: reading a QR code. It opens its own
/// `VNImageRequestHandler`, runs off the main thread and completes on it. Text is not read here:
/// "Copy Text from Screen" sends the image to the OCR server instead (`OCRServerClient`), so no
/// text recognition runs on this Mac.
enum ScreenVision {
    /// Every QR (or other 2D code) payload found, in the order Vision returns them. Limited to 2D
    /// symbologies: a screenshot is an unlikely way to read a 1D retail barcode, and Vision's
    /// default of every symbology it knows would slow the scan down for no benefit here.
    static func scanBarcodes(at url: URL, completion: @escaping ([String]) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr, .microQR, .aztec, .dataMatrix, .pdf417, .microPDF417]
            let handler = VNImageRequestHandler(url: url, options: [:])
            do {
                try handler.perform([request])
            } catch {
                log.error("barcode scan failed: \(error.localizedDescription, privacy: .public)")
                DispatchQueue.main.async { completion([]) }
                return
            }
            let payloads = (request.results ?? []).compactMap(\.payloadStringValue)
            DispatchQueue.main.async { completion(payloads) }
        }
    }
}
