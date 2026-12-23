import AppKit
import PDFKit
import Testing
@testable import Laer

/// Two-page book spreads scanned as one grey picture a page, and how even their ink is. The words are invented.
@MainActor
enum ReaderScanFixture {
    static let size = CGSize(width: 842, height: 595)
    static let columns: [CGFloat] = [48, 460]
    static let lines = 0..<44
    static func baseline(_ line: Int) -> CGFloat { 550 - 11.5 * CGFloat(line) }

    /// Soft, slightly uneven print on grainy grey paper, as a flatbed scan of a book is.
    static func spreads(pages: Int, fontSize: CGFloat = 9.5) throws -> Data {
        let output = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        let consumer = try #require(CGDataConsumer(data: output))
        let pdf = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        // A few different sheets, repeated, keep a long book quick to make.
        let sheets = try (1...min(pages, 6)).map { try sheet($0, fontSize) }
        for number in 0..<pages {
            pdf.beginPDFPage(nil)
            pdf.draw(sheets[number % sheets.count], in: box)
            pdf.endPDFPage()
        }
        pdf.closePDF()
        return output as Data
    }

    private static func sheet(_ number: Int, _ fontSize: CGFloat) throws -> CGImage {
        let scale: CGFloat = 2.5
        let width = Int(size.width * scale), height = Int(size.height * scale)
        let scan = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        scan.scaleBy(x: scale, y: scale)
        scan.setFillColor(gray: 0.92, alpha: 1)
        scan.fill(CGRect(origin: .zero, size: size))
        for column in columns {
            for line in lines {
                let text = NSAttributedString(string: "Spread \(number), line \(line + 1): tide gauges record the level of the water every minute.",
                                              attributes: [.font: NSFont(name: "Times New Roman", size: fontSize) ?? .systemFont(ofSize: fontSize),
                                                           .foregroundColor: NSColor(white: 0.14, alpha: 1)])
                scan.textPosition = CGPoint(x: column, y: baseline(line))
                CTLineDraw(CTLineCreateWithAttributedString(text), scan)
            }
        }
        // The scanner's softness (a 3x3 blur) and grain.
        let pixels = try #require(scan.data).assumingMemoryBound(to: UInt8.self)
        let sharp = [UInt8](UnsafeBufferPointer(start: pixels, count: width * height))
        var seed = UInt32(number) &* 7919
        sharp.withUnsafeBufferPointer { sharp in
            var y = 1
            while y < height - 1 {
                var x = 1
                while x < width - 1 {
                    let i = y * width + x
                    var sum = 4 * Int(sharp[i]) + 2 * (Int(sharp[i - 1]) + Int(sharp[i + 1]) + Int(sharp[i - width]) + Int(sharp[i + width]))
                    sum += Int(sharp[i - width - 1]) + Int(sharp[i - width + 1]) + Int(sharp[i + width - 1]) + Int(sharp[i + width + 1])
                    seed = seed &* 1_664_525 &+ 1_013_904_223
                    pixels[i] = UInt8(min(255, max(0, sum / 16 + Int(seed >> 24) % 13 - 6)))
                    x += 1
                }
                y += 1
            }
        }
        // Kept as JPEG in the file, as scanners do.
        let image = try #require(scan.makeImage())
        let jpeg = try #require(NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.8]))
        let source = try #require(CGDataProvider(data: jpeg as CFData))
        return try #require(CGImage(jpegDataProviderSource: source, decode: nil, shouldInterpolate: true, intent: .defaultIntent))
    }

    /// The page as a reader tile draws it, `scale` pixels to a point.
    static func render(_ page: LaerPDFPage, dark: Bool, scale: CGFloat) throws -> CGImage {
        (page.document as? LaerPDFDocument)?.pageStyle.isDark = dark
        if dark { _ = page.pageMap(for: .cropBox, renderer: try #require(ReaderPDFDarkRenderer.shared), wait: true) }
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8,
            bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: context)
        return try #require(context.makeImage())
    }

    /// How much ink (distance from the paper, 0-255) each word-sized piece of every line holds, line by line.
    static func inkByWord(_ image: CGImage, fontSize: CGFloat = 9.5) -> [[Double]] {
        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let data = bitmap.bitmapData else { return [] }
        let samples = bitmap.samplesPerPixel, scale = CGFloat(image.width) / size.width, type = fontSize / 9.5
        func tone(_ x: Int, _ y: Int) -> Double { Double(data[y * bitmap.bytesPerRow + x * samples + 1]) }
        var paper = 0.0, count = 0.0
        for y in Int(100 * scale)..<Int(400 * scale) { for x in Int(12 * scale)..<Int(36 * scale) { paper += tone(x, y); count += 1 } }
        paper /= count
        return columns.flatMap { column in
            lines.map { line in
                // Past "Spread 1, line 12:", which differs from line to line.
                (0..<12).map { word in
                    let left = Int((column + (85 + 17 * CGFloat(word)) * type) * scale), right = Int((column + (85 + 17 * CGFloat(word + 1)) * type) * scale)
                    let top = Int((size.height - baseline(line) - 7 * type) * scale), bottom = Int((size.height - baseline(line) + 2.5 * type) * scale)
                    var sum = 0.0, n = 0.0
                    for y in top..<bottom { for x in left..<right { sum += abs(tone(x, y) - paper); n += 1 } }
                    return sum / max(n, 1)
                }
            }
        }
    }

    static func mean(_ ink: [[Double]]) -> Double { ink.joined().reduce(0, +) / Double(max(ink.joined().count, 1)) }

    private static func deviation(_ values: [Double]) -> Double {
        let mean = values.reduce(0, +) / Double(max(values.count, 1))
        return mean > 0 ? (values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(values.count)).squareRoot() / mean : 0
    }

    /// How far the pieces of a line differ from the line's own mean, as a share of it.
    static func spread(_ ink: [[Double]]) -> Double { ink.map(deviation).reduce(0, +) / Double(max(ink.count, 1)) }

    /// How far a dark page's ink departs from an even share of the light page's: 0 when every piece of text turned dark alike.
    static func unevenness(dark: [[Double]], light: [[Double]]) -> Double {
        spread(zip(dark, light).map { zip($0, $1).map { $1 > 0 ? $0 / $1 : 0 } })
    }
}
