import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

public struct DocumentOCRBatch: Sendable {
    public let startPage: Int
    public let pages: [DocumentSearchPage]
    public let nextPage: Int?

    public init(startPage: Int, pages: [DocumentSearchPage], nextPage: Int?) {
        self.startPage = startPage
        self.pages = pages
        self.nextPage = nextPage
    }
}

/// Apple Vision fallback for saved images and PDF pages with little or no embedded text.
public enum DocumentOCR {
    public static let formats: Set<String> = ["pdf", "png", "jpg", "jpeg"]
    private static let maxRasterDimension: CGFloat = 1_536
    private static let maxPagesPerBatch = 16
    private static let maxScansPerBatch = 2
    private static let maxRecognizedCharacters = 8_000
    private static let maxSourcePixels = 64_000_000.0

    public static func read(from url: URL, startPage: Int) throws -> DocumentOCRBatch {
        try read(from: url, startPage: startPage, recognize: recognizeText)
    }

    static func read(
        from url: URL, startPage: Int, recognize: (CGImage) throws -> String
    ) throws -> DocumentOCRBatch {
        if url.pathExtension.lowercased() == "pdf" {
            return try readPDF(from: url, startPage: startPage, recognize: recognize)
        }
        try Task.checkCancellation()
        let finished = DocumentOCRBatch(startPage: startPage, pages: [], nextPage: nil)
        guard startPage == 0, formats.contains(url.pathExtension.lowercased()), isReadableFile(url),
              let raster = rasterizeImage(url) else { return finished }
        let recognized = try? recognize(raster)
        try Task.checkCancellation()
        guard let text = recognized?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return finished }
        let page = DocumentSearchPage(index: nil, text: String(text.prefix(maxRecognizedCharacters)))
        return DocumentOCRBatch(startPage: 0, pages: [page], nextPage: nil)
    }

    /// Runs on a utility executor. A batch owns at most one rendered page at a time.
    public static func readPDF(from url: URL, startPage: Int) throws -> DocumentOCRBatch {
        try readPDF(from: url, startPage: startPage, recognize: recognizeText)
    }

    static func readPDF(
        from url: URL, startPage: Int, recognize: (CGImage) throws -> String
    ) throws -> DocumentOCRBatch {
        try Task.checkCancellation()
        let start = max(0, startPage)
        let finished = DocumentOCRBatch(startPage: start, pages: [], nextPage: nil)
        guard url.pathExtension.lowercased() == "pdf", isReadableFile(url),
              let document = PDFDocument(url: url), !document.isLocked else { return finished }

        let end = min(document.pageCount, DocumentSearchText.maxPDFPages)
        guard start < end else { return finished }
        var pages: [DocumentSearchPage] = []
        var page = start
        var scans = 0
        while page < end, page - start < maxPagesPerBatch, scans < maxScansPerBatch {
            try Task.checkCancellation()
            let index = page
            try autoreleasepool {
                guard let source = document.page(at: index), needsRecognition(source.string),
                      let reference = source.pageRef else { return }
                scans += 1
                guard let raster = rasterize(reference) else { return }
                do {
                    let text = try recognize(raster).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        pages.append(DocumentSearchPage(index: index, text: String(text.prefix(maxRecognizedCharacters))))
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // A damaged or unrecognizable page does not discard the rest of the batch.
                }
            }
            try Task.checkCancellation()
            page += 1
        }
        return DocumentOCRBatch(startPage: start, pages: pages, nextPage: page < end ? page : nil)
    }

    static func needsRecognition(_ text: String?) -> Bool {
        guard let text else { return true }
        // Page numbers and short running headers do not count as a usable text layer.
        return text.lazy.filter(\.isLetter).prefix(24).count < 24
    }

    private static func isReadableFile(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let bytes = values.fileSize else { return false }
        return bytes <= DocumentSearchText.maxFileSize
    }

    private static func rasterizeImage(_ url: URL) -> CGImage? {
        let metadataOnly = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, metadataOnly),
              let type = CGImageSourceGetType(source) as String?,
              type == UTType.png.identifier || type == UTType.jpeg.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, metadataOnly) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0, width * height <= maxSourcePixels else { return nil }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxRasterDimension),
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }

    private static func rasterize(_ page: CGPDFPage) -> CGImage? {
        let bounds = page.getBoxRect(.cropBox)
        let rotated = !page.rotationAngle.isMultiple(of: 180)
        let width = rotated ? bounds.height : bounds.width
        let height = rotated ? bounds.width : bounds.height
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        let longest = max(width, height)
        let pixelsWide = max(1, Int(maxRasterDimension * (width / longest)))
        let pixelsHigh = max(1, Int(maxRasterDimension * (height / longest)))
        let canvas = CGRect(x: 0, y: 0, width: pixelsWide, height: pixelsHigh)
        guard let context = CGContext(data: nil, width: pixelsWide, height: pixelsHigh,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(canvas)
        // The drawing transform turns the page upright but never enlarges it, so the scale is applied here.
        context.scaleBy(x: canvas.width / width, y: canvas.height / height)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: width, height: height),
                                                     rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        return context.makeImage()
    }

    /// The person's Mac languages the recognizer knows, in their order. Vision reads the first one's script best.
    static func recognitionLanguages(preferred: [String], supported: [String]) -> [String] {
        func parts(_ identifier: String) -> Locale.Language.Components {
            .init(language: .init(identifier: Locale.Language(identifier: identifier).maximalIdentifier))
        }
        var languages: [String] = []
        for language in preferred {
            let wanted = parts(language)
            let match = supported.first { $0 == language } ?? supported.first {
                let known = parts($0)
                return known.languageCode == wanted.languageCode && known.script == wanted.script
            }
            if let match, !languages.contains(match) { languages.append(match) }
        }
        return languages
    }

    private static func recognizeText(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        let supported = (try? request.supportedRecognitionLanguages()) ?? []
        let languages = recognitionLanguages(preferred: Locale.preferredLanguages, supported: supported)
        if !languages.isEmpty { request.recognitionLanguages = languages }
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}
