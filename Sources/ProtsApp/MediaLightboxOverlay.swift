import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Vision

/// Background actor running Apple Vision on-device OCR (`VNRecognizeTextRequest`).
public actor VisionOCRService {
    public init() {}

    /// Normalizes and joins recognized text lines cleanly.
    public nonisolated static func normalizeOCRText(_ lines: [String]) -> String {
        lines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    /// Runs `.accurate` on-device Vision OCR on a local image URL.
    public func recognizeText(at imageURL: URL) -> String {
        guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return ""
        }
        return recognizeText(in: cgImage)
    }

    public func recognizeText(in cgImage: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            return Self.normalizeOCRText(lines)
        } catch {
            return ""
        }
    }
}

/// Manages the native Media Lightbox (`Cmd + Y`) and instant Vision OCR (`Cmd + Shift + O`).
@MainActor
public final class MediaLightboxController: ObservableObject {
    @Published public var isPresented: Bool = false
    @Published public var activeImageURL: URL?
    @Published private(set) public var extractedText: String = ""
    @Published private(set) public var isProcessingOCR: Bool = false
    @Published private(set) public var ocrRunCount: Int = 0

    private let ocrService = VisionOCRService()

    public init() {}

    public func openLightbox(imageURL: URL? = nil) {
        activeImageURL = imageURL
        extractedText = ""
        isPresented = true
    }

    public func close() {
        isPresented = false
        extractedText = ""
    }

    /// Runs Vision OCR on `imageURL`, copies result to `NSPasteboard.general`, and schedules
    /// clipboard auto-clear when in isolated modes (Vault / Ephemeral).
    public func runOCRAndCopy(
        imageURL: URL,
        privacyManager: PrivacySecurityManager,
        isIsolatedMode: Bool
    ) async -> String {
        isProcessingOCR = true
        defer { isProcessingOCR = false }

        let text = await ocrService.recognizeText(at: imageURL)
        extractedText = text
        ocrRunCount += 1

        if !text.isEmpty {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            if isIsolatedMode {
                privacyManager.scheduleClipboardAutoClearIfOwned(expectedChangeCount: pb.changeCount)
            }
        }
        return text
    }
}
