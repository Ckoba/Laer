import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import LaerCore

@Suite(.serialized) struct DocumentOCRTests {
    @Test func skipsEmbeddedTextAndResumesAfterTheLastScannedPage() throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("reading.pdf")
        try writePDF(file, imagePages: [false, true, true, true])

        let first = try DocumentOCR.readPDF(from: file, startPage: 0) { raster in
            #expect(raster.width <= 1_536 && raster.height <= 1_536)
            return "Field observations"
        }
        #expect(first.pages.compactMap(\.index) == [1, 2])
        #expect(first.nextPage == 3)
        let second = try DocumentOCR.readPDF(from: file, startPage: try #require(first.nextPage)) { _ in
            "Field observations"
        }
        #expect(second.pages.compactMap(\.index) == [3])
        #expect(second.nextPage == nil)
        #expect(DocumentOCR.needsRecognition("Page 2"))
    }

    /// Text is recognized in the languages set on the Mac, in their order, whatever region they carry.
    @Test(arguments: [
        (["de-AT", "da-DK"], ["de-DE", "da-DK"]),
        (["en-GB", "en-US"], ["en-US"]),
        (["zh-Hant-HK", "zh-Hans-CN"], ["zh-Hant", "zh-Hans"]),
        (["is-IS", "fr"], ["fr-FR"]),
        (["is-IS"], []),
    ])
    func recognitionFollowsTheMacsLanguages(preferred: [String], expected: [String]) {
        let supported = ["en-US", "fr-FR", "de-DE", "zh-Hans", "zh-Hant", "da-DK"]
        #expect(DocumentOCR.recognitionLanguages(preferred: preferred, supported: supported) == expected)
    }

    /// A page smaller than the raster is drawn up to its full size, whichever way it is turned.
    @Test(arguments: [0, 90, 180, 270])
    func aSmallPageFillsTheRaster(rotation: Int) throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("scan.pdf")
        // The page shows a crop of a larger sheet. The crop is black but for a white top left quarter.
        var sheet = CGRect(x: 0, y: 0, width: 700, height: 900)
        let crop = CGRect(x: 50, y: 30, width: 595, height: 842)
        let pdf = try #require(CGContext(file as CFURL, mediaBox: &sheet, nil))
        pdf.beginPDFPage(nil)
        pdf.setFillColor(gray: 0, alpha: 1)
        pdf.fill(crop)
        pdf.setFillColor(gray: 1, alpha: 1)
        pdf.fill(CGRect(x: crop.minX, y: crop.midY, width: crop.width / 2, height: crop.height / 2))
        pdf.endPDFPage()
        pdf.closePDF()
        let document = try #require(PDFDocument(url: file))
        let page = try #require(document.page(at: 0))
        page.setBounds(crop, for: .cropBox)
        page.rotation = rotation
        try #require(document.write(to: file))

        var raster: CGImage?
        _ = try DocumentOCR.readPDF(from: file, startPage: 0) { image in
            raster = image
            return ""
        }
        let image = try #require(raster)
        #expect(max(image.width, image.height) == 1_536)
        #expect((image.width > image.height) == (rotation % 180 == 90))
        let context = try #require(CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        // Just inside each corner, clockwise from the top left. Rows run from the top.
        let (left, right, top, bottom) = (8, image.width - 9, 8, image.height - 9)
        let corners = [(left, top), (right, top), (right, bottom), (left, bottom)].map { pixels[$0.1 * image.width + $0.0] > 128 }
        #expect(corners == (0..<4).map { $0 == rotation / 90 })
    }

    @Test(arguments: ["png", "jpg"])
    func recognizesSavedImageWithoutAPageNumber(_ fileExtension: String) throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("scan.\(fileExtension)")
        let type = fileExtension == "png" ? UTType.png : UTType.jpeg
        let output = try #require(CGImageDestinationCreateWithURL(file as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, try makeBitmap(box: CGRect(x: 0, y: 0, width: 800, height: 600)), nil)
        try #require(CGImageDestinationFinalize(output))

        var rasters = 0
        let batch = try DocumentOCR.read(from: file, startPage: 0) { raster in
            rasters += 1
            #expect(raster.width <= 1_536 && raster.height <= 1_536)
            return "  Field observations\n"
        }
        let result = try #require(batch.pages.first)
        #expect(rasters == 1)
        #expect(result.index == nil)
        #expect(result.text == "Field observations")
        #expect(batch.nextPage == nil)
    }

    @Test func cancellationStopsBeforeRendering() async throws {
        let worker = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try DocumentOCR.readPDF(from: URL(fileURLWithPath: "/unused.pdf"), startPage: 0)
        }
        await #expect(throws: CancellationError.self) { try await worker.value }
    }

    @Test func cancellationDuringRecognitionDiscardsTheUncommittedBatch() async throws {
        let root = try makeTemporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("scan.pdf")
        try writePDF(file, imagePages: [true, true])
        let worker = Task.detached {
            try DocumentOCR.readPDF(from: file, startPage: 0) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return "Partial OCR"
            }
        }
        await #expect(throws: CancellationError.self) { try await worker.value }
    }

    private func writePDF(_ url: URL, imagePages: [Bool]) throws {
        var box = CGRect(x: 0, y: 0, width: 800, height: 600)
        let consumer = try #require(CGDataConsumer(url: url as CFURL))
        let pdf = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        let image = try makeBitmap(box: box)
        for rendered in imagePages {
            pdf.beginPDFPage(nil)
            if rendered { pdf.draw(image, in: box) }
            else { draw(in: pdf, box: box) }
            pdf.endPDFPage()
        }
        pdf.closePDF()
    }

    private func makeBitmap(box: CGRect) throws -> CGImage {
        let bitmap = try #require(CGContext(data: nil, width: 1_600, height: 1_200, bitsPerComponent: 8,
                                           bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                           bitmapInfo: CGImageAlphaInfo.none.rawValue))
        bitmap.scaleBy(x: 2, y: 2)
        draw(in: bitmap, box: box)
        return try #require(bitmap.makeImage())
    }

    private func draw(in context: CGContext, box: CGRect) {
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(box)
        let font = CTFontCreateWithName("Helvetica" as CFString, 50, nil)
        let text = NSAttributedString(string: "Summer field observations today", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
        ])
        context.textPosition = CGPoint(x: 55, y: 360)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
    }
}
