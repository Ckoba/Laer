import CoreGraphics
import Foundation

/// Whether a PDF is a scanned document, decided once from a few of its pages (as the light reader's
/// fallback renderer does), so every page of a scanned book is treated as a scan: a dense page,
/// such as a full-page table, never turns into a photo and stays light among dark pages.
enum ReaderPDFScannedDocument {
    /// A raster covering this much of a page makes it a scanned page, when it is mostly paper.
    static let pageCover: CGFloat = 0.7
    private static let paperShare = 0.45

    /// Returns nil when cancelled before sampling all representative pages so callers do not cache
    /// a partial result.
    static func decide(_ document: CGPDFDocument, isCancelled: () -> Bool) -> Bool? {
        let count = document.numberOfPages
        guard count >= 2 else { return false }
        let samples = min(5, count)
        let numbers = samples == count ? Array(1...count) : (0..<samples).map { 1 + $0 * (count - 1) / (samples - 1) }
        var scanned = 0
        for number in numbers {
            if isCancelled() { return nil }
            if document.page(at: number).map(isScanned) ?? false { scanned += 1 }
        }
        return scanned * 2 >= samples && scanned >= 2
    }

    /// Half a pixel per point is enough to tell paper from a picture. A PDF's page can be a poster of 14,400 points or
    /// any size it says, so the picture never gets longer than 1,024 pixels.
    static func sampleScale(for size: CGSize) -> CGFloat { min(0.5, 1024 / max(size.width, size.height, 1)) }

    /// One raster covers most of the page, and most of that raster is one light tone: paper.
    static func isScanned(_ page: CGPDFPage) -> Bool {
        let crop = page.getBoxRect(.cropBox)
        guard crop.width > 0, crop.height > 0 else { return false }
        let covering = ReaderPDFRasterImage.on(page)
            .map { $0.path.boundingBox.intersection(crop) }
            .filter { !$0.isNull && $0.width * $0.height >= pageCover * crop.width * crop.height }
        guard let rect = covering.max(by: { $0.width * $0.height < $1.width * $1.height }) else { return false }
        let scale = sampleScale(for: rect.size)
        let width = max(1, Int(rect.width * scale)), height = max(1, Int(rect.height * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { return false }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -rect.minX, y: -rect.minY)
        context.drawPDFPage(page)
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var tones = [Int](repeating: 0, count: 64)
        for i in 0..<(width * height) where pixels[i] >= 153 { tones[Int(pixels[i]) / 4] += 1 }
        let paper = tones.indices.map { tones[max(0, $0 - 1)...min(63, $0 + 1)].reduce(0, +) }.max() ?? 0
        return Double(paper) >= paperShare * Double(width * height)
    }
}

/// A document's scan decision, made once on first use, off the main thread.
final class ReaderPDFScanDecision: @unchecked Sendable {
    private let document: CGPDFDocument?
    private let isCancelledCheck: @Sendable () -> Bool
    private let lock = NSLock()
    private var decided: Bool?

    init(document: CGPDFDocument?, isCancelled: @escaping @Sendable () -> Bool = { false }) {
        self.document = document
        self.isCancelledCheck = isCancelled
    }

    var hasDecided: Bool {
        lock.lock()
        defer { lock.unlock() }
        return decided != nil
    }

    /// Computes or returns the cached scan decision, or nil if cancelled before completing so a
    /// re-attached document can still decide accurately later.
    func resolve(isCancelled: () -> Bool = { false }) -> Bool? {
        if isCancelledCheck() || isCancelled() { return nil }
        lock.lock()
        defer { lock.unlock() }
        if let decided { return decided }
        if isCancelledCheck() || isCancelled() { return nil }
        guard let document else {
            decided = false
            return false
        }
        guard let scanned = ReaderPDFScannedDocument.decide(document, isCancelled: { self.isCancelledCheck() || isCancelled() }) else {
            return nil
        }
        decided = scanned
        return scanned
    }

    /// Decides ahead of the first dark page, which would otherwise wait for it.
    func prepare(whileActive active: @escaping @Sendable () -> Bool = { true }) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self, active() else { return }
            _ = self.resolve(isCancelled: { !active() })
        }
    }
}
