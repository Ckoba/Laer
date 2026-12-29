import AppKit
import os
import PDFKit
import SwiftUI
import Testing
@testable import Laer

/// Dark pages are PDFKit's own rendering remapped per pixel. These specs render pages the way the
/// reader's tiles do (at 2x, through `PDFPage.draw`) and check the owner's rules: dark paper, light
/// legible text against its local background, hues kept, photos dimmed rather than inverted, scans
/// consistent, edges as sharp as light mode, and copies untouched.
@MainActor
final class ReaderPageAppearanceTests {
    /// Pages only hold their document weakly.
    private var documents: [PDFDocument] = []

    @Test(arguments: [ReaderPageAppearance.matchAppearance, .dark, .light], [ColorScheme.light, .dark])
    func pageAppearanceResolution(choice: ReaderPageAppearance, appAppearance: ColorScheme) {
        #expect(choice.usesDarkPages(in: appAppearance) == (choice == .dark || (choice == .matchAppearance && appAppearance == .dark)))
    }

    @Test func readingPageTurnsDarkWithLegibleTextKeptHuesAndADimmedPhoto() throws {
        let page = try fixturePage(.reading)
        let light = try render(page, dark: false)
        let dark = try render(page, dark: true)
        let paper = try color(in: dark, x: 420, y: 470)
        #expect((0.10...0.14).contains(paper.redComponent))
        #expect(abs(paper.redComponent - paper.blueComponent) < 0.01)

        // Body text: its lightest pixel against the paper beside it, Obsidian-like 11-13:1.
        let body = try lightest(in: dark, CGRect(x: 38, y: 440, width: 260, height: 14))
        #expect((9...15).contains(contrast(body, paper)))
        // The heading is bold and at least as bright as the body.
        let heading = try lightest(in: dark, CGRect(x: 38, y: 506, width: 260, height: 20))
        #expect(luminance(heading) >= luminance(body) - 0.01)

        // Coloured text keeps its hue and reads at 4.5:1 or better.
        let red = try strongest(in: dark, CGRect(x: 38, y: 342, width: 90, height: 12)) { $0.redComponent - $0.blueComponent }
        let blue = try strongest(in: dark, CGRect(x: 153, y: 342, width: 90, height: 12)) { $0.blueComponent - $0.redComponent }
        #expect(red.redComponent > red.greenComponent && red.redComponent > red.blueComponent)
        #expect(blue.blueComponent > blue.redComponent && blue.blueComponent > blue.greenComponent)
        #expect(contrast(red, paper) >= 4.5)
        #expect(contrast(blue, paper) >= 4.5)

        // A chart bar keeps its colour family; it is not inverted.
        let bar = try color(in: dark, x: 50, y: 230)
        #expect(bar.blueComponent > bar.redComponent && bar.blueComponent > 0.4)

        // The photo is the same picture, dimmed.
        for point in [(300, 300), (260, 210), (380, 260)] {
            let before = try color(in: light, x: point.0, y: point.1)
            let after = try color(in: dark, x: point.0, y: point.1)
            for (a, b) in [(before.redComponent, after.redComponent), (before.greenComponent, after.greenComponent),
                           (before.blueComponent, after.blueComponent)] {
                #expect(abs(a * 0.88 - b) < 0.03)
            }
        }
    }

    /// Every photo on a page is dimmed, however many there are.
    @Test func everyPhotoOfAFullGridIsDimmed() throws {
        let page = try fixturePage(.photoGrid)
        let light = try render(page, dark: false)
        let dark = try render(page, dark: true)
        for index in 0..<20 {
            for height in [15, 40, 65] {
                let x = 70 + 100 * (index % 4), y = 450 - 100 * (index / 4) + height
                let before = try color(in: light, x: x, y: y), after = try color(in: dark, x: x, y: y)
                #expect(abs(before.redComponent * 0.88 - after.redComponent) < 0.03
                    && abs(before.blueComponent * 0.88 - after.blueComponent) < 0.03, "photo \(index + 1) at \(height)")
            }
        }
    }

    @Test func highlightedTextReadsOnADarkTintOfItsHighlight() throws {
        let dark = try render(try fixturePage(.reading), dark: true)
        let band = try color(in: dark, x: 330, y: 427)
        // Still yellow (red and green above blue), but dark.
        #expect(band.redComponent > band.blueComponent + 0.05 && band.greenComponent > band.blueComponent + 0.05)
        #expect(luminance(band) < 0.06)
        let text = try lightest(in: dark, CGRect(x: 38, y: 421, width: 260, height: 14))
        #expect(contrast(text, band) >= 7)
    }

    @Test func scansGoDarkAlikeWhateverTheirPaperTint() throws {
        let grey = try render(try fixturePage(.scan), dark: true)
        let beige = try render(try fixturePage(.beigeScan), dark: true)
        let greyPaper = try color(in: grey, x: 380, y: 40)
        let beigePaper = try color(in: beige, x: 380, y: 40)
        #expect(greyPaper.redComponent < 0.16)
        expectSameColor(greyPaper, beigePaper, within: 0.02)
        for (bitmap, paper) in [(grey, greyPaper), (beige, beigePaper)] {
            let ink = try color(in: bitmap, x: 50, y: 47)
            #expect(contrast(ink, paper) >= 7)
            // The grain is paper: no speck lights up in the blank margin beside the log.
            let speck = try lightest(in: bitmap, CGRect(x: 345, y: 100, width: 80, height: 300))
            #expect(contrast(speck, paper) < 1.25)
        }
    }

    /// A scanned book is decided as a whole, so a page whose paper shades into every tone (which
    /// alone reads as a photo) goes dark with the rest instead of staying a light page among dark ones.
    @Test func aShadedPageOfAScannedBookGoesDarkWithTheRest() throws {
        let document = try #require(LaerPDFDocument(data: readerPageAppearanceFixture(pages: [.scan, .shadedScan, .scan])))
        documents.append(document)
        let page = try render(try #require(document.page(at: 1)), dark: true)
        let paper = try color(in: page, x: 420, y: 40)
        for x in [30, 200, 340] {
            expectSameColor(try color(in: page, x: x, y: 40), paper, within: 0.03)
        }
        #expect(luminance(paper) < 0.03)
        #expect(contrast(try lightest(in: page, CGRect(x: 38, y: 418, width: 280, height: 12)), paper) >= 7)
    }

    @Test func darkSlidesKeepTheirColoursAndPaleSlidesBecomeDarkTints() throws {
        let darkSlide = try fixturePage(.darkSlide)
        expectSameColor(try color(in: render(darkSlide, dark: true), x: 24, y: 24),
                        try color(in: render(darkSlide, dark: false), x: 24, y: 24), within: 0.02)

        let pale = try render(try fixturePage(.colourSlide), dark: true)
        let tint = try color(in: pale, x: 24, y: 24)
        #expect(tint.greenComponent > tint.redComponent)
        #expect(luminance(tint) < 0.08)
        let title = try lightest(in: pale, CGRect(x: 40, y: 244, width: 180, height: 26))
        #expect(contrast(title, tint) >= 7)
    }

    /// The hole in a big "o" shows the page, and the title's letters share one readable colour, whatever the slide's
    /// colour and however light the title's. "C" and "&" have open bays and "." is small.
    @Test(arguments: [NSColor.white, NSColor(srgbRed: 0.98, green: 0.93, blue: 0.82, alpha: 1), NSColor(srgbRed: 0.05, green: 0.1, blue: 0.3, alpha: 1)],
          [NSColor(srgbRed: 0.9, green: 0.2, blue: 0.13, alpha: 1), NSColor(srgbRed: 0.95, green: 0.55, blue: 0.1, alpha: 1)])
    func bigColouredTitlesKeepOneColourAndShowThePageInTheirHoles(slide: NSColor, ink: NSColor) throws {
        for (title, face) in [("Pond & Bed Co.", "Helvetica-Bold"), ("Pebble Cod.", "TimesNewRomanPS-BoldMT"), ("A. Dodge", "Arial-Black")] {
            let page = try drawnPage { context, bounds in
                context.setFillColor(slide.cgColor)
                context.fill(bounds)
                Self.text(title, 30, 160, size: 62, face: face, colour: ink, in: context)
            }
            let light = try render(page, dark: false), dark = try render(page, dark: true)
            let lightPage = try color(in: light, x: 5, y: 5), darkPage = try color(in: dark, x: 5, y: 5)
            var litHoles = 0, inks: [NSColor] = []
            for y in stride(from: 130 * 2, to: 230 * 2, by: 2) {
                for x in stride(from: 20 * 2, to: 540 * 2, by: 2) {
                    let before = try color(in: light, x: x, y: y, scale: 1), after = try color(in: dark, x: x, y: y, scale: 1)
                    if distance(before, lightPage) < 0.02, distance(after, darkPage) > 0.1 { litHoles += 1 }
                    if distance(before, ink) < 0.02 { inks.append(after) }
                }
            }
            #expect(litHoles == 0, "\(title): lit pixels in the holes")
            let shade = try #require(inks.first)
            #expect(inks.count > 500 && inks.allSatisfy { distance($0, shade) < 0.06 }, "\(title): one colour")
            // A dark slide keeps its own colours; on dark paper the title must read.
            if luminance(slide) < 0.1 {
                #expect(distance(shade, ink) < 0.02, "\(title): the slide's own colour")
            } else {
                #expect(contrast(shade, darkPage) >= 4.5, "\(title): readable")
            }
        }
    }

    /// Beside a big title in their own colour, a badge, buttons and chart bars are still shapes that hold text.
    @Test func shapesThatHoldTextAreNotTakenForTheTitleBesideThem() throws {
        let red = NSColor(srgbRed: 0.9, green: 0.2, blue: 0.13, alpha: 1)
        func shapes(_ context: CGContext) {
            context.setFillColor(red.cgColor)
            context.fillEllipse(in: CGRect(x: 20, y: 230, width: 60, height: 60))
            Self.text("8", 38, 245, size: 40, face: "Helvetica-Bold", colour: .white, in: context)
            for (x, width, word) in [(20.0, 60.0, "In"), (90, 74, "On"), (174, 95, "Later")] {
                context.setFillColor(red.cgColor)
                context.addPath(CGPath(roundedRect: CGRect(x: x, y: 150, width: width, height: 44), cornerWidth: 8, cornerHeight: 8, transform: nil))
                context.fillPath()
                Self.text(word, x + 20, 165, size: 20, face: "Helvetica-Bold", colour: .white, in: context)
            }
            for (index, height) in [40.0, 90, 60, 75].enumerated() {
                context.setFillColor(red.cgColor)
                context.fill(CGRect(x: 20 + 34 * Double(index), y: 30, width: 26, height: height))
                Self.text("\(index + 1)", 28 + 34 * Double(index), 36, size: 16, face: "Helvetica-Bold", colour: .white, in: context)
            }
        }
        let alone = try render(try drawnPage { context, _ in shapes(context) }, dark: true)
        let titled = try render(try drawnPage { context, _ in
            shapes(context)
            Self.text("Pond Bed", 95, 240, size: 60, face: "Helvetica-Bold", colour: red, in: context)
        }, dark: true)
        for (x, y) in [(26, 260), (30, 156), (100, 156), (184, 156), (24, 60), (58, 100), (92, 80), (126, 95)] {
            expectSameColor(try color(in: titled, x: x, y: y), try color(in: alone, x: x, y: y), within: 0.01)
        }
        let button = try color(in: titled, x: 30, y: 156)
        #expect(contrast(try lightest(in: titled, CGRect(x: 40, y: 163, width: 50, height: 18)), button) >= 4.5)
    }

    /// In a small table the words of a grey heading row touch the rule under it. The row still holds text, so it goes dark
    /// with its words readable, and the rows below stay clean. Without words the same bar is a figure and stays light.
    @Test func aGreyHeadingRowWhoseWordsTouchTheRuleBelowGoesDark() throws {
        func page(words: Bool) throws -> NSBitmapImageRep {
            try render(try drawnPage { context, _ in
                context.setFillColor(CGColor(gray: 0.85, alpha: 1))
                context.fill(CGRect(x: 40, y: 200, width: 200, height: 16))
                context.setFillColor(.black)
                context.fill([CGRect(x: 40, y: 199, width: 200, height: 1), CGRect(x: 40, y: 216, width: 200, height: 1),
                              CGRect(x: 39, y: 120, width: 1, height: 97), CGRect(x: 240, y: 120, width: 1, height: 97)])
                guard words else { return }
                // Upright strokes like small bold letters, down to the rule.
                for index in 0..<12 { context.fill(CGRect(x: 60 + 5 * index, y: 200, width: 2, height: 7)) }
            }, dark: true)
        }
        let named = try page(words: true)
        let row = try color(in: named, x: 200, y: 210), paper = try color(in: named, x: 400, y: 60)
        #expect(luminance(row) < 0.06)
        #expect(contrast(try lightest(in: named, CGRect(x: 60, y: 202, width: 57, height: 4)), row) >= 4.5)
        expectSameColor(try color(in: named, x: 90, y: 190), paper, within: 0.02)
        #expect(luminance(try color(in: try page(words: false), x: 200, y: 210)) > 0.3)
    }

    /// A round badge beside a plain block in its colour is not a title: with no letter on the line, both keep the
    /// dark fill and the white lettering they have when they stand apart.
    @Test func aRoundBadgeAndABlockAloneDoNotMakeATitle() throws {
        let navy = NSColor(srgbRed: 0.05, green: 0.1, blue: 0.3, alpha: 1)
        func page(blockAt x: CGFloat) throws -> NSBitmapImageRep {
            try render(try drawnPage { context, _ in
                context.setFillColor(navy.cgColor)
                context.fillEllipse(in: CGRect(x: 40, y: 150, width: 60, height: 60))
                context.fill(CGRect(x: x, y: 150, width: 30, height: 60))
                context.setFillColor(.white)
                context.fill(CGRect(x: 67, y: 162, width: 6, height: 36))
            }, dark: true)
        }
        let beside = try page(blockAt: 110), apart = try page(blockAt: 400)
        expectSameColor(try color(in: beside, x: 50, y: 180), try color(in: apart, x: 50, y: 180), within: 0.01)
        expectSameColor(try color(in: beside, x: 70, y: 180), try color(in: apart, x: 70, y: 180), within: 0.01)
        expectSameColor(try color(in: beside, x: 114, y: 156), try color(in: apart, x: 404, y: 156), within: 0.01)
        #expect(contrast(try color(in: beside, x: 70, y: 180), try color(in: beside, x: 50, y: 180)) >= 4.5)
    }

    /// In a pattern of small rings each stands near the next, so the whole pattern is one line of shapes. The search for
    /// titles compares each ring with its neighbours once, and leaves a page with thousands of them alone.
    @Test(arguments: [(rows: 40, most: 720 * 200), (rows: 108, most: 0)])
    func aPatternOfAlikeShapesIsSearchedForTitlesOnce(rows: Int, most: Int) throws {
        let side = 900
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                             space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        for row in 0..<rows {
            for column in 0..<18 {
                // A hollow rounded rectangle on whole pixels, so that all of them are exactly alike.
                let ring = CGRect(x: 10 + 48 * column + 16 * (row % 3), y: 6 + 8 * row, width: 12, height: 20)
                context.setFillColor(CGColor(srgbRed: 0.05, green: 0.1, blue: 0.3, alpha: 1))
                context.fill([ring.insetBy(dx: 2, dy: 0), ring.insetBy(dx: 1, dy: 1), ring.insetBy(dx: 0, dy: 2)])
                context.setFillColor(.white)
                context.fill(ring.insetBy(dx: 4, dy: 4))
            }
        }
        let data = try #require(context.data)
        let analysis = try #require(ReaderPDFDarkAnalysis.analyzeIfActive(
            pixels: UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: side * side * 4),
            bytesPerRow: side * 4, width: side, height: side, scale: 1, origin: .zero, images: [], isCancelled: { false }))
        #expect(analysis.letteringComparisons <= most)
        #expect(most == 0 || analysis.letteringComparisons > 0, "the pattern reaches the search")
    }

    /// The antialiased edge of a shape or glyph is as wide in dark as in light: the same pixels are
    /// partly covered, only their colours change.
    @Test func edgesStayAsSharpAsTheLightPage() throws {
        let page = try fixturePage(.reading)
        let light = try render(page, dark: false)
        let dark = try render(page, dark: true)
        // The reference patch sits on a fractional position, so its edges are antialiased.
        func partial(_ bitmap: NSBitmapImageRep, from: Int, to: Int, row: Int = 183 * 2) throws -> Int {
            let values = try (from..<to).map { try color(in: bitmap, x: $0, y: row, scale: 1).redComponent }
            guard let low = values.min(), let high = values.max(), high - low > 0.3 else { return -1 }
            return values.filter { $0 > low + 0.05 * (high - low) && $0 < high - 0.05 * (high - low) }.count
        }
        let lightEdges = try partial(light, from: 70, to: 100)
        let darkEdges = try partial(dark, from: 70, to: 100)
        #expect(lightEdges > 0)
        #expect(abs(darkEdges - lightEdges) <= 1)

        // Across a line of body text, about as many pixels are part-covered in dark as in light.
        let lightText = try partial(light, from: 76, to: 560, row: 449 * 2)
        let darkText = try partial(dark, from: 76, to: 560, row: 449 * 2)
        #expect(lightText > 20)
        #expect(Double(darkText) <= Double(lightText) * 1.1 + 4)
    }

    /// A web page printed to PDF is one very tall page. Its text, from top to bottom, reads as well
    /// as on a short page, and its pale note boxes turn dark.
    @Test func tallWebPagesStayLegibleFromTopToBottom() throws {
        let page = try fixturePage(.webPage)
        let light = try render(page, dark: false)
        let dark = try render(page, dark: true)
        let paper = try color(in: dark, x: 590, y: 3000)
        #expect((0.10...0.14).contains(paper.redComponent))
        for y in [5960.0, 3200, 120] {
            let line = CGRect(x: 40, y: y, width: 300, height: 12)
            #expect((9...15).contains(contrast(try lightest(in: dark, line), paper)))
            let row = Int(y + 4) * 2
            func partial(_ bitmap: NSBitmapImageRep) throws -> Int {
                let values = try (80..<680).map { try color(in: bitmap, x: $0, y: row, scale: 1).redComponent }
                guard let low = values.min(), let high = values.max(), high - low > 0.3 else { return -1 }
                return values.filter { $0 > low + 0.05 * (high - low) && $0 < high - 0.05 * (high - low) }.count
            }
            let lightEdges = try partial(light)
            #expect(lightEdges > 20)
            #expect(Double(try partial(dark)) <= Double(lightEdges) * 1.1 + 4)
        }
        let note = try color(in: dark, x: 560, y: 1530)
        #expect(luminance(note) < 0.06)
        #expect(contrast(try lightest(in: dark, CGRect(x: 50, y: 1528, width: 260, height: 12)), note) >= 7)
    }

    @Test func freeTextAnnotationsTurnDarkWithThePage() throws {
        let original = try #require(PDFDocument(data: readerPageAppearanceFixture(pages: [.reading])))
        let note = PDFAnnotation(bounds: CGRect(x: 250, y: 470, width: 150, height: 24), forType: .freeText, withProperties: nil)
        note.contents = "Field note"
        note.color = .white
        note.fontColor = .black
        note.font = NSFont(name: "Helvetica", size: 14)
        try #require(original.page(at: 0)).addAnnotation(note)
        // Opened from the file, as the reader opens it.
        let saved = try #require(original.dataRepresentation())
        let document = try #require(LaerPDFDocument(data: saved))
        let page = try #require(document.page(at: 0))
        let annotation = try #require(page.annotations.first { $0 is LaerPDFAnnotation && $0.contents == "Field note" })
        document.pageStyle.isDark = true
        _ = try render(page, dark: true)

        // Drawn the way PDFKit's annotation layer draws it: on its own, at its bounds.
        let size = CGSize(width: 300, height: 48)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                             bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.scaleBy(x: 2, y: 2)
        context.translateBy(x: -250, y: -470)
        context.clip(to: annotation.bounds)
        annotation.draw(with: .cropBox, in: context)
        let bitmap = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
        let box = try color(in: bitmap, x: 290, y: 6, scale: 1)
        #expect(luminance(box) < 0.05)
        let text = try lightest(in: bitmap, CGRect(x: 4, y: 8, width: 140, height: 32), scale: 1)
        #expect(contrast(text, box) >= 7)
    }

    /// An annotation drawn on the main thread before its page's map is ready draws nothing, and is heard of again when the
    /// map is there, also when the first try to make it failed. Nothing else draws a page at rest again.
    @Test(arguments: [0, 1]) func anAnnotationLeftOutForWantOfAMapIsDrawnOnceThereIsOne(failedBuilds: Int) async throws {
        let original = try #require(PDFDocument(data: readerPageAppearanceFixture(pages: [.reading])))
        let note = PDFAnnotation(bounds: CGRect(x: 250, y: 470, width: 150, height: 24), forType: .freeText, withProperties: nil)
        note.contents = "Field note"
        note.color = .white
        try #require(original.page(at: 0)).addAnnotation(note)
        let saved = try #require(original.dataRepresentation())
        let document = try #require(LaerPDFDocument(data: saved))
        documents.append(document)
        let page = try #require(document.page(at: 0) as? LaerPDFPage)
        let annotation = try #require(page.annotations.first { $0 is LaerPDFAnnotation && $0.contents == "Field note" })
        document.pageStyle.isDark = true
        _ = try #require(ReaderPDFDarkRenderer.shared)
        page.failBuildsForTesting(failedBuilds)
        var news = 0
        let observer = NotificationCenter.default.addObserver(forName: LaerPDFPage.mapReady, object: page, queue: nil) { _ in
            MainActor.assumeIsolated { news += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        func drawOnMain() throws -> NSColor {
            let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try #require(CGContext(data: nil, width: 300, height: 48, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.scaleBy(x: 2, y: 2)
            context.translateBy(x: -250, y: -470)
            annotation.draw(with: .cropBox, in: context)
            let image = try #require(context.makeImage())
            return try #require(NSBitmapImageRep(cgImage: image).colorAt(x: 290, y: 40))
        }
        // No build starts before the annotation has drawn.
        ReaderPDFDarkRenderer.queue.suspend()
        let early = Result { try drawOnMain() }
        ReaderPDFDarkRenderer.queue.resume()
        #expect(try early.get().alphaComponent == 0)
        // Each barrier lets the builds queued so far end, and what they queue goes before the next.
        await Task.detached { for _ in 0..<4 { ReaderPDFDarkRenderer.queue.sync(flags: .barrier) {} } }.value
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        #expect(news == 1)
        let box = try drawOnMain()
        #expect(box.alphaComponent == 1 && luminance(box) < 0.05)
    }

    /// If a macOS update renames PDFKit's annotation layers, the reader cannot ask them to draw
    /// again: annotations then draw undarkened rather than staying empty.
    @Test(.timeLimit(.minutes(1))) func annotationsDrawUndarkenedWhenTheirLayersCannotBeFound() throws {
        let original = try #require(PDFDocument(data: readerPageAppearanceFixture(pages: [.reading])))
        let note = PDFAnnotation(bounds: CGRect(x: 250, y: 470, width: 150, height: 24), forType: .freeText, withProperties: nil)
        note.contents = "Field note"
        note.color = .white
        try #require(original.page(at: 0)).addAnnotation(note)
        let saved = try #require(original.dataRepresentation())
        let renderer = try #require(ReaderPDFDarkRenderer.shared)
        let name = LaerPDFView.annotationLayerName
        defer {
            LaerPDFView.annotationLayerName = name
            LaerPDFAnnotation.waitsForPageMap = true
        }
        LaerPDFView.annotationLayerName = "NoSuchLayer"

        func openNote() throws -> (LaerPDFPage, PDFAnnotation) {
            let document = try #require(LaerPDFDocument(data: saved))
            documents.append(document)
            document.pageStyle.isDark = true
            let page = try #require(document.page(at: 0) as? LaerPDFPage)
            return (page, try #require(page.annotations.first { $0 is LaerPDFAnnotation && $0.contents == "Field note" }))
        }
        func drawOnMainBeforeTheMap(_ annotation: PDFAnnotation) throws -> NSColor {
            ReaderPDFDarkRenderer.queue.suspend()
            defer { ReaderPDFDarkRenderer.queue.resume() }
            let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try #require(CGContext(data: nil, width: 300, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.scaleBy(x: 2, y: 2)
            context.translateBy(x: -250, y: -470)
            annotation.draw(with: .cropBox, in: context)
            let image = try #require(context.makeImage())
            let stored = try #require(NSBitmapImageRep(cgImage: image).colorAt(x: 290, y: 40))
            return NSColor(srgbRed: stored.redComponent, green: stored.greenComponent, blue: stored.blueComponent,
                           alpha: stored.alphaComponent)
        }

        let (page, annotation) = try openNote()
        let offscreen = LaerPDFView()
        offscreen.document = page.document
        #expect(try drawOnMainBeforeTheMap(annotation).alphaComponent == 0)
        _ = page.pageMap(for: .cropBox, renderer: renderer, wait: true)
        // An off-screen page has no annotation layer and must not disable waiting globally.
        offscreen.redrawAnnotations(afterMapOf: page)
        #expect(LaerPDFAnnotation.waitsForPageMap)

        let (visiblePage, visibleAnnotation) = try openNote()
        let frame = CGRect(x: 0, y: 0, width: 440, height: 560)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        let view = LaerPDFView(frame: frame)
        window.contentView = view
        view.document = visiblePage.document
        view.layoutDocumentView()
        view.go(to: visiblePage)
        window.layoutIfNeeded()
        #expect(view.visiblePages.contains(where: { $0 === visiblePage }))
        #expect(try drawOnMainBeforeTheMap(visibleAnnotation).alphaComponent == 0)
        _ = visiblePage.pageMap(for: .cropBox, renderer: renderer, wait: true)
        view.redrawAnnotations(afterMapOf: visiblePage)

        let (_, next) = try openNote()
        let box = try drawOnMainBeforeTheMap(next)
        #expect(box.alphaComponent == 1 && luminance(box) > 0.9)
    }

    /// The main thread never waits for a page map to draw a page, as focus mode's title fade does on
    /// every scroll: the page is dark paper until its map is ready, then draws in full.
    @Test(.timeLimit(.minutes(1))) func pagesDrawnOnTheMainThreadBeforeTheirMapAreDarkPaperUntilItIsReady() async throws {
        let page = try #require(try fixturePage(.reading) as? LaerPDFPage)
        let document = try #require(page.document as? LaerPDFDocument)
        document.pageStyle.isDark = true
        func drawOnMain() throws -> NSBitmapImageRep {
            let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try #require(CGContext(data: nil, width: 440, height: 560, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.clip(to: CGRect(x: 0, y: 0, width: 440, height: 560))
            page.draw(with: .cropBox, to: context)
            return NSBitmapImageRep(cgImage: try #require(context.makeImage()))
        }
        let id = ObjectIdentifier(page)
        var ready = NotificationCenter.default.notifications(named: LaerPDFPage.mapReady)
            .filter { ($0.object as AnyObject?).map(ObjectIdentifier.init) == id }.makeAsyncIterator()
        let early: NSBitmapImageRep = try {
            ReaderPDFDarkRenderer.queue.suspend()
            defer { ReaderPDFDarkRenderer.queue.resume() }
            return try drawOnMain()
        }()
        let heading = CGRect(x: 38, y: 506, width: 260, height: 20)
        #expect(luminance(try lightest(in: early, heading, scale: 1)) < 0.02)
        _ = await ready.next()
        #expect(luminance(try lightest(in: try drawOnMain(), heading, scale: 1)) > 0.5)
    }

    /// Thumbnails, the Pages drawer's included, follow the page appearance. The drawer's
    /// `PDFThumbnailView` asks through a private PDFPage method, so it is called by name here.
    @Test func thumbnailsFollowThePageAppearance() throws {
        let page = try fixturePage(.reading)
        let document = try #require(page.document as? LaerPDFDocument)
        var sizes: [Bool: [NSSize]] = [:]
        for dark in [false, true] {
            document.pageStyle.isDark = dark
            let drawer = try pdfKitImage(of: page, size: NSSize(width: 240, height: 320),
                                         options: ["PDFPageImageProperty_DrawAnnotations": true])
            let thumbnail = page.thumbnail(of: NSSize(width: 120, height: 160), for: .cropBox)
            sizes[dark] = [drawer.size, thumbnail.size]
            for image in [drawer, thumbnail] {
                let cgImage = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
                let colour = try #require(NSBitmapImageRep(cgImage: cgImage).colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB))
                #expect(dark ? luminance(colour) < 0.03 : luminance(colour) > 0.95)
            }
        }
        // Laid out as PDFKit lays out its own.
        #expect(sizes[true] == sizes[false], "\(sizes)")

        // What the drawer's view asks for on macOS 27.3.
        let withoutBookmark = try pdfKitImage(of: page, size: NSSize(width: 240, height: 320), options: [
            "PDFPageImageProperty_DrawAnnotations": true, "PDFPageImageProperty_DrawBookmark": false,
        ])
        let withoutBookmarkImage = try #require(withoutBookmark.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let corner = try #require(NSBitmapImageRep(cgImage: withoutBookmarkImage).colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB))
        #expect(luminance(corner) < 0.03)

        // Options this was not written for get PDFKit's own image.
        let unknown = try pdfKitImage(of: page, size: NSSize(width: 240, height: 320),
                                      options: ["PDFPageImageProperty_DrawAnnotations": true, "PDFPageImageProperty_Other": 1])
        let cgImage = try #require(unknown.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #expect(try luminance(#require(NSBitmapImageRep(cgImage: cgImage).colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB))) > 0.95)
    }

    @Test func aHugePageIsSampledSmallToTellAScan() {
        #expect(ReaderPDFScannedDocument.sampleScale(for: CGSize(width: 595, height: 842)) == 0.5)
        let poster = CGSize(width: 14_400, height: 200_000)
        #expect(poster.height * ReaderPDFScannedDocument.sampleScale(for: poster) <= 1024)
    }

    /// Without the blur, or the retiling, the reader falls back to drawing them itself. This says when a macOS takes them away.
    @Test func privateMethodsAreCalledOnlyWithTheSignatureExpected() {
        #expect(PrivateMethod.has(NSView.self, #selector(NSView.viewDidMoveToWindow), as: "v@:"))
        #expect(!PrivateMethod.has(NSView.self, #selector(NSView.viewDidMoveToWindow), as: "@@:"))
        #expect(!PrivateMethod.has(NSView.self, NSSelectorFromString("laerNoSuchMethod"), as: "v@:"))
        #expect(!PrivateMethod.has(nil, #selector(NSView.viewDidMoveToWindow), as: "v@:"))
        #expect(PDFTitleFadeView.makeBlur() != nil)
        #expect(PrivateMethod.has(NSClassFromString("PDFPageView"), NSSelectorFromString("forceTileUpdate"), as: "v@:"))
        #expect(LaerPDFView.setsPaperAtSource)
    }

    /// Dark pages answer PDFKit's private page image method only when PDFKit has it with the
    /// signature they were written for; otherwise PDFKit keeps its own (light) images.
    @Test func pdfKitsPrivatePageImagesAreAnsweredOnlyWhenTheMethodIsAsExpected() {
        #expect(LaerPDFPage.hasImageMethod(PDFPage.self))
        #expect(LaerPDFPage.answersPDFKitImages)
        #expect(!LaerPDFPage.hasImageMethod(NSObject.self))
        #expect(!LaerPDFPage.hasImageMethod(MismatchedImageMethod.self))
    }

    /// PDFKit waits on the main thread for a page view's provisional image when the reader goes to
    /// a page: before the page map is ready it is plain dark paper, never a wait for the map.
    @Test func provisionalPageImagesAreDarkPaperUntilThePageMapIsReady() throws {
        let page = try #require(try fixturePage(.reading) as? LaerPDFPage)
        let document = try #require(page.document as? LaerPDFDocument)
        let renderer = try #require(ReaderPDFDarkRenderer.shared)
        document.pageStyle.isDark = true
        // The options PDFKit passes for page-layer provisional images on macOS.
        let provisional: NSDictionary = [
            "PDFPageImageProperty_WithRotation": false,
            "PDFPageImageProperty_BackgroundColor": NSColor.white,
            "PDFPageImageProperty_DarkModeRendering": false,
        ]
        func range(_ image: NSImage) throws -> ClosedRange<CGFloat> {
            let cgImage = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let bitmap = NSBitmapImageRep(cgImage: cgImage)
            var values: [CGFloat] = []
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
                for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                    values.append(try luminance(#require(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))))
                }
            }
            return try #require(values.min())...(try #require(values.max()))
        }

        let early: NSImage = try {
            ReaderPDFDarkRenderer.queue.suspend()
            defer { ReaderPDFDarkRenderer.queue.resume() }
            return try pdfKitImage(of: page, size: NSSize(width: 240, height: 320), options: provisional)
        }()
        let paper = try range(early)
        #expect(paper.upperBound - paper.lowerBound < 0.001 && paper.upperBound < 0.03)

        _ = page.pageMap(for: .cropBox, renderer: renderer, wait: true)
        let ready = try pdfKitImage(of: page, size: NSSize(width: 240, height: 320), options: provisional)
        #expect(early.size == ready.size)
        #expect(try range(ready).upperBound > 0.3)
        // Corner paper pixel of the rendered provisional image is dark, not PDFKit's light fallback.
        let readyCG = try #require(ready.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let readyPaper = try #require(NSBitmapImageRep(cgImage: readyCG).colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB))
        #expect(luminance(readyPaper) < 0.03)

        // OCR requests keep PDFKit's original light image.
        let ocr = try pdfKitImage(of: page, size: NSSize(width: 240, height: 320),
                                  options: ["PDFPageImageProperty_ForOCR": true])
        let ocrCG = try #require(ocr.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let ocrPaper = try #require(NSBitmapImageRep(cgImage: ocrCG).colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB))
        #expect(luminance(ocrPaper) > 0.95)
    }

    /// Rotated pages asked for unrotated provisional images (`WithRotation == false`) stay dark paper
    /// in the unrotated aspect ratio and never fall back to PDFKit's light image.
    @Test func rotatedProvisionalPageImagesStayDarkPaper() throws {
        let page = try #require(try fixturePage(.reading) as? LaerPDFPage)
        let document = try #require(page.document as? LaerPDFDocument)
        let renderer = try #require(ReaderPDFDarkRenderer.shared)
        page.rotation = 90
        document.pageStyle.isDark = true
        let provisional: NSDictionary = ["PDFPageImageProperty_WithRotation": false]

        func check(_ image: NSImage) throws {
            // Unrotated `.reading` is 440x560 (portrait); rotated 90° would be landscape.
            #expect(image.size.height > image.size.width)
            let cgImage = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let colour = try #require(NSBitmapImageRep(cgImage: cgImage).colorAt(x: 4, y: 4)?.usingColorSpace(.sRGB))
            #expect(luminance(colour) < 0.03)
        }

        let early: NSImage = try {
            ReaderPDFDarkRenderer.queue.suspend()
            defer { ReaderPDFDarkRenderer.queue.resume() }
            return try pdfKitImage(of: page, size: NSSize(width: 240, height: 320), options: provisional)
        }()
        try check(early)

        _ = page.pageMap(for: .cropBox, renderer: renderer, wait: true)
        let after = try pdfKitImage(of: page, size: NSSize(width: 240, height: 320), options: provisional)
        try check(after)
    }

    /// Thumbnails with `DrawAnnotations == false` omit annotations; `DrawAnnotations == true` includes
    /// them in a single pass.
    @Test func darkThumbnailsRespectDrawAnnotationsOption() throws {
        let original = try #require(PDFDocument(data: readerPageAppearanceFixture(pages: [.reading])))
        let note = PDFAnnotation(bounds: CGRect(x: 260, y: 470, width: 140, height: 30), forType: .freeText, withProperties: nil)
        note.contents = "Margin note"
        note.color = .white
        note.fontColor = .black
        note.font = NSFont(name: "Helvetica-Bold", size: 14)
        try #require(original.page(at: 0)).addAnnotation(note)
        let saved = try #require(original.dataRepresentation())
        let document = try #require(LaerPDFDocument(data: saved))
        documents.append(document)
        let page = try #require(document.page(at: 0) as? LaerPDFPage)
        document.pageStyle.isDark = true

        let without = try pdfKitImage(of: page, size: NSSize(width: 220, height: 280),
                                      options: ["PDFPageImageProperty_DrawAnnotations": false])
        let with = try pdfKitImage(of: page, size: NSSize(width: 220, height: 280),
                                   options: ["PDFPageImageProperty_DrawAnnotations": true])

        func brightestInNote(_ image: NSImage) throws -> CGFloat {
            let cgImage = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let bitmap = NSBitmapImageRep(cgImage: cgImage)
            // Page is 440x560, thumbnail is 220x280 pt at 2x (440x560 px), so 1 pt == 1 px.
            return luminance(try lightest(in: bitmap, CGRect(x: 264, y: 472, width: 130, height: 24), scale: 1))
        }
        #expect(try brightestInNote(without) < 0.03)
        #expect(try brightestInNote(with) > 0.3)
    }

    /// Discarding analysis while a map build is in flight retries for the new generation so waiting
    /// tile threads never get nil and fall back to a white tile.
    @Test(.timeLimit(.minutes(1))) func discardAnalysisMidBuildStillReturnsAMapToWaiters() throws {
        let page = try #require(try fixturePage(.reading) as? LaerPDFPage)
        let document = try #require(page.document as? LaerPDFDocument)
        let renderer = try #require(ReaderPDFDarkRenderer.shared)
        document.pageStyle.isDark = true

        let builds = OSAllocatedUnfairLock(initialState: 0)
        let invalidateFirstBuild: @Sendable () -> Void = {
            let first = builds.withLock { count in
                count += 1
                return count == 1
            }
            if first {
                page.discardAnalysis()
                page.discardAnalysis()
            }
        }
        func readMaps(threads: Int) throws -> [Bool] {
            let group = DispatchGroup()
            let results = OSAllocatedUnfairLock(initialState: [Bool]())
            for _ in 0..<threads {
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    let gotMap = LaerPDFPage.$mapBuildStartedForTesting.withValue(invalidateFirstBuild) {
                        page.pageMap(for: .cropBox, renderer: renderer, wait: true) != nil
                    }
                    results.withLock { $0.append(gotMap) }
                    group.leave()
                }
            }
            try #require(group.wait(timeout: .now() + 30) == .success)
            return results.withLock { $0 }
        }

        // Alone, so no other thread's build can stand in for the retry of the discarded one.
        #expect(try readMaps(threads: 1) == [true])
        #expect(builds.withLock { $0 } == 2, "A map discarded mid-build must be built again, not kept")

        page.discardAnalysis()
        builds.withLock { $0 = 0 }
        #expect(try readMaps(threads: 4) == [true, true, true, true])
        #expect(builds.withLock { $0 } >= 2, "Discarding an in-flight map must start a new build")
        #expect(page.holdsMap)
    }

    /// Office can clip a raster band just inside the page. Neither its boundary with
    /// the paper nor its outer edges should acquire a bright line as the pixel grid moves.
    @Test(arguments: [0.035, 1.0]) func darkFooterStaysDarkAcrossFractionalZoom(inset: CGFloat) throws {
        let output = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 720, height: 540)
        let consumer = try #require(CGDataConsumer(data: output))
        let pdf = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        let band = CGRect(x: 0, y: 0, width: box.width, height: 25)
        pdf.clip(to: band.insetBy(dx: inset, dy: inset))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let image = try #require(CGContext(data: nil, width: 720, height: 26, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        image.setFillColor(CGColor(srgbRed: 0.18, green: 0.26, blue: 0.35, alpha: 1))
        image.fill(band.insetBy(dx: 0, dy: -1))
        pdf.draw(try #require(image.makeImage()), in: band.insetBy(dx: 0, dy: -0.3))
        pdf.endPDFPage()
        pdf.closePDF()
        let document = try #require(LaerPDFDocument(data: output as Data))
        let page = try #require(document.page(at: 0) as? LaerPDFPage)
        document.pageStyle.isDark = true
        let renderer = try #require(ReaderPDFDarkRenderer.shared)
        _ = page.pageMap(for: .cropBox, renderer: renderer, wait: true)

        for step in 0..<12 {
            let scale = 4 - CGFloat(step) / 4
            let offset = 4 + CGFloat(step) / 12
            let context = try #require(CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8,
                bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(LaerPDFPage.darkPaper)
            context.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
            context.translateBy(x: offset, y: offset)
            context.scaleBy(x: scale, y: scale)
            page.draw(with: .cropBox, to: context)
            let bitmap = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
            // Cross both horizontal edges and the left edge, away from the corners.
            let column = (0..<128).map { (30, $0) }
            let row = (0..<12).map { ($0, 20) }
            let reds = try (column + row).map { try color(in: bitmap, x: $0.0, y: $0.1, scale: 1).redComponent }
            #expect(reds.allSatisfy { $0 < 0.25 }, "Bright border at scale \(scale)")
            let footer = try color(in: bitmap, x: 30, y: 20, scale: 1)
            #expect(footer.blueComponent > footer.redComponent + 0.1)
        }
    }

    /// PDFKit may start the tile on white. A fractional paper boundary must cover
    /// the entire outermost device pixel, including the corner where two edges meet.
    @Test func fractionalPageEdgesCoverWhiteTileBacking() throws {
        let page = try #require(try fixturePage(.reading) as? LaerPDFPage)
        let document = try #require(page.document as? LaerPDFDocument)
        document.pageStyle.isDark = true
        _ = page.pageMap(for: .cropBox, renderer: try #require(ReaderPDFDarkRenderer.shared), wait: true)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let bounds = page.bounds(for: .cropBox)
        for scale: CGFloat in [1.123, 1.777, 2.013] {
            let context = try #require(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8,
                bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
            context.translateBy(x: 39.5 - bounds.width * scale, y: 39.625 - bounds.height * scale)
            context.scaleBy(x: scale, y: scale)
            page.draw(with: .cropBox, to: context)
            let bitmap = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
            let paper = try color(in: bitmap, x: 34, y: 34, scale: 1)
            for (x, y) in [(39, 34), (34, 39), (39, 39)] {
                expectSameColor(try color(in: bitmap, x: x, y: y, scale: 1), paper, within: 0.02)
            }
        }
    }

    /// PDFKit exposes 1024 pixels of a 1026-pixel tile, with linear filtering
    /// into its one-pixel overlap as the page moves between device pixels.
    @Test func zoomingSamplesDarkOverlapOutsideThePageOnPDFKitTiles() throws {
        let page = try #require(try fixturePage(.reading) as? LaerPDFPage)
        let document = try #require(page.document as? LaerPDFDocument)
        document.pageStyle.isDark = true
        _ = page.pageMap(for: .cropBox, renderer: try #require(ReaderPDFDarkRenderer.shared), wait: true)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 1026, height: 1026, bitsPerComponent: 8,
            bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1026, height: 1026))
        context.translateBy(x: 1, y: 1)
        context.scaleBy(x: 1.3123, y: 1.3123)
        page.draw(with: .cropBox, to: context)

        let bitmap = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
        let bounds = page.bounds(for: .cropBox).applying(context.ctm).integral
        let paper = try color(in: bitmap, x: 5, y: 5, scale: 1)
        #expect(luminance(paper) < 0.08)
        for (x, y) in [(0, 5), (5, 0), (Int(bounds.maxX), 5), (5, Int(bounds.maxY))] {
            expectSameColor(try color(in: bitmap, x: x, y: y, scale: 1), paper, within: 0.02)
        }
    }

    /// Direct draws must keep the overlap margin off the canvas around the page.
    @Test func darkTileMarginDoesNotBleedOutsidePageEdges() throws {
        let page = try #require(try fixturePage(.reading) as? LaerPDFPage)
        let document = try #require(page.document as? LaerPDFDocument)
        let renderer = try #require(ReaderPDFDarkRenderer.shared)
        document.pageStyle.isDark = true
        _ = page.pageMap(for: .cropBox, renderer: renderer, wait: true)

        let pad = 20
        let bounds = page.bounds(for: .cropBox)
        let width = Int(bounds.width) + pad * 2
        let height = Int(bounds.height) + pad * 2
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                                 | CGBitmapInfo.byteOrder32Little.rawValue))
        let canvas = NSColor(srgbRed: 0.2, green: 0.7, blue: 0.3, alpha: 1)
        context.setFillColor(canvas.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: CGFloat(pad), y: CGFloat(pad))
        page.draw(with: .cropBox, to: context)

        let bitmap = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
        // 1 px outside each edge must remain untouched canvas green, not dark paper.
        for (x, y) in [(pad - 1, height / 2), (pad + Int(bounds.width) + 1, height / 2),
                       (width / 2, pad - 1), (width / 2, pad + Int(bounds.height) + 1)] {
            expectSameColor(try color(in: bitmap, x: x, y: y, scale: 1), canvas, within: 0.02)
        }
    }

    /// A draw that needs a page map never waits on a build still queued: PDFKit's busy threads can
    /// hold every core while they wait, and the queued build would never start.
    @Test func drawsGetTheirPageMapWhileItsBuildIsStuckInTheQueue() throws {
        let page = try #require(try fixturePage(.reading) as? LaerPDFPage)
        let document = try #require(page.document as? LaerPDFDocument)
        let renderer = try #require(ReaderPDFDarkRenderer.shared)
        document.pageStyle.isDark = true
        ReaderPDFDarkRenderer.queue.suspend()
        defer { ReaderPDFDarkRenderer.queue.resume() }
        page.prepareMap(for: .cropBox)

        let built = DispatchSemaphore(value: 0)
        Thread {
            if page.pageMap(for: .cropBox, renderer: renderer, wait: true) != nil { built.signal() }
        }.start()
        #expect(built.wait(timeout: .now() + 30) == .success)
    }

    /// Scrolling through a long reading keeps only the recently drawn pages' maps (about 4 MB each);
    /// a page further back builds its map again when it comes back.
    @Test func aLongReadingKeepsOnlyTheRecentPagesMaps() throws {
        let count = ReaderPDFDarkRenderer.keptMapLimit + 4
        let document = try #require(LaerPDFDocument(data: readerPageAppearanceFixture(
            pages: Array(repeating: .colourSlide, count: count))))
        documents.append(document)
        let pages = try (0..<count).map { try #require(document.page(at: $0) as? LaerPDFPage) }
        for page in pages { _ = try render(page, dark: true) }
        #expect(pages.map(\.holdsMap) == Array(repeating: false, count: 4) + Array(repeating: true, count: count - 4))
        // The first page draws dark again.
        let again = try render(pages[0], dark: true)
        #expect(luminance(try color(in: again, x: 24, y: 24)) < 0.08)
    }

    @Test func toggleKeepsPositionSelectionAndZoomWhileCopiesAndExportsKeepOriginalColours() throws {
        let controller = PDFController(fileId: UUID().uuidString)
        let view = controller.view
        let frame = CGRect(x: 0, y: 0, width: 440, height: 480)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = view
        view.frame = frame
        controller.showDownloadPreview(try readerPageAppearanceFixture(pages: [.reading]))
        let page = try #require(view.document?.page(at: 0))
        view.setPageAppearance(.light)
        view.autoScales = false
        view.scaleFactor = 1.25
        view.go(to: PDFDestination(page: page, at: CGPoint(x: 100, y: 420)))
        let selected = try #require(page.selection(for: NSRange(location: 0, length: 10)))
        view.setCurrentSelection(selected, animate: false)
        let clip = try #require(view.documentScrollView?.contentView)
        let scroll = clip.bounds.origin
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        func copy() throws -> Data {
            #expect(controller.copySlide(to: pasteboard))
            return try #require(pasteboard.data(forType: .tiff))
        }
        let lightCopy = try copy()
        view.setPageAppearance(.dark)

        #expect(view.usesDarkPages)
        #expect((view.document as? LaerPDFDocument)?.pageStyle.isDark == true)
        #expect(view.currentPage === page)
        #expect(view.currentSelection?.string == selected.string)
        // The selection shows on dark paper as on a light page (see `LaerPDFView.blendSelections`).
        #expect(selectionBlends(in: view) == ["differenceBlendMode"])
        #expect(view.scaleFactor == 1.25)
        #expect(clip.bounds.origin == scroll)
        #expect(try copy() == lightCopy)
        let bytes = try #require(view.document?.dataRepresentation())
        let exported = try #require(LaerPDFDocument(data: bytes))
        documents.append(exported)
        let exportedPage = try #require(exported.page(at: 0))
        expectSameColor(try color(in: render(page, dark: false), x: 420, y: 470),
                        try color(in: render(exportedPage, dark: false), x: 420, y: 470), within: 0.01)

        view.setPageAppearance(.light)
        #expect(selectionBlends(in: view) == ["multiplyBlendMode"])
    }

    /// Scanned spreads are often stored turned a quarter, and crop boxes sit anywhere on the sheet.
    /// Drawn in tiles at a fractional zoom, as PDFKit draws, such a page is the light page turned
    /// dark pixel for pixel (ink light, paper dark) with no seam where tiles meet.
    @Test(arguments: [0, 90]) func turnedAndCroppedPagesDrawDarkInTilesWithoutSeams(rotation: Int) throws {
        let page = try #require(try fixturePage(.reading) as? LaerPDFPage)
        let document = try #require(page.document as? LaerPDFDocument)
        page.setBounds(CGRect(x: 21.3, y: 47.7, width: 380, height: 490), for: .cropBox)
        page.rotation = rotation
        let scale: CGFloat = 1.37
        let bounds = page.bounds(for: .cropBox)
        let upright = rotation % 180 == 0 ? bounds.size : CGSize(width: bounds.height, height: bounds.width)
        let width = Int((upright.width * scale).rounded(.down)), height = Int((upright.height * scale).rounded(.down))

        /// Grey values, rows from the bottom, drawn in square tiles of `tile` pixels.
        func draw(dark: Bool, tile: Int) throws -> [UInt8] {
            document.pageStyle.isDark = dark
            if dark { _ = page.pageMap(for: .cropBox, renderer: try #require(ReaderPDFDarkRenderer.shared), wait: true) }
            var grey = [UInt8](repeating: 0, count: width * height)
            for y in stride(from: 0, to: height, by: tile) {
                for x in stride(from: 0, to: width, by: tile) {
                    let w = min(tile, width - x), h = min(tile, height - y)
                    let context = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
                    context.setFillColor(CGColor(gray: 1, alpha: 1))
                    context.fill(CGRect(x: 0, y: 0, width: w, height: h))
                    context.translateBy(x: CGFloat(-x), y: CGFloat(-y))
                    context.scaleBy(x: scale, y: scale)
                    context.clip(to: CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(w), height: CGFloat(h))
                        .applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale)))
                    page.draw(with: .cropBox, to: context)
                    let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
                    for row in 0..<h {
                        for column in 0..<w { grey[(y + row) * width + x + column] = pixels[(h - 1 - row) * w + column] }
                    }
                }
            }
            return grey
        }
        let light = try draw(dark: false, tile: max(width, height))
        let whole = try draw(dark: true, tile: max(width, height))
        let tiled = try draw(dark: true, tile: 97)
        var ink = 0, wrong = 0, seams = 0
        for i in light.indices {
            if light[i] < 30 { ink += 1; if whole[i] < 110 { wrong += 1 } }
            if light[i] > 250, whole[i] > 50 { wrong += 1 }
            if abs(Int(whole[i]) - Int(tiled[i])) > 6 { seams += 1 }
        }
        #expect(ink > 5000)
        #expect(wrong == 0)
        #expect(seams == 0)
    }

    /// Focus mode's title fade draws find marks again under the title: on dark pages they look as on
    /// screen, the mark's light-page colour with the text dark on it, not a multiply that vanishes
    /// into the dark paper.
    @Test func findMarksDrawnUnderTheTitleLookAsOnScreen() throws {
        let marks = PDFFindMarkOverlay(color: NSColor(srgbRed: 1, green: 0.85, blue: 0.2, alpha: 1))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        for blend in [PDFFindMarkOverlay.Blend.multiply, .markOnDarkPage] {
            marks.show([], blend: blend)
            let context = try #require(CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            // The page: paper on the left, text on the right.
            let dark = blend == .markOnDarkPage
            context.setFillColor(dark ? LaerPDFPage.darkPaper : CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
            context.setFillColor(dark ? CGColor(srgbRed: 0xDA / 255, green: 0xDA / 255, blue: 0xDA / 255, alpha: 1)
                                      : CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: 20, y: 0, width: 20, height: 20))
            marks.draw(CGPath(rect: CGRect(x: 0, y: 0, width: 40, height: 20), transform: nil), in: context)
            let bitmap = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
            let paper = try color(in: bitmap, x: 10, y: 10, scale: 1)
            expectSameColor(paper, marks.fill, within: 0.04)
            #expect(contrast(try color(in: bitmap, x: 30, y: 10, scale: 1), paper) >= 7, "\(blend)")
        }
    }

    /// Inspect the image under the tiles directly, even when PDFKit finishes every tile
    /// before the next frame. The black line starts at the top left, outside the zoomed view.
    @Test(.timeLimit(.minutes(1))) func zoomOutKeepsPageContentBehindTiles() async throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 600, height: 400)
        let consumer = try #require(CGDataConsumer(data: data))
        let pdf = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        pdf.fill(CGRect(x: 30, y: 359, width: 60, height: 2))
        pdf.endPDFPage()
        pdf.closePDF()
        let document = try #require(LaerPDFDocument(data: data as Data))
        let page = try #require(document.page(at: 0))
        let view = LaerPDFView(frame: box)
        let window = NSWindow(contentRect: box, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        view.displayMode = .singlePageContinuous
        view.show(document)
        for dark in [false, true] {
            view.setPageAppearance(dark ? .dark : .light)
            page.rotation = dark ? 90 : 0
            view.layoutDocumentView()
            view.scaleFactor = 4
            window.layoutIfNeeded()
            func underlay() -> CGImage? {
                for layer in view.documentView?.subviews.first?.layer?.sublayers ?? [] {
                    guard layer.sublayers?.isEmpty == false, let image = layer.contents,
                          CFGetTypeID(image as AnyObject) == CGImage.typeID else { continue }
                    return (image as! CGImage)
                }
                return nil
            }
            let deadline = ContinuousClock.now + .seconds(5)
            while underlay() == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            try #require(underlay() != nil, "Missing page image before zooming out, dark pages \(dark)")
            view.scaleFactor = 1
            let image = try #require(underlay())
            let pixels = NSBitmapImageRep(cgImage: image)
            let ink = try #require(pixels.colorAt(x: dark ? image.width * 9 / 10 : image.width / 10, y: image.height / 10))
            let paper = try #require(pixels.colorAt(x: image.width / 2, y: image.height / 2))
            #expect(contrast(ink, paper) > 4)
            #expect((luminance(ink) > luminance(paper)) == dark)
        }
    }

    /// PDFKit puts a white layer under every page's tiles, and a tile has no picture until it is
    /// drawn, so zooming out (new tiles and whole pages coming in) flashed white in dark mode. Checked
    /// with PDFKit's own page colour where it has one, and with the watchers that stand in without it.
    @Test(arguments: [ReaderPageAppearance.dark, .light], [false, true])
    func paperUnderPageTilesFollowsThePageAppearanceWhileZoomingOut(appearance: ReaderPageAppearance, watchers: Bool) throws {
        let view = LaerPDFView()
        if !watchers, view.usesPaperWatchers { return }
        view.usesPaperWatchers = watchers
        let frame = CGRect(x: 0, y: 0, width: 900, height: 700)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        view.frame = frame
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.minScaleFactor = 0.1
        view.autoScales = false
        view.setPageAppearance(appearance)
        let document = try #require(LaerPDFDocument(data: readerPageAppearanceFixture(pages: Array(repeating: .reading, count: 40))))
        view.show(document)
        view.scaleFactor = 3
        if let mid = document.page(at: 20) { view.go(to: mid) }
        let dark = appearance == .dark
        var checked = 0
        var seen: [PaperSnapshot] = []
        // After Core Animation's own run-loop observer (order 2,000,000) has committed the frame:
        // what is here was on screen.
        let committed = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 2_100_000) { _, _ in
            MainActor.assumeIsolated { seen += self.paperLayers(in: view) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), committed, .commonModes)
        defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), committed, .commonModes) }
        func check(_ papers: [PaperSnapshot]) {
            for paper in papers {
                checked += 1
                let isDark = paper.background.components.map { $0.dropLast().allSatisfy { $0 < 0.2 } } ?? false
                #expect(isDark == dark, "paper \(paper.background) while zooming, dark: \(dark)")
                #expect(!paper.animatesBackground, "paper must not implicitly fade from white while zooming")
                if let corner = paper.provisionalCorner {
                    let imageIsDark = luminance(corner) < 0.08
                    #expect(imageIsDark == dark, "provisional image corner \(corner) while zooming, dark: \(dark)")
                }
            }
        }
        func spin(_ seconds: TimeInterval) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
            check(seen + paperLayers(in: view))
            seen = []
        }
        spin(0.3)
        for scale in [2, 1.5, 1, 0.6, 0.3, 0.15] as [CGFloat] {
            view.scaleFactor = scale
            for _ in 0..<4 { spin(0.01) }
        }
        // PDFKit's -[PDFPageView setFrame:] (called from layoutDocumentView and its visibility
        // timer without posting PDFViewScaleChanged) resets paper backgroundColor to white. A
        // DisplayLink / NSDisplayCycle flush can commit before `beforeWaiting` runs.
        view.layoutDocumentView()
        CATransaction.flush()
        check(paperLayers(in: view))
        for pageView in view.documentView?.subviews ?? [] {
            pageView.frame = pageView.frame
        }
        CATransaction.flush()
        check(paperLayers(in: view))
        spin(0.3)
        #expect(checked > 0, "no paper layers were found, so nothing was checked")
        view.setPageAppearance(dark ? .light : .dark)
        let toggled = paperLayers(in: view)
        try #require(!toggled.isEmpty, "No paper layers after toggling the page appearance")
        if !dark {
            for paper in toggled {
                let isDark = paper.background.components.map { $0.dropLast().allSatisfy { $0 < 0.2 } } ?? false
                #expect(isDark, "toggling light to dark must immediately darken paper \(paper.background)")
                #expect(!paper.animatesBackground, "toggling light to dark must not fade from white")
                #expect(paper.provisionalCorner == nil, "toggling light to dark must clear stale light provisional images")
            }
        } else {
            for paper in toggled {
                let isDark = paper.background.components.map { $0.dropLast().allSatisfy { $0 < 0.2 } } ?? false
                #expect(!isDark, "toggling dark to light must restore white paper \(paper.background)")
                #expect(!paper.animatesBackground, "toggling dark to light must not animate paper")
                #expect(paper.provisionalCorner == nil, "toggling dark to light must clear stale dark provisional images")
            }
        }
    }

    private struct PaperSnapshot {
        let background: CGColor
        let animatesBackground: Bool
        let provisionalCorner: NSColor?
    }

    /// The background colours, animation state and provisional image corner pixels of the plain
    /// layers under PDFKit's page tiles.
    private func paperLayers(in view: LaerPDFView) -> [PaperSnapshot] {
        var visited: Set<ObjectIdentifier> = []
        var result: [PaperSnapshot] = []
        func visit(_ layer: CALayer) {
            guard visited.insert(ObjectIdentifier(layer)).inserted else { return }
            if String(describing: type(of: layer)) == "PDFPageLayer" {
                for paper in layer.sublayers ?? [] where (paper.sublayers ?? []).isEmpty && paper.bounds.size == layer.bounds.size {
                    if let color = paper.backgroundColor, color.alpha == 1 {
                        var corner: NSColor?
                        let cgImage: CGImage? = {
                            if let image = paper.contents as? NSImage {
                                return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
                            }
                            if let contents = paper.contents, CFGetTypeID(contents as AnyObject) == CGImage.typeID {
                                return (contents as! CGImage)
                            }
                            return nil
                        }()
                        if let cgImage {
                            let bitmap = NSBitmapImageRep(cgImage: cgImage)
                            corner = bitmap.colorAt(x: min(4, max(0, bitmap.pixelsWide - 1)),
                                                    y: min(4, max(0, bitmap.pixelsHigh - 1)))?.usingColorSpace(.sRGB)
                        }
                        result.append(PaperSnapshot(
                            background: color,
                            animatesBackground: paper.animation(forKey: "backgroundColor") != nil,
                            provisionalCorner: corner
                        ))
                    }
                }
            }
            layer.sublayers?.forEach(visit)
        }
        for page in view.documentView?.subviews ?? [] { page.layer.map(visit) }
        if let root = view.documentView?.layer { visit(root) }
        return result
    }

    /// The blends of PDFKit's selection layers in the view.
    private func selectionBlends(in view: LaerPDFView) -> Set<String> {
        var blends: Set<String> = []
        func visit(_ layer: CALayer, inSelection: Bool) {
            let selection = inSelection || String(describing: type(of: layer)).contains(LaerPDFView.selectionLayerName)
            if selection, let filter = layer.compositingFilter as? String { blends.insert(filter) }
            layer.sublayers?.forEach { visit($0, inSelection: selection) }
        }
        for page in view.documentView?.subviews ?? [] { page.layer.map { visit($0, inSelection: false) } }
        return blends
    }

    // MARK: Helpers

    /// The page image PDFKit asks for through its private PDFPage method (Pages drawer thumbnails,
    /// a page view's provisional image).
    private func pdfKitImage(of page: PDFPage, size: NSSize, options: NSDictionary) throws -> NSImage {
        let selector = NSSelectorFromString("imageOfSize:forBox:withOptions:")
        typealias ImageOfSize = @convention(c) (AnyObject, Selector, NSSize, Int, NSDictionary?) -> NSImage?
        let method = unsafeBitCast(try #require(class_getMethodImplementation(type(of: page), selector)),
                                   to: ImageOfSize.self)
        return try #require(method(page, selector, size, PDFDisplayBox.cropBox.rawValue, options))
    }

    private func fixturePage(_ kind: ReaderAppearanceFixturePage) throws -> PDFPage {
        let document = try #require(LaerPDFDocument(data: readerPageAppearanceFixture(pages: [kind])))
        documents.append(document)
        return try #require(document.page(at: 0))
    }

    /// A slide-sized page with what `draw` puts on it.
    private func drawnPage(_ draw: (CGContext, CGRect) -> Void) throws -> PDFPage {
        let output = NSMutableData()
        var bounds = CGRect(x: 0, y: 0, width: 560, height: 315)
        let consumer = try #require(CGDataConsumer(data: output))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &bounds, nil))
        context.beginPDFPage(nil)
        draw(context, bounds)
        context.endPDFPage()
        context.closePDF()
        let document = try #require(LaerPDFDocument(data: output as Data))
        documents.append(document)
        return try #require(document.page(at: 0))
    }

    private static func text(_ string: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat, face: String, colour: NSColor,
                             in context: CGContext) {
        context.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [
            .font: NSFont(name: face, size: size) ?? .boldSystemFont(ofSize: size), .foregroundColor: colour,
        ])), context)
    }

    private func distance(_ a: NSColor, _ b: NSColor) -> CGFloat {
        max(abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent), abs(a.blueComponent - b.blueComponent))
    }

    /// The page drawn as a reader tile draws it, at 2x.
    private func render(_ page: PDFPage, dark: Bool, scale: CGFloat = 2) throws -> NSBitmapImageRep {
        let document = try #require(page.document as? LaerPDFDocument)
        document.pageStyle.isDark = dark
        // Drawn on the main thread, a page without its map is plain paper: build it first.
        if dark, let page = page as? LaerPDFPage {
            _ = page.pageMap(for: .cropBox, renderer: try #require(ReaderPDFDarkRenderer.shared), wait: true)
        }
        let bounds = page.bounds(for: .cropBox)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: Int(bounds.width * scale), height: Int(bounds.height * scale),
            bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: context)
        return NSBitmapImageRep(cgImage: try #require(context.makeImage()))
    }

    /// The colour at a point in page space (or in pixels with `scale: 1`), y up.
    private func color(in bitmap: NSBitmapImageRep, x: Int, y: Int, scale: Int = 2) throws -> NSColor {
        // The bitmap was drawn in sRGB; its colour object is tagged with a generic space, so read
        // the stored components as they are.
        let stored = try #require(bitmap.colorAt(x: x * scale, y: bitmap.pixelsHigh - 1 - y * scale))
        return NSColor(srgbRed: stored.redComponent, green: stored.greenComponent, blue: stored.blueComponent, alpha: 1)
    }

    private func strongest(in bitmap: NSBitmapImageRep, _ rect: CGRect, scale: Int = 2,
                           by score: (NSColor) -> CGFloat) throws -> NSColor {
        var best: NSColor?
        for y in Int(rect.minY * CGFloat(scale))..<Int(rect.maxY * CGFloat(scale)) {
            for x in Int(rect.minX * CGFloat(scale))..<Int(rect.maxX * CGFloat(scale)) {
                let c = try color(in: bitmap, x: x, y: y, scale: 1)
                if best.map({ score(c) > score($0) }) ?? true { best = c }
            }
        }
        return try #require(best)
    }

    private func lightest(in bitmap: NSBitmapImageRep, _ rect: CGRect, scale: Int = 2) throws -> NSColor {
        try strongest(in: bitmap, rect, scale: scale) { luminance($0) }
    }

    private func expectSameColor(_ a: NSColor, _ b: NSColor, within tolerance: CGFloat) {
        #expect(abs(a.redComponent - b.redComponent) < tolerance)
        #expect(abs(a.greenComponent - b.greenComponent) < tolerance)
        #expect(abs(a.blueComponent - b.blueComponent) < tolerance)
    }

    private func luminance(_ color: NSColor) -> CGFloat {
        let c = color.usingColorSpace(.sRGB) ?? color
        func linear(_ channel: CGFloat) -> CGFloat {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
    }

    private func contrast(_ a: NSColor, _ b: NSColor) -> CGFloat {
        let first = luminance(a), second = luminance(b)
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }
}

/// A class with PDFKit's private page image selector but another signature.
private final class MismatchedImageMethod: NSObject {
    @objc(imageOfSize:forBox:withOptions:) func image(_ size: Int, forBox box: Int, withOptions options: Int) -> Int { 0 }
}

enum ReaderAppearanceFixturePage {
    case reading, scan, beigeScan, shadedScan, darkSlide, colourSlide, webPage, photoGrid

    var size: CGSize {
        switch self {
        case .reading, .scan, .beigeScan, .shadedScan, .photoGrid: CGSize(width: 440, height: 560)
        case .darkSlide, .colourSlide: CGSize(width: 560, height: 315)
        case .webPage: CGSize(width: 612, height: 6400)
        }
    }
}

/// A short journal page, two scans, two kinds of lecture slide and a web page printed as one tall
/// page. All artwork and copy are synthetic.
@MainActor
func readerPageAppearanceFixture(pages: [ReaderAppearanceFixturePage] = [.reading, .scan, .darkSlide, .colourSlide]) throws -> Data {
    let output = NSMutableData()
    let consumer = try #require(CGDataConsumer(data: output))
    let pdf = try #require(CGContext(consumer: consumer, mediaBox: nil, nil))
    func text(_ string: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 13, face: String = "Helvetica",
              colour: NSColor = .black, in context: CGContext) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [
            .font: NSFont(name: face, size: size) ?? .systemFont(ofSize: size), .foregroundColor: colour,
        ]))
        context.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, context)
    }

    for page in pages {
        let bounds = CGRect(origin: .zero, size: page.size)
        var mediaBox = bounds
        let boxData = Data(bytes: &mediaBox, count: MemoryLayout<CGRect>.size)
        pdf.beginPDFPage([kCGPDFContextMediaBox: boxData] as CFDictionary)
        switch page {
        case .reading:
            // A highlighter band behind the second line of body text.
            pdf.setFillColor(CGColor(red: 1, green: 0.93, blue: 0.2, alpha: 1))
            pdf.fill(CGRect(x: 34, y: 419, width: 330, height: 17))
            text("Reading the tidal record", 38, 510, size: 23, face: "Helvetica-Bold", in: pdf)
            text("Shoreline survey · Field methods", 38, 484, face: "Helvetica-Oblique", in: pdf)
            text("Tide pools trap warmer water during low tide.", 38, 445, in: pdf)
            text("Record the depth at each of the marked stations.", 38, 424, in: pdf)
            text("Compare the station depths at the next low tide.", 38, 403, in: pdf)
            text("Survey notes", 38, 364, face: "Helvetica-Bold", in: pdf)
            text("South transect", 38, 344, colour: NSColor(srgbRed: 0.66, green: 0.08, blue: 0.16, alpha: 1), in: pdf)
            text("North transect", 153, 344, colour: NSColor(srgbRed: 0.11, green: 0.25, blue: 0.72, alpha: 1), in: pdf)
            let bars = [56.0, 94.0, 70.0, 115.0, 83.0]
            for (index, height) in bars.enumerated() {
                let colour = index.isMultiple(of: 2)
                    ? NSColor(srgbRed: 0.22, green: 0.33, blue: 0.68, alpha: 1)
                    : NSColor(srgbRed: 0.16, green: 0.47, blue: 0.42, alpha: 1)
                pdf.setFillColor(colour.cgColor)
                pdf.fill(CGRect(x: 38 + 32 * Double(index), y: 198, width: 23, height: height))
            }
            // A reference patch on a fractional position, for edge sharpness.
            pdf.setFillColor(CGColor(gray: 0, alpha: 1))
            pdf.fill(CGRect(x: 38.25, y: 179, width: 8.5, height: 8))
            let photo = try #require(CGContext(data: nil, width: 200, height: 150, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            let sky = try #require(CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [NSColor(srgbRed: 0.24, green: 0.51, blue: 0.7, alpha: 1).cgColor,
                         NSColor(srgbRed: 0.83, green: 0.87, blue: 0.76, alpha: 1).cgColor] as CFArray, locations: nil))
            photo.drawLinearGradient(sky, start: CGPoint(x: 0, y: 150), end: CGPoint(x: 0, y: 0), options: [])
            photo.setFillColor(red: 0.18, green: 0.36, blue: 0.30, alpha: 1)
            photo.move(to: CGPoint(x: 0, y: 40))
            photo.addLines(between: [CGPoint(x: 65, y: 61), CGPoint(x: 132, y: 91), CGPoint(x: 200, y: 48),
                                     CGPoint(x: 200, y: 0), .zero])
            photo.fillPath()
            pdf.draw(try #require(photo.makeImage()), in: CGRect(x: 232, y: 198, width: 170, height: 127.5))
            text("Figure 1. Depth by station, in centimetres.", 38, 153, face: "Helvetica-Oblique", in: pdf)
            text("Take two readings per station and record the time.", 38, 108, in: pdf)
            text("Debrief with your group before packing the gauge.", 38, 87, in: pdf)
        case .scan, .beigeScan:
            let scan = try #require(CGContext(data: nil, width: 440, height: 560, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            scan.setFillColor(page == .scan ? CGColor(gray: 0.95, alpha: 1) : CGColor(red: 0.93, green: 0.88, blue: 0.77, alpha: 1))
            scan.fill(bounds)
            text("Calibration log", 38, 510, size: 23, face: "Helvetica-Bold", in: scan)
            for index in 0..<18 {
                text("Station \(index + 1)    Depth gauge inspected before use.", 38, 465 - 22 * Double(index), in: scan)
            }
            scan.setFillColor(CGColor(gray: 0, alpha: 1))
            scan.fill(CGRect(x: 38, y: 42, width: 25, height: 10))
            // Scanner grain: faint specks of every shade a little below the paper, all over the sheet.
            var seed: UInt32 = 7
            func next(_ bound: Int) -> Int {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                return Int(seed >> 8) % bound
            }
            for _ in 0..<5000 {
                let shade = 0.72 + 0.14 * Double(next(100)) / 100
                scan.setFillColor(CGColor(gray: page == .scan ? shade : shade * 0.95, alpha: 1))
                scan.fill(CGRect(x: next(440), y: next(560), width: 1, height: 1))
            }
            pdf.draw(try #require(scan.makeImage()), in: bounds)
        case .shadedScan:
            // A page photocopied off a curved spine: the paper darkens from one edge to the other
            // in every shade, so it has no one paper tone of its own.
            let scan = try #require(CGContext(data: nil, width: 440, height: 560, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            let shade = try #require(CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(),
                colors: [CGColor(gray: 0.97, alpha: 1), CGColor(gray: 0.55, alpha: 1)] as CFArray, locations: nil))
            scan.drawLinearGradient(shade, start: .zero, end: CGPoint(x: 440, y: 0), options: [])
            text("Calibration log", 38, 510, size: 23, face: "Helvetica-Bold", in: scan)
            for index in 0..<18 {
                text("Station \(index + 1)    Depth gauge inspected before use.", 38, 465 - 22 * Double(index), in: scan)
            }
            pdf.draw(try #require(scan.makeImage()), in: bounds)
        case .webPage:
            // Paragraphs all the way down, with a pale note box part way.
            pdf.setFillColor(CGColor(red: 1, green: 0.97, blue: 0.86, alpha: 1))
            pdf.fill(CGRect(x: 36, y: 1510, width: 540, height: 50))
            text("Note: readings before the survey use the old datum.", 50, 1530, size: 11, in: pdf)
            var y = 6360.0
            while y > 60 {
                if y.truncatingRemainder(dividingBy: 800) < 20 {
                    text("Section heading", 40, y, size: 18, face: "Helvetica-Bold", in: pdf)
                } else if !(1490...1580).contains(y) {
                    text("Tide gauges record water level every minute, and the record is filtered.", 40, y, size: 11, in: pdf)
                }
                y -= 20
            }
        case .photoGrid:
            // Twenty small photos, four to a row.
            for index in 0..<20 {
                let photo = try #require(CGContext(data: nil, width: 80, height: 80, bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
                let sky = try #require(CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                    colors: [NSColor(srgbRed: 0.24, green: 0.51, blue: 0.7, alpha: 1).cgColor,
                             NSColor(srgbRed: 0.83, green: 0.87, blue: 0.76, alpha: 1).cgColor] as CFArray, locations: nil))
                photo.drawLinearGradient(sky, start: CGPoint(x: 0, y: 80), end: .zero, options: [])
                pdf.draw(try #require(photo.makeImage()),
                         in: CGRect(x: 30 + 100 * Double(index % 4), y: 450 - 100 * Double(index / 4), width: 80, height: 80))
            }
        case .darkSlide, .colourSlide:
            let dark = page == .darkSlide
            pdf.setFillColor(dark ? CGColor(red: 0.08, green: 0.15, blue: 0.24, alpha: 1)
                                  : CGColor(red: 0.78, green: 0.88, blue: 0.85, alpha: 1))
            pdf.fill(bounds)
            text("Storm surge", 40, 246, size: 32, face: "Helvetica-Bold", colour: dark ? .white : .black, in: pdf)
            text("Separating the tidal signal from wind-driven water levels.", 40, 195, size: 15,
                 colour: dark ? .white : .black, in: pdf)
            pdf.setStrokeColor(CGColor(red: 0.24, green: 0.61, blue: 0.69, alpha: 1))
            pdf.setLineWidth(4)
            pdf.move(to: CGPoint(x: 40, y: 100))
            pdf.addQuadCurve(to: CGPoint(x: 520, y: 90), control: CGPoint(x: 290, y: 220))
            pdf.strokePath()
        }
        pdf.endPDFPage()
    }
    pdf.closePDF()
    return output as Data
}
