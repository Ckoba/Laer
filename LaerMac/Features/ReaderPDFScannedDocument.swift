import CoreGraphics
import Foundation

/// Whether a PDF is a scanned document, decided once from a few of its pages (as the light reader's
/// fallback renderer does), so every page of a scanned book is treated as a scan: a dense page,
/// such as a full-page table, never turns into a photo and stays light among dark pages.
enum ReaderPDFScannedDocument {
    /// A raster covering this much of a page makes it a scanned page, when it is mostly paper.
    static let pageCover: CGFloat = 0.7
    private static let paperShare = 0.45

    static func decide(_ document: CGPDFDocument) -> Bool {
        let count = document.numberOfPages
        guard count >= 2 else { return false }
        let samples = min(5, count)
        let numbers = samples == count ? Array(1...count) : (0..<samples).map { 1 + $0 * (count - 1) / (samples - 1) }
        let scanned = numbers.filter { document.page(at: $0).map(isScanned) ?? false }.count
        return scanned * 2 >= samples && scanned >= 2
    }

    /// One raster covers most of the page, and most of that raster is one light tone: paper.
    static func isScanned(_ page: CGPDFPage) -> Bool {
        let crop = page.getBoxRect(.cropBox)
        guard crop.width > 0, crop.height > 0 else { return false }
        let covering = ReaderPDFRasterImage.on(page)
            .map { $0.path.boundingBox.intersection(crop) }
            .filter { !$0.isNull && $0.width * $0.height >= pageCover * crop.width * crop.height }
        guard let rect = covering.max(by: { $0.width * $0.height < $1.width * $1.height }) else { return false }
        // Half a pixel per point is enough to tell paper from a picture.
        let scale: CGFloat = 0.5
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
    private let lock = NSLock()
    private var decided: Bool?

    init(document: CGPDFDocument?) {
        self.document = document
    }

    var isScanned: Bool {
        lock.lock()
        defer { lock.unlock() }
        if let decided { return decided }
        let scanned = document.map(ReaderPDFScannedDocument.decide) ?? false
        decided = scanned
        return scanned
    }

    /// Decides ahead of the first dark page, which would otherwise wait for it.
    func prepare(whileActive active: @escaping @Sendable () -> Bool = { true }) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self, active() else { return }
            _ = self.isScanned
        }
    }
}
