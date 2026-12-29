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

    /// A4 pages that each draw the same scanned sheet, `/Im`, with the given operators. `extra` goes into every page.
    /// A drawing can show the `forms` as `/Fm0`, `/Fm1` and so on, and they can show each other.
    static func pages(_ drawings: [String], extra: String = "", forms: [String] = [], firstLine: String? = nil) throws -> Data {
        let page = CGSize(width: 595, height: 842)
        let width = Int(page.width * 2.5), height = Int(page.height * 2.5)
        let scan = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        scan.scaleBy(x: 2.5, y: 2.5)
        scan.setFillColor(gray: 0.95, alpha: 1)
        scan.fill(CGRect(origin: .zero, size: page))
        for line in 0..<30 {
            let words = "Line \(line + 1): tide gauges record the level of the water every minute."
            let text = NSAttributedString(string: line == 0 ? firstLine ?? words : words,
                                          attributes: [.font: NSFont(name: "Times New Roman", size: 14) ?? .systemFont(ofSize: 14)])
            scan.textPosition = CGPoint(x: 60, y: page.height - 60 - 24 * CGFloat(line))
            CTLineDraw(CTLineCreateWithAttributedString(text), scan)
        }
        let picture = try #require(scan.makeImage())
        let jpeg = try #require(NSBitmapImageRep(cgImage: picture)
            .representation(using: .jpeg, properties: [.compressionFactor: 0.8]))

        var file = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        func object(_ dictionary: String, stream: Data? = nil) {
            offsets.append(file.count)
            file += Data("\(offsets.count) 0 obj\n<<\(dictionary)\(stream.map { "/Length \($0.count)" } ?? "")>>\n".utf8)
            if let stream { file += Data("stream\n".utf8) + stream + Data("\nendstream\n".utf8) }
            file += Data("endobj\n".utf8)
        }
        object("/Type/Catalog/Pages 2 0 R")
        object("/Type/Pages/Count \(drawings.count)/Kids[\(drawings.indices.map { "\(5 + 2 * $0) 0 R" }.joined(separator: " "))]")
        object("/Type/XObject/Subtype/Image/Width \(width)/Height \(height)/ColorSpace/DeviceGray/BitsPerComponent 8/Filter/DCTDecode",
               stream: jpeg)
        object("/Type/Font/Subtype/Type1/BaseFont/Helvetica")
        let names = forms.indices.map { "/Fm\($0) \(5 + 2 * drawings.count + $0) 0 R" }.joined()
        let resources = "/Resources<</XObject<</Im 3 0 R\(names)>>/Font<</F 4 0 R>>>>"
        for (index, drawing) in drawings.enumerated() {
            object("/Type/Page/Parent 2 0 R/MediaBox[0 0 595 842]\(extra)\(resources)"
                + "/Contents \(6 + 2 * index) 0 R")
            object("", stream: Data(drawing.utf8))
        }
        for form in forms { object("/Type/XObject/Subtype/Form/BBox[-9999 -9999 9999 9999]\(resources)", stream: Data(form.utf8)) }
        let table = file.count
        file += Data("xref\n0 \(offsets.count + 1)\n0000000000 65535 f \n".utf8)
        for offset in offsets { file += Data(String(format: "%010d 00000 n \n", offset).utf8) }
        file += Data("trailer\n<</Size \(offsets.count + 1)/Root 1 0 R>>\nstartxref\n\(table)\n%%EOF".utf8)
        return file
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
