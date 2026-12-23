import PDFKit
import Testing
@testable import Laer

/// A scanned book in dark mode, zoomed out until its strokes are thinner than a pixel.
@MainActor
struct ReaderInkEvennessTests {
    /// The dark page once lost thin ink a piece of a word at a time, so a line of even grey text turned blotchy.
    /// `screen` is how many pixels a point takes at 100%.
    @Test(arguments: [(0.5, 9.5, 1), (0.75, 9.5, 1), (1.05, 7, 2)] as [(CGFloat, CGFloat, CGFloat)])
    func smallDarkTextIsAsEvenAsLightText(scale: CGFloat, fontSize: CGFloat, screen: CGFloat) throws {
        let document = try #require(LaerPDFDocument(data: ReaderScanFixture.spreads(pages: 2, fontSize: fontSize)))
        document.pageStyle.pixelsPerPoint = screen
        let page = try #require(document.page(at: 0) as? LaerPDFPage)
        func ink(dark: Bool, at scale: CGFloat) throws -> [[Double]] {
            ReaderScanFixture.inkByWord(try ReaderScanFixture.render(page, dark: dark, scale: scale), fontSize: fontSize)
        }
        let light = try ink(dark: false, at: scale), dark = try ink(dark: true, at: scale)
        #expect(ReaderScanFixture.spread(dark) < ReaderScanFixture.spread(light) * 1.15)
        // Word for word, the ink turns dark as evenly as it does up close.
        let closeUp = ReaderScanFixture.unevenness(dark: try ink(dark: true, at: 2.5), light: try ink(dark: false, at: 2.5))
        #expect(ReaderScanFixture.unevenness(dark: dark, light: light) < closeUp * 1.1)
    }

    /// From 100% up the page keeps the look it has: each tile is drawn at its own size.
    @Test func textIsDrawnEnlargedOnlyBelowFullSize() {
        let page = ReaderScanFixture.size
        func enlargement(_ scale: CGFloat, screen: CGFloat, of size: CGSize = page) -> Int {
            ReaderPDFDarkRenderer.enlargement(of: size, ctm: CGAffineTransform(scaleX: scale, y: scale), fullSize: screen)
        }
        #expect([1, 1.5, 3].map { enlargement($0, screen: 1) } == [1, 1, 1])
        #expect([2, 2.78, 6].map { enlargement($0, screen: 2) } == [1, 1, 1])
        #expect(enlargement(1, screen: 2) == 2)
        // A poster's tiles stay affordable however far out it is.
        let poster = CGSize(width: 4000, height: 3000)
        #expect(enlargement(0.5, screen: 2, of: poster) == 2)
    }
}
