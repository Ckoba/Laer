import AppKit
import PDFKit
import Testing
@testable import Laer

/// A scanned page is one picture with its text on top. PDFKit shows the pointing hand over any picture.
@MainActor struct ReaderPointerTests {
    private static let page = CGRect(x: 0, y: 0, width: 400, height: 400)

    /// A page covered by a picture, with one line of text and one link on it.
    private func scan() throws -> PDFDocument {
        let data = NSMutableData()
        var box = Self.page
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        let bitmap = try #require(CGContext(
            data: nil, width: 400, height: 400, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        bitmap.setFillColor(CGColor(red: 0.95, green: 0.94, blue: 0.9, alpha: 1))
        bitmap.fill(box)
        context.beginPDFPage(nil)
        context.draw(try #require(bitmap.makeImage()), in: box)
        let line = NSAttributedString(string: "Rivers carry sand to the sea", attributes: [.font: NSFont.systemFont(ofSize: 24)])
        context.textPosition = CGPoint(x: 20, y: 300)
        CTLineDraw(CTLineCreateWithAttributedString(line), context)
        context.endPDFPage()
        context.closePDF()
        let document = try #require(PDFDocument(data: data as Data))
        let link = PDFAnnotation(bounds: CGRect(x: 20, y: 40, width: 100, height: 30), forType: .link, withProperties: nil)
        link.url = URL(string: "https://example.itslearning.com")
        document.page(at: 0)?.addAnnotation(link)
        return document
    }

    @Test func aScannedPageShowsTheTextPointerOnlyOverText() throws {
        let view = LaerPDFView(frame: Self.page)
        let window = NSWindow(contentRect: Self.page, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = view
        defer { window.contentView = nil }
        view.document = try scan()
        view.layoutSubtreeIfNeeded()
        let page = try #require(view.document?.page(at: 0))

        func pointer(at point: CGPoint) throws -> NSCursor {
            NSCursor.crosshair.set()
            let place = view.convert(view.convert(point, from: page), to: nil)
            let event = try #require(NSEvent.mouseEvent(
                with: .mouseMoved, location: place, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
            ))
            view.mouseMoved(with: event)
            return NSCursor.current
        }

        // PDFKit reads a page's text when it is first asked for, and knows no text area before that.
        #expect(page.string?.isEmpty == false)
        #expect(try pointer(at: CGPoint(x: 60, y: 306)) == .iBeam, "over text")
        #expect(try pointer(at: CGPoint(x: 200, y: 180)) == .arrow, "over nothing that can be selected")
        #expect(try pointer(at: CGPoint(x: 60, y: 55)) == .pointingHand, "over a link")
    }
}
