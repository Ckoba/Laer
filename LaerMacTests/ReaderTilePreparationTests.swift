import AppKit
import PDFKit
import Testing
@testable import Laer

/// Dark tiles and page maps made ready before PDFKit asks for them.
@MainActor
@Suite(.serialized)
final class ReaderTilePreparationTests {
    /// Pages hold their document weakly.
    private var documents: [PDFDocument] = []
    /// Other suites show readers meanwhile, which take from the memory all readers share. They also hold the main thread, for
    /// longer than a tile waits in the app, and a tile gone before a test looked for it never came back (29 Dec 2026).
    private let tiles = ReaderPDFDarkRenderer.TileStore(sharing: .init(), lifetime: .infinity)
    private typealias Grid = ReaderPDFDarkRenderer.TileGrid
    private typealias Key = ReaderPDFDarkRenderer.TileKey

    /// PDFKit asks for tiles page by page, one at a time, so after a pinch one page turned sharp before the next and a
    /// tile here and there stayed blurred. Every page on screen has its tiles started at once instead.
    @Test(.timeLimit(.minutes(1))) func aNewZoomPreparesTheTilesOfEveryPageOnScreen() async throws {
        let pages = try book(pages: 2)
        // The bottom of the first page and the top of the second.
        let width = ReaderScanFixture.size.width, height = ReaderScanFixture.size.height
        show([pages[0].tileToken: CGRect(x: 0, y: 0, width: width, height: 200),
                                          pages[1].tileToken: CGRect(x: 0, y: height - 200, width: width, height: 200)])
        ReaderPDFDarkRenderer.setZoom(pixelsPerPoint: 3.1, box: .cropBox, in: tiles)
        let grid = Grid(pixelsPerPoint: 3.1)
        // The page is 2611 by 1845 pixels at this zoom: three columns, two rows.
        let wanted = try [(pages[0], 0), (pages[1], 1)].flatMap { page, row in
            try (0..<3).map { column in
                let tile = grid.tile(column: column, row: row)
                return try #require(Key(page: page, box: .cropBox, ctm: tile.ctm, clip: tile.clip))
            }
        }
        while !tiles.prepared.isSuperset(of: wanted) { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// A tile prepared beside others is the one PDFKit would have been given on its own: same page, place and pixels.
    @Test(.timeLimit(.minutes(1)), arguments: [0, 90]) func aPreparedTileIsTheTilePDFKitWouldGet(rotation: Int) async throws {
        let pages = try book(pages: 1)
        let page = pages[0]
        page.setBounds(CGRect(x: 30, y: 20, width: 760, height: 540), for: .cropBox)
        page.rotation = rotation
        let grid = Grid(pixelsPerPoint: 2.3), tile = grid.tile(column: 0, row: 0)
        let key = try #require(Key(page: page, box: .cropBox, ctm: tile.ctm, clip: tile.clip))
        show([:])
        tiles.removeAll { _ in true }
        let alone = try await draw(page, tile)
        #expect(Set(alone).count > 20)

        tiles.removeAll { _ in true }
        show([page.tileToken: ReaderPDFDarkRenderer.surface(of: page, box: .cropBox)])
        ReaderPDFDarkRenderer.setZoom(pixelsPerPoint: 1.7, box: .cropBox, in: tiles)
        ReaderPDFDarkRenderer.setZoom(pixelsPerPoint: 2.3, box: .cropBox, in: tiles)
        while !tiles.prepared.contains(key) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try await draw(page, tile) == alone)
        #expect(!tiles.prepared.contains(key), "The prepared tile was not the one drawn")
    }

    /// PDFKit goes on asking for tiles of a zoom the fingers have left. Those are put together from the tiles of the zoom
    /// they ended at, so the page is sharp straight away: the same words in the same places, with no bare paper.
    @Test(.timeLimit(.minutes(1)), arguments: [0, 90]) func aTileOfAPassedZoomShowsTheSharpPageInPlace(rotation: Int) async throws {
        let page = try book(pages: 1)[0]
        page.rotation = rotation
        let shown = Grid(pixelsPerPoint: 3.05), passed = Grid(pixelsPerPoint: 3.21).tile(column: 0, row: 0)
        show([:])
        tiles.removeAll { _ in true }
        let rendered = try await draw(page, passed)

        show([page.tileToken: ReaderPDFDarkRenderer.surface(of: page, box: .cropBox)])
        ReaderPDFDarkRenderer.setZoom(pixelsPerPoint: 1.7, box: .cropBox, in: tiles)
        ReaderPDFDarkRenderer.setZoom(pixelsPerPoint: 3.05, box: .cropBox, in: tiles)
        let wanted = try [(0, 0), (1, 0), (0, 1), (1, 1)].map { column, row in
            let tile = shown.tile(column: column, row: row)
            return try #require(Key(page: page, box: .cropBox, ctm: tile.ctm, clip: tile.clip))
        }
        while !tiles.prepared.isSuperset(of: wanted) { try await Task.sleep(for: .milliseconds(5)) }
        // PDFKit has been seen to ask for tiles at the zoom the reader shows.
        _ = try await draw(page, shown.tile(column: 2, row: 0))
        let assembled = try await draw(page, passed)
        #expect(assembled != rendered, "The tile was rendered again")
        #expect(tiles.prepared.isSuperset(of: wanted), "PDFKit still needs the prepared tiles")
        func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
            Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.count)
        }
        // Two pixels out of place, the same text would differ far more.
        let moved = Array(rendered.dropFirst(8)) + rendered.prefix(8)
        #expect(difference(assembled, rendered) < difference(moved, rendered) / 2)
    }

    /// PDFKit works the zoom out in its own steps, so its figure can round the other way. Taken for a passed zoom, the
    /// tile would be a slightly soft copy of the page for as long as it is shown.
    @Test func aRoundingDifferenceIsNotAnotherZoom() throws {
        let page = try book(pages: 1)[0], shown: CGFloat = 2.34565
        func isShown(_ scale: CGFloat) throws -> Bool {
            let tile = Grid(pixelsPerPoint: scale).tile(column: 0, row: 0)
            return try #require(Key(page: page, box: .cropBox, ctm: tile.ctm, clip: tile.clip)).isAtZoom(shown)
        }
        #expect(try isShown(shown) && isShown(shown - 1e-7) && isShown(shown + 1e-7))
        #expect(try !isShown(shown * 1.002) && !isShown(shown / 1.002))
    }

    /// PDFKit asks for the tiles of some zooms, such as 2.05485 pixels to a point, under a figure that rounds the other
    /// way. They were not recognised as the ones prepared, and every tile on screen was drawn a second time, one by one.
    @Test(.timeLimit(.minutes(1))) func aZoomRoundedTheOtherWayStillGetsItsPreparedTile() async throws {
        let page = try book(pages: 1)[0], shown: CGFloat = 2.05485
        func key(_ place: (ctm: CGAffineTransform, clip: CGRect)) -> Key? { Key(page: page, box: .cropBox, ctm: place.ctm, clip: place.clip) }
        let prepared = try #require(key(Grid(pixelsPerPoint: shown).tile(column: 0, row: 0)))
        let asked = try #require([shown - 1e-7, shown + 1e-7].map { Grid(pixelsPerPoint: $0).tile(column: 0, row: 0) }.first { key($0) != prepared })
        let renderer = try #require(ReaderPDFDarkRenderer.shared)
        // Built first, so nothing slow comes between preparing the tile and asking for it.
        try #require(await Task.detached { page.pageMap(for: .cropBox, renderer: renderer, wait: true) != nil }.value)

        // The prepared tile is plain red, so what is drawn tells whether it was used.
        let red = try canvas(1026)
        red.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        red.fill(CGRect(x: 0, y: 0, width: 1026, height: 1026))
        let place = asked.clip.applying(asked.ctm).standardized
        let marked = ReaderPDFDarkRenderer.Tile(image: try #require(red.makeImage()), pixels: place, ctm: asked.ctm)
        tiles.shownZoom.withLock { $0 = (shown, .cropBox) }
        let (_, generation) = tiles.claim([(prepared, true)], except: nil)
        tiles.finish(prepared, generation: generation, marked)

        let drawn = try await draw(page, asked)
        let middle = (513 * 1026 + 513) * 4
        #expect(Array(drawn[middle..<middle + 4]) == [0, 0, 255, 255], "The prepared tile was left behind and drawn again")
    }

    /// A tile that could not be drawn took the place of drawn ones, and was not tried again.
    @Test func aTileThatFailedLeavesRoomAndCanBePreparedAgain() throws {
        let page = try book(pages: 1)[0], limit = ReaderPDFDarkRenderer.TileStore.Budget.limit
        let keys = try (0...limit).map { column in
            let tile = Grid(pixelsPerPoint: 2).tile(column: column, row: 0)
            return try #require(Key(page: page, box: .cropBox, ctm: tile.ctm, clip: tile.clip))
        }
        let wanted = keys.map { (key: $0, onScreen: true) }
        let (_, generation) = tiles.claim(wanted, except: nil)
        tiles.finish(keys[0], generation: generation, try blankTile())
        for key in keys.dropFirst() { tiles.finish(key, generation: generation, nil) }
        #expect(tiles.prepared == [keys[0]])
        #expect(tiles.claim(wanted, except: nil).0 == Set(keys.dropFirst()))
    }

    /// The zoom shown for one page box says nothing of the tiles of another.
    @Test(.timeLimit(.minutes(1))) func aZoomShownForAnotherBoxPreparesNoTiles() async throws {
        let page = try book(pages: 1)[0], asked = Grid(pixelsPerPoint: 2.3)
        show([page.tileToken: ReaderPDFDarkRenderer.surface(of: page, box: .cropBox)])
        tiles.shownZoom.withLock { $0 = (3.1, .mediaBox) }
        _ = try await draw(page, asked.tile(column: 0, row: 0))
        while tiles.prepared.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(tiles.prepared.allSatisfy { $0.isAtZoom(2.3) })
    }

    /// Two dark PDFs side by side each keep their prepared tiles, within one limit on memory for both.
    @Test func aBusyReaderLeavesAnotherReadersTilesAlone() throws {
        #expect(ReaderPDFPageStyle().tiles !== ReaderPDFPageStyle().tiles)
        let budget = ReaderPDFDarkRenderer.TileStore.Budget()
        func fill(_ count: Int) throws -> (ReaderPDFDarkRenderer.TileStore, Set<Key>) {
            let page = try book(pages: 1)[0], store = ReaderPDFDarkRenderer.TileStore(sharing: budget, lifetime: .infinity)
            let keys = try (0..<count).map { column in
                let tile = Grid(pixelsPerPoint: 2).tile(column: column, row: 0)
                return try #require(Key(page: page, box: .cropBox, ctm: tile.ctm, clip: tile.clip))
            }
            let (_, generation) = store.claim(keys.map { ($0, true) }, except: nil)
            for key in keys { store.finish(key, generation: generation, try blankTile()) }
            return (store, Set(keys))
        }
        let (quiet, kept) = try fill(6)
        let (busy, _) = try fill(ReaderPDFDarkRenderer.TileStore.Budget.limit * 2)
        #expect(quiet.prepared == kept)
        #expect(quiet.prepared.count + busy.prepared.count == ReaderPDFDarkRenderer.TileStore.Budget.limit)
    }

    /// Tiles are drawn several at a time through Core Graphics. That must put down what PDFKit's own drawing does.
    @Test(arguments: [0, 90, 180, 270]) func tileContentMatchesPDFKitsDrawing(rotation: Int) throws {
        let pages = try book(pages: 1)
        let page = pages[0]
        page.setBounds(CGRect(x: 30, y: 20, width: 760, height: 540), for: .cropBox)
        page.rotation = rotation
        func bytes(_ draw: (CGContext) -> Void) throws -> [UInt8] {
            let context = try canvas(1100)
            context.scaleBy(x: 1.3, y: 1.3)
            draw(context)
            return try pixels(context)
        }
        #expect(try bytes { page.drawLightTile(with: .cropBox, to: $0) } == bytes { page.drawLight(with: .cropBox, to: $0) })
    }

    /// A fast scroll caught up with the pages whose maps were ready, and every page after that was bare dark paper.
    @Test(.timeLimit(.minutes(1))) func pagesFurtherAlongAreAnalysedBeforeTheyScrollIn() async throws {
        let pages = try book(pages: 14)
        let frame = CGRect(x: 0, y: 0, width: 700, height: 480)
        let view = LaerPDFView(frame: frame)
        let window = unshownWindow(view, frame.width, frame.height, .borderless)
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        view.displayMode = .singlePageContinuous
        view.autoScales = true
        view.setPageAppearance(.dark)
        view.show(try #require(documents.last))
        view.go(to: pages[4])
        while !pages[8].holdsMap { try await Task.sleep(for: .milliseconds(10)) }
    }

    /// Every open file has a reader, and one of them can look over its pages again while another is the one being read.
    /// Its zoom then passed for the other's, whose sharp tiles were taken for outdated ones and made up from soft copies.
    @Test func aReaderBehindAnotherLeavesTheShownZoomAlone() throws {
        let frame = CGRect(x: 0, y: 0, width: 700, height: 480)
        var windows: [NSWindow] = []
        defer { windows.forEach { $0.contentView = nil } }
        let readers = try [CGFloat(0.8), 1.7].map { scale in
            _ = try book(pages: 3)
            let view = LaerPDFView(frame: frame)
            let window = unshownWindow(view, frame.width, frame.height, .borderless)
            windows.append(window)
            view.displayMode = .singlePageContinuous
            view.setPageAppearance(.dark)
            view.show(try #require(documents.last))
            view.scaleFactor = scale
            return view
        }
        @MainActor func shownZoom() -> CGFloat? {
            (readers[1].document as? LaerPDFDocument)?.pageStyle.tiles.shownZoom.withLock { $0?.pixels }
        }
        let clip = try #require(readers[1].documentScrollView?.contentView)
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: clip.bounds.minY + 40))
        let shown = try #require(shownZoom())
        #expect(abs(shown - readers[1].scaleFactor * windows[1].backingScaleFactor) < 0.001)
        readers[0].layoutDocumentView()
        #expect(shownZoom() == shown)
    }

    /// Drawn enlarged for its small text, the picture of a large slide passed the renderer's limit and came out as bare paper.
    @Test(.timeLimit(.minutes(1))) func aLargePageShrunkALittleStillGetsItsPicture() async throws {
        let size = CGSize(width: 1920, height: 1080)
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        let consumer = try #require(CGDataConsumer(data: data))
        let pdf = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        pdf.setFillColor(gray: 0, alpha: 1)
        for line in 0..<20 { pdf.fill(CGRect(x: 100, y: 60 + 48 * line, width: 1200, height: 20)) }
        pdf.endPDFPage()
        pdf.closePDF()
        let document = try #require(LaerPDFDocument(data: data as Data))
        documents.append(document)
        document.pageStyle.isDark = true
        document.pageStyle.tiles = tiles
        document.pageStyle.pixelsPerPoint = 2
        let slide = try #require(document.page(at: 0) as? LaerPDFPage), renderer = try #require(ReaderPDFDarkRenderer.shared)
        _ = await Task.detached { slide.pageMap(for: .cropBox, renderer: renderer, wait: true) != nil }.value
        let context = try canvas(2880)
        context.scaleBy(x: 1.5, y: 1.5)
        nonisolated(unsafe) let target = context
        let drew = await Task.detached { renderer.draw(slide, box: .cropBox, in: target, light: { slide.drawLightTile(with: .cropBox, to: $0) }) }.value
        #expect(drew, "The page was not drawn dark")
    }

    private func show(_ rects: [UInt64: CGRect]) { tiles.visibleRects.withLock { $0 = rects } }

    private func book(pages: Int) throws -> [LaerPDFPage] {
        let document = try #require(LaerPDFDocument(data: ReaderScanFixture.spreads(pages: pages)))
        documents.append(document)
        document.pageStyle.isDark = true
        document.pageStyle.tiles = tiles
        return try (0..<pages).map { try #require(document.page(at: $0) as? LaerPDFPage) }
    }

    /// Draws one tile the way PDFKit does: off the main thread, into a bitmap of the tile's own size.
    private func draw(_ page: LaerPDFPage, _ tile: (ctm: CGAffineTransform, clip: CGRect)) async throws -> [UInt8] {
        let context = try canvas(1026)
        context.concatenate(tile.ctm)
        context.clip(to: tile.clip)
        nonisolated(unsafe) let target = context
        await Task.detached { page.draw(with: .cropBox, to: target) }.value
        return try pixels(context)
    }

    private func blankTile() throws -> ReaderPDFDarkRenderer.Tile {
        .init(image: try #require(canvas(1).makeImage()), pixels: CGRect(x: 0, y: 0, width: 1, height: 1), ctm: .identity)
    }

    private func canvas(_ side: Int) throws -> CGContext {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return context
    }

    private func pixels(_ context: CGContext) throws -> [UInt8] {
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        return [UInt8](UnsafeBufferPointer(start: data, count: context.bytesPerRow * context.height))
    }
}
