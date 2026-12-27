import AppKit
import os
import PDFKit
import SwiftUI
import Testing
@testable import Laer

@MainActor
@Suite(.serialized)
final class ReaderDarkLifecycleTests {
    private var documents: [LaerPDFDocument] = []

    /// Closing or detaching a dark PDF view must cancel queued page maps, zoom previews, visible
    /// rects and pending zoom preparation so no dark analysis runs after the view leaves its window.
    @Test(.timeLimit(.minutes(1))) func detachingDarkViewCancelsQueuedMapsAndZoomPreviews() async throws {
        let document = try #require(LaerPDFDocument(data: ReaderScanFixture.spreads(pages: 6)))
        documents.append(document)
        let pages = try (0..<document.pageCount).map { try #require(document.page(at: $0) as? LaerPDFPage) }

        let frame = CGRect(x: 0, y: 0, width: 700, height: 480)
        let view = LaerPDFView(frame: frame)
        view.displayMode = .singlePageContinuous
        view.autoScales = true
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        _ = try #require(ReaderPDFDarkRenderer.shared)
        view.setPageAppearance(.dark)

        ReaderPDFDarkRenderer.queue.suspend()
        ReaderZoomPreviews.queue.suspend()
        var resumed = false
        defer {
            if !resumed {
                ReaderPDFDarkRenderer.queue.resume()
                ReaderZoomPreviews.queue.resume()
            }
        }

        view.show(document)
        view.layoutSubtreeIfNeeded()
        // Detach the view before any queued map build or zoom preview raster starts.
        window.contentView = nil

        ReaderPDFDarkRenderer.queue.resume()
        ReaderZoomPreviews.queue.resume()
        resumed = true
        try await drain(ReaderPDFDarkRenderer.queue)
        try await drain(ReaderZoomPreviews.queue)

        let builtAfterDetach = pages.filter(\.holdsMap).count
        let remainingVisible = document.pageStyle.tiles.visibleRects.withLock { rects in
            pages.filter { rects[$0.tileToken] != nil }.count
        }
        let shownZoom = document.pageStyle.tiles.shownZoom.withLock { $0 }
        #expect(builtAfterDetach == 0, "Expected 0 maps built after detach, got \(builtAfterDetach)")
        #expect(remainingVisible == 0, "Expected 0 visible rects for detached document, got \(remainingVisible)")
        #expect(shownZoom == nil, "Expected shownZoom cleared when no visible pages remain")
    }

    /// Replacing the document in a dark PDF view must cancel queued map builds for the previous document.
    @Test(.timeLimit(.minutes(1))) func replacingDocumentCancelsPreviousDocumentMaps() async throws {
        let first = try #require(LaerPDFDocument(data: ReaderScanFixture.spreads(pages: 6)))
        let second = try #require(LaerPDFDocument(data: ReaderScanFixture.spreads(pages: 4)))
        documents.append(contentsOf: [first, second])
        let firstPages = try (0..<first.pageCount).map { try #require(first.page(at: $0) as? LaerPDFPage) }
        let secondPages = try (0..<second.pageCount).map { try #require(second.page(at: $0) as? LaerPDFPage) }

        let frame = CGRect(x: 0, y: 0, width: 700, height: 480)
        let view = LaerPDFView(frame: frame)
        view.displayMode = .singlePageContinuous
        view.autoScales = true
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        _ = try #require(ReaderPDFDarkRenderer.shared)
        view.setPageAppearance(.dark)

        ReaderPDFDarkRenderer.queue.suspend()
        var resumed = false
        defer { if !resumed { ReaderPDFDarkRenderer.queue.resume() } }

        view.show(first)
        view.show(second)

        ReaderPDFDarkRenderer.queue.resume()
        resumed = true
        try await drain(ReaderPDFDarkRenderer.queue)

        let builtForReplaced = firstPages.filter(\.holdsMap).count
        let builtForActive = secondPages.filter(\.holdsMap).count
        #expect(builtForReplaced == 0, "Expected 0 maps built for replaced document, got \(builtForReplaced)")
        #expect(builtForActive > 0, "Expected active document to build its maps")
    }

    /// Cancelling work stops scan detection without caching a bogus `false`, aborts in-flight tile
    /// draws without falling back to light CPU drawing, and still permits `originalColors` exports.
    @Test(.timeLimit(.minutes(1))) func cancelledDocumentStopsScanAndTileDrawWhileKeepingExports() async throws {
        let document = try #require(LaerPDFDocument(data: ReaderScanFixture.spreads(pages: 6)))
        documents.append(document)
        document.pageStyle.isDark = true
        let page = try #require(document.page(at: 0) as? LaerPDFPage)
        let cgDocument = try #require(document.documentRef)

        // Cooperative cancellation inside `decide` stops sampling and returns nil rather than false.
        var checks = 0
        let aborted = ReaderPDFScannedDocument.decide(cgDocument, isCancelled: {
            checks += 1
            return checks > 1
        })
        #expect(aborted == nil)
        #expect(checks == 2, "Expected scan decision to stop immediately on cancellation")

        // Cancelled `pageStyle` prevents `scanDecision` from running or caching `false`.
        document.pageStyle.cancelWork()
        #expect(document.scanDecision.resolve() == nil)
        #expect(!document.scanDecision.hasDecided)

        // An off-main PDFKit tile draw on a cancelled document must skip drawing entirely (neither
        // building a map nor falling back to light `super.draw` on the canvas).
        let sentinel: UInt8 = 0x5A
        let cancelledPixels = try await drawOffMain(page: page, fill: sentinel, originalColors: false)
        #expect(!page.holdsMap, "Cancelled draw must not build a dark map")
        #expect(cancelledPixels.allSatisfy { $0 == sentinel }, "Cancelled draw must not fall back to light drawing")

        // `pageImage` returns a non-nil placeholder on cancel so PDFKit's `PDFPageBackgroundManager`
        // does not retry in a tight spin loop, while still avoiding map builds.
        let placeholder = page.pageImage(of: NSSize(width: 200, height: 280), forBox: PDFDisplayBox.cropBox.rawValue, withOptions: nil)
        #expect(placeholder != nil)
        #expect(!page.holdsMap)

        // Exports/copies/prints (`originalColors`) still draw normally even if the viewer closed.
        let exportPixels = try await drawOffMain(page: page, fill: sentinel, originalColors: true)
        #expect(!exportPixels.allSatisfy { $0 == sentinel }, "Exports must still render under originalColors")

        // Resuming allows scan detection to complete accurately.
        document.pageStyle.resumeWork()
        let decided = document.scanDecision.resolve()
        #expect(decided != nil)
        #expect(document.scanDecision.hasDecided)
    }

    /// Detaching a view from its window cancels in-flight work while preserving its document;
    /// re-attaching it to a window resumes dark rendering cleanly.
    @Test(.timeLimit(.minutes(1))) func reattachingDetachedViewResumesDarkRendering() async throws {
        let document = try #require(LaerPDFDocument(data: ReaderScanFixture.spreads(pages: 4)))
        documents.append(document)
        let firstPage = try #require(document.page(at: 0) as? LaerPDFPage)

        let frame = CGRect(x: 0, y: 0, width: 700, height: 480)
        let view = LaerPDFView(frame: frame)
        view.displayMode = .singlePageContinuous
        view.autoScales = true
        let window1 = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        let window2 = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window1.isReleasedWhenClosed = false
        window2.isReleasedWhenClosed = false
        window1.contentView = view
        window1.orderBack(nil)
        defer {
            window1.orderOut(nil); window1.contentView = nil
            window2.orderOut(nil); window2.contentView = nil
        }

        _ = try #require(ReaderPDFDarkRenderer.shared)
        view.setPageAppearance(.dark)
        ReaderPDFDarkRenderer.queue.suspend()
        var resumed = false
        defer { if !resumed { ReaderPDFDarkRenderer.queue.resume() } }

        view.show(document)
        window1.contentView = nil
        #expect(view.isWorkCancelled)
        #expect(document.pageStyle.isWorkCancelled)
        #expect(view.document === document, "Detaching without permanent teardown must preserve document")

        ReaderPDFDarkRenderer.queue.resume()
        resumed = true
        try await drain(ReaderPDFDarkRenderer.queue)
        #expect(!firstPage.holdsMap)

        // Re-attach to a second window: work must resume and build dark page maps.
        window2.contentView = view
        window2.orderBack(nil)
        #expect(!view.isWorkCancelled)
        #expect(!document.pageStyle.isWorkCancelled)
        try await waitUntil("first page map builds after re-attach") { firstPage.holdsMap }
    }

    /// Closing one dark tab must cancel only that tab's work and tiles without disturbing another open dark tab.
    @Test(.timeLimit(.minutes(1))) func closingOneDarkTabLeavesAnotherOpenTabIntact() async throws {
        let docA = try #require(LaerPDFDocument(data: ReaderScanFixture.spreads(pages: 3)))
        let docB = try #require(LaerPDFDocument(data: ReaderScanFixture.spreads(pages: 3)))
        documents.append(contentsOf: [docA, docB])
        let pageA = try #require(docA.page(at: 0) as? LaerPDFPage)

        let frame = CGRect(x: 0, y: 0, width: 700, height: 480)
        let viewA = LaerPDFView(frame: frame)
        let viewB = LaerPDFView(frame: frame)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let container = NSView(frame: frame)
        container.addSubview(viewA)
        container.addSubview(viewB)
        window.contentView = container
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        _ = try #require(ReaderPDFDarkRenderer.shared)
        viewA.setPageAppearance(.dark)
        viewB.setPageAppearance(.dark)
        viewA.show(docA)
        viewB.show(docB)

        // Ensure Tab A's visible rect is registered alongside Tab B before closing Tab B.
        ReaderPDFDarkRenderer.setVisible([
            pageA.tileToken: ReaderPDFDarkRenderer.surface(of: pageA, box: .cropBox)
        ], in: docA.pageStyle.tiles)

        viewB.tearDown()

        #expect(docB.pageStyle.isWorkCancelled)
        #expect(viewB.document == nil)
        #expect(!docA.pageStyle.isWorkCancelled)
        #expect(viewA.document === docA)
        let tabAStillVisible = docA.pageStyle.tiles.visibleRects.withLock { $0[pageA.tileToken] != nil }
        #expect(tabAStillVisible, "Closing tab B must not clear tab A's visible rects")
    }

    /// Discarding one document's tiles leaves another's queued and running ones in the same store alone.
    @Test func discardingOneDocumentsTilesKeepsAnothersOnTheWay() throws {
        let store = ReaderPDFDarkRenderer.TileStore()
        let grid = ReaderPDFDarkRenderer.TileGrid(pixelsPerPoint: 2)
        func tiles() throws -> (LaerPDFDocument, [ReaderPDFDarkRenderer.TileKey]) {
            let document = try #require(LaerPDFDocument(data: ReaderScanFixture.spreads(pages: 2)))
            document.pageStyle.tiles = store
            documents.append(document)
            return (document, try (0..<2).map { index in
                let page = try #require(document.page(at: index) as? LaerPDFPage)
                let tile = grid.tile(column: 0, row: 0)
                return try #require(ReaderPDFDarkRenderer.TileKey(page: page, box: .cropBox, ctm: tile.ctm, clip: tile.clip))
            })
        }
        let (_, kept) = try tiles()
        let (closed, dropped) = try tiles()
        let (claimed, generation) = store.claim((kept + dropped).map { ($0, true) }, except: nil)
        #expect(claimed == Set(kept + dropped))
        #expect(store.start(kept[0], generation: generation))
        #expect(store.start(dropped[0], generation: generation))

        ReaderPDFDarkRenderer.discardTiles(for: closed)

        #expect(store.start(kept[1], generation: generation), "A queued tile of the other PDF is still rendered")
        #expect(!store.start(dropped[1], generation: generation))
        // The closed PDF is opened again: a tile begun before must not stand in for the one asked for since.
        let (again, _) = store.claim(dropped.map { ($0, true) }, except: nil)
        #expect(again == Set(dropped))
        for key in [kept[0], kept[1], dropped[0]] { store.finish(key, generation: generation, nil) }
        #expect(store.prepared == Set(kept))
    }

    /// First-in-process dark open must never touch `ReaderPDFDarkRenderer.shared` on the main thread
    /// while Metal pipelines are still compiling; background work starts off-main and finishes cleanly.
    @Test(.timeLimit(.minutes(1))) func firstDarkOpenDoesNotBlockMainThreadOnRendererInit() async throws {
        // Warm real Metal renderer first so the test gate can return it cleanly when released.
        let realRenderer = try #require(ReaderPDFDarkRenderer.realSharedForTesting)
        let gate = DispatchSemaphore(value: 0)
        let state = OSAllocatedUnfairLock(initialState: (ready: false, requestedOnMain: false, requestedOffMain: false))

        ReaderPDFDarkRenderer.setTestingHooks(
            availability: {
                state.withLock { $0.ready ? .ready(realRenderer) : .pending }
            },
            resolveShared: {
                if Thread.isMainThread {
                    state.withLock { $0.requestedOnMain = true }
                    return realRenderer
                }
                state.withLock { $0.requestedOffMain = true }
                _ = gate.wait(timeout: .now() + 10)
                return realRenderer
            }
        )
        defer {
            state.withLock { $0.ready = true }
            for _ in 0..<16 { gate.signal() }
            ReaderPDFDarkRenderer.setTestingHooks(availability: nil, resolveShared: nil)
        }

        let document = try #require(LaerPDFDocument(data: ReaderScanFixture.spreads(pages: 3)))
        documents.append(document)
        let page = try #require(document.page(at: 0) as? LaerPDFPage)
        let annotation = LaerPDFAnnotation(bounds: CGRect(x: 20, y: 20, width: 80, height: 24), forType: .freeText, withProperties: nil)
        page.addAnnotation(annotation)

        let frame = CGRect(x: 0, y: 0, width: 700, height: 480)
        let view = LaerPDFView(frame: frame)
        view.displayMode = .singlePageContinuous
        view.autoScales = true
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        // Opening dark and drawing a page & annotation on the main thread while Metal is `.pending`
        // must never touch `ReaderPDFDarkRenderer.shared` on the main thread.
        view.setPageAppearance(.dark)
        view.show(document)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
                                         space: space,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        page.draw(with: .cropBox, to: ctx)
        annotation.draw(with: .cropBox, in: ctx)
        let provisional = page.pageImage(of: NSSize(width: 200, height: 280), forBox: PDFDisplayBox.cropBox.rawValue, withOptions: nil)

        #expect(provisional != nil, "Provisional page image should return dark paper immediately while Metal is pending")
        #expect(!state.withLock { $0.requestedOnMain }, "Main thread must never block on ReaderPDFDarkRenderer.shared during first dark open")
        #expect(page.takeSkippedAnnotation(), "Annotation drawn on main while renderer is pending must defer until map is ready")

        // Background init/map work must have started off the main thread.
        try await waitUntil("off-main renderer init starts") { state.withLock { $0.requestedOffMain } }

        // Release the init gate: map build must complete and post `mapReady`.
        let notified = OSAllocatedUnfairLock(initialState: false)
        let observer = NotificationCenter.default.addObserver(forName: LaerPDFPage.mapReady, object: page, queue: .main) { _ in
            notified.withLock { $0 = true }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        state.withLock { $0.ready = true }
        for _ in 0..<16 { gate.signal() }

        try await waitUntil("page builds dark map once renderer finishes init") { page.holdsMap }
        try await waitUntil("mapReady posted on main thread") { notified.withLock { $0 } }
    }

    /// Metal can become ready, and another draw build the map, between an annotation's own look and its request for the
    /// map. The annotation drew nothing, so the reader still has to hear that the map is there.
    @Test(.timeLimit(.minutes(1))) func annotationSkippedJustAsTheMapArrivesIsDrawnAgain() async throws {
        let renderer = try #require(ReaderPDFDarkRenderer.realSharedForTesting)
        let document = try #require(LaerPDFDocument(data: ReaderScanFixture.spreads(pages: 1)))
        documents.append(document)
        document.pageStyle.isDark = true
        let page = try #require(document.page(at: 0) as? LaerPDFPage)
        let annotation = LaerPDFAnnotation(bounds: CGRect(x: 20, y: 20, width: 80, height: 24), forType: .freeText, withProperties: nil)
        page.addAnnotation(annotation)
        let built = await Task.detached { page.pageMap(for: .cropBox, renderer: renderer, wait: true) != nil }.value
        try #require(built)

        // Pending at the annotation's look, ready from then on.
        let looks = OSAllocatedUnfairLock(initialState: 0)
        ReaderPDFDarkRenderer.setTestingHooks(
            availability: { looks.withLock { $0 += 1; return $0 == 1 ? .pending : .ready(renderer) } }, resolveShared: nil)
        defer { ReaderPDFDarkRenderer.setTestingHooks(availability: nil, resolveShared: nil) }
        let notified = OSAllocatedUnfairLock(initialState: false)
        let observer = NotificationCenter.default.addObserver(forName: LaerPDFPage.mapReady, object: page, queue: .main) { _ in
            notified.withLock { $0 = true }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue))
        annotation.draw(with: .cropBox, in: context)
        #expect(page.takeSkippedAnnotation())
        try await waitUntil("the reader hears that the map is ready") { notified.withLock { $0 } }
    }

    /// Closing a file and opening it again before the reader redraws must show the file, with its dark pages.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func reopeningTheSameFileAtOnceShowsIt(closingTheWholeReader: Bool) async throws {
        try await withDarkReader { model, host in
            let files = try [makeFile(), makeFile()]
            defer { files.forEach { try? FileManager.default.removeItem(at: $0) } }
            let item = ViewerItem(id: "same", title: "Same.pdf", fileURL: files[0])
            if !closingTheWholeReader {
                model.viewerItem = ViewerItem(id: "other", title: "Other.pdf", fileURL: files[1])
            }
            model.viewerItem = item
            try await waitUntil("first open loads") { self.shownView(files[0], in: host)?.document != nil }

            if closingTheWholeReader { model.closeViewer() } else { model.closeTab(item) }
            model.viewerItem = item

            try await waitUntil("reopened file shows its pages") {
                guard let view = self.shownView(files[0], in: host) else { return false }
                return view.document?.pageCount == 4
            }
            let view = try #require(shownView(files[0], in: host))
            let page = try #require(view.document?.page(at: 0) as? LaerPDFPage)
            page.releaseMap()
            page.prepareMap(for: .cropBox)
            try await waitUntil("reopened file builds its map") { page.holdsMap }
        }
    }

    /// Hiding a tab only pauses its dark pages: the document stays, and the work goes on when the tab comes back.
    /// Closing the tab ends it.
    @Test(.timeLimit(.minutes(1))) func hidingATabStartsNoMoreDarkPagesAndClosingEndsThem() async throws {
        try await withDarkReader { model, host in
            let files = try [makeFile(), makeFile()]
            defer { files.forEach { try? FileManager.default.removeItem(at: $0) } }
            let items = files.enumerated().map { ViewerItem(id: "tab-\($0)", title: "Tab \($0).pdf", fileURL: $1) }
            model.viewerItem = items[0]
            try await waitUntil("first tab loads") { self.shownView(files[0], in: host)?.document != nil }
            let view = try #require(shownView(files[0], in: host))
            let document = try #require(view.document as? LaerPDFDocument)
            let page = try #require(document.page(at: 0) as? LaerPDFPage)
            try await waitUntil("first tab builds its map") { page.holdsMap }

            model.viewerItem = items[1]
            try await waitUntil("first tab hides") { view.isShelved }
            #expect(document.pageStyle.tiles.visibleRects.withLock { $0.isEmpty }, "A hidden tab has no pages to prepare")
            #expect(view.document === document)
            page.releaseMap()

            model.viewerItem = items[0]
            try await waitUntil("first tab comes back") { view.isInTab }
            #expect(shownView(files[0], in: host) === view)
            #expect(view.document === document)
            #expect(!document.pageStyle.isWorkCancelled)
            try await waitUntil("first tab builds its map again") { page.holdsMap }

            model.closeTab(items[0])
            try await waitUntil("the closed tab lets its document go") { view.document == nil }
            #expect(document.pageStyle.isWorkCancelled)
        }
    }

    /// A hidden tab's PDF view stays in the window, so its page maps still in the queue must be stopped apart from that:
    /// they would hold up the PDF being read and push out its maps. Back in its tab it asks for them again, and a page
    /// drawn without its map still hears when it is there, whether or not the queue got to it while the tab was hidden.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func hidingATabStopsItsQueuedMapsUntilItReturns(queueRunsWhileHidden: Bool) async throws {
        let document = try #require(LaerPDFDocument(data: ReaderScanFixture.spreads(pages: 6)))
        documents.append(document)
        // Prepared ahead, but not on screen, so PDFKit does not draw them itself.
        let ahead = try [2, 3].map { try #require(document.page(at: $0) as? LaerPDFPage) }

        let frame = CGRect(x: 0, y: 0, width: 700, height: 480)
        let view = LaerPDFView(frame: frame), shelf = HiddenPDFShelf(), content = NSView(frame: frame)
        view.displayMode = .singlePageContinuous
        view.autoScales = true
        view.shelf = shelf
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        content.addSubview(shelf)
        content.addSubview(view)
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        _ = try #require(ReaderPDFDarkRenderer.shared)
        view.setPageAppearance(.dark)
        ReaderPDFDarkRenderer.queue.suspend()
        var suspended = true
        defer { if suspended { ReaderPDFDarkRenderer.queue.resume() } }
        let redrawn = OSAllocatedUnfairLock(initialState: Set<UInt64>())
        let observer = NotificationCenter.default.addObserver(forName: LaerPDFPage.mapReady, object: nil, queue: .main) { note in
            guard let page = note.object as? LaerPDFPage else { return }
            redrawn.withLock { _ = $0.insert(page.tileToken) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        view.show(document)
        try drawOnMain(page: ahead[1])
        shelf.take(view)
        try #require(view.isShelved)
        if queueRunsWhileHidden {
            try drawOnMain(page: ahead[0])
            ReaderPDFDarkRenderer.queue.resume()
            suspended = false
            try await drain(ReaderPDFDarkRenderer.queue)
            #expect(ahead.filter(\.holdsMap).isEmpty, "A hidden tab went on preparing its pages")
            // PDFKit finishes the tiles it began, and keeps them for when the tab returns.
            let tile = try await drawOffMain(page: try #require(document.page(at: 0) as? LaerPDFPage), fill: 0x5A, originalColors: false)
            #expect(!tile.allSatisfy { $0 == 0x5A }, "A tile finished after the tab was hidden is blank")
        }

        view.show(in: content)
        if suspended {
            ReaderPDFDarkRenderer.queue.resume()
            suspended = false
        }
        try await waitUntil("the returned tab prepares its pages") { ahead.allSatisfy(\.holdsMap) }
        try await waitUntil("the pages drawn without their maps are asked to redraw") {
            let heard = redrawn.withLock { $0 }
            return heard.contains(ahead[1].tileToken) && (!queueRunsWhileHidden || heard.contains(ahead[0].tileToken))
        }
    }

    /// A reader put back while a page map from before it left is still building must still redraw its page.
    @Test(.timeLimit(.minutes(1))) func pageDrawnAgainDuringAStoppedMapBuildStillGetsItsMap() async throws {
        let document = try #require(LaerPDFDocument(data: ReaderScanFixture.spreads(pages: 2)))
        documents.append(document)
        document.pageStyle.isDark = true
        let page = try #require(document.page(at: 0) as? LaerPDFPage)
        _ = try #require(ReaderPDFDarkRenderer.shared)

        let started = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let oldDraw = Task {
            try await LaerPDFPage.$mapBuildStartedForTesting.withValue({
                started.withLock { $0 = true }
                _ = release.wait(timeout: .now() + 20)
            }) { try await drawOffMain(page: page, fill: 0, originalColors: false, inheritsTaskLocals: true) }
        }
        try await waitUntil("old map build starts") { started.withLock { $0 } }

        // What leaving the window and coming back does to the document.
        document.pageStyle.cancelWork()
        document.pageStyle.resumeWork()

        let redraws = OSAllocatedUnfairLock(initialState: 0)
        let observer = NotificationCenter.default.addObserver(forName: LaerPDFPage.mapReady, object: page, queue: .main) { _ in
            redraws.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue))
        page.draw(with: .cropBox, to: context)

        release.signal()
        _ = try await oldDraw.value
        try await waitUntil("the page is asked to redraw") { redraws.withLock { $0 } > 0 }
        #expect(page.holdsMap)
    }

    /// Light pages are drawn by PDFKit alone, so a tile or page image it finishes after the tab is hidden must hold the
    /// page. PDFKit keeps the result, and nothing asks for light pages again when the tab comes back.
    @Test(.timeLimit(.minutes(1))) func lightPageDrawnWhileItsTabIsHiddenIsNotBlank() async throws {
        let document = try #require(LaerPDFDocument(data: ReaderScanFixture.spreads(pages: 2)))
        documents.append(document)
        let page = try #require(document.page(at: 0) as? LaerPDFPage)
        let size = NSSize(width: 200, height: 280)
        func image() throws -> Data {
            let image = try #require(page.pageImage(of: size, forBox: PDFDisplayBox.cropBox.rawValue, withOptions: nil))
            return try #require(image.tiffRepresentation)
        }
        let shownTile = try await drawOffMain(page: page, fill: 0x5A, originalColors: false)
        let shownImage = try image()

        document.pageStyle.cancelWork()

        #expect(try await drawOffMain(page: page, fill: 0x5A, originalColors: false) == shownTile)
        #expect(try image() == shownImage)
    }

    /// Dark, light and dark again while a map build that saw the light stage is still ending: the page drawn since must
    /// get its own build, as the ending one has no map to give.
    @Test(.timeLimit(.minutes(1))) func pageDrawnDarkAgainWhileAStoppedBuildEndsStillGetsItsMap() async throws {
        let document = try #require(LaerPDFDocument(data: ReaderScanFixture.spreads(pages: 2)))
        documents.append(document)
        document.pageStyle.isDark = true
        let page = try #require(document.page(at: 0) as? LaerPDFPage)
        _ = try #require(ReaderPDFDarkRenderer.shared)

        let style = document.pageStyle
        let stopped = OSAllocatedUnfairLock(initialState: false)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let oldDraw = Task.detached {
            try await LaerPDFPage.$mapBuildStartedForTesting.withValue({ style.isDark = false }) {
                try await LaerPDFPage.$mapBuildEndingForTesting.withValue({
                    stopped.withLock { $0 = true }
                    _ = release.wait(timeout: .now() + 20)
                }) { try await self.drawInPlace(page: page) }
            }
        }
        try await waitUntil("the build stops for light pages") { stopped.withLock { $0 } }

        style.isDark = true
        let redraws = OSAllocatedUnfairLock(initialState: 0)
        let observer = NotificationCenter.default.addObserver(forName: LaerPDFPage.mapReady, object: page, queue: .main) { _ in
            redraws.withLock { $0 += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue))
        page.draw(with: .cropBox, to: context)

        release.signal()
        try await oldDraw.value
        try await waitUntil("the page is asked to redraw") { redraws.withLock { $0 } > 0 }
        #expect(page.holdsMap)
    }

    /// The reader slides out with its pages on it. Its document goes only once it has left the window.
    @Test(.timeLimit(.minutes(1))) func closingTheReaderKeepsItsDocumentUntilItHasSlidOut() async throws {
        try await withDarkReader(inSplit: true) { model, host in
            let file = try makeFile()
            defer { try? FileManager.default.removeItem(at: file) }
            model.viewerItem = ViewerItem(id: "slide", title: "Slide.pdf", fileURL: file)
            try await waitUntil("the file loads") { self.shownView(file, in: host)?.document != nil }
            let view = try #require(shownView(file, in: host))
            let document = try #require(view.document as? LaerPDFDocument)

            withAnimation(.linear(duration: 0.5)) { model.closeViewer() }
            host.layoutSubtreeIfNeeded()
            #expect(view.window != nil, "The reader should still be sliding out")
            var blank = false
            try await waitUntil("the reader leaves the window") {
                host.layoutSubtreeIfNeeded()
                if view.window == nil { return true }
                if view.document !== document || document.pageStyle.isWorkCancelled { blank = true }
                return false
            }
            #expect(!blank, "The reader lost its document while still on screen")
            try await waitUntil("the closed document is let go") { view.document == nil }
            #expect(document.pageStyle.isWorkCancelled)
        }
    }

    // MARK: Helpers

    /// PDFKit asks a page for its size while it makes it, before the page has its document, and keeps the answer. Pages first
    /// met off the main thread once came out as US Letter, cut off at the top.
    @Test func aFileOpenedInTheBackgroundKeepsItsPageSizes() async throws {
        let size = CGRect(x: 0, y: 0, width: 300, height: 900)
        let data = NSMutableData()
        var box = size
        let consumer = try #require(CGDataConsumer(data: data))
        let pdf = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        for _ in 0..<3 { pdf.beginPDFPage(nil); pdf.endPDFPage() }
        pdf.closePDF()
        let bytes = data as Data
        struct Opened: @unchecked Sendable { let document: LaerPDFDocument, copy: PDFPage, saved: PDFDocument }
        let opened = try #require(await Task.detached { () -> Opened? in
            guard let document = LaerPDFDocument(data: bytes), let copy = document.page(at: 1)?.copy() as? PDFPage,
                  let saved = document.dataRepresentation().flatMap(PDFDocument.init(data:)) else { return nil }
            return Opened(document: document, copy: copy, saved: saved)
        }.value)
        for box in [PDFDisplayBox.mediaBox, .cropBox] {
            for index in 0..<3 {
                #expect(opened.document.page(at: index)?.bounds(for: box) == size, "page \(index)")
                #expect(opened.saved.page(at: index)?.bounds(for: box) == size, "page \(index) of the saved file")
            }
            #expect(opened.copy.bounds(for: box) == size)
        }
    }

    private func drawOnMain(page: LaerPDFPage) throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue))
        page.draw(with: .cropBox, to: context)
    }

    private nonisolated func drawInPlace(page: LaerPDFPage) async throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue))
        page.draw(with: .cropBox, to: context)
    }

    private func makeFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(component: "lifecycle-\(UUID()).pdf")
        try ReaderScanFixture.spreads(pages: 4).write(to: url)
        return url
    }

    /// The PDF view of a file, once it is in the reader.
    private func shownView(_ url: URL, in host: NSView) -> LaerPDFView? {
        host.layoutSubtreeIfNeeded()
        guard let view = PDFControllers.controller(for: url)?.view, view.isDescendant(of: host) else { return nil }
        return view
    }

    private func withDarkReader(inSplit: Bool = false, _ body: (AppModel, NSView) async throws -> Void) async throws {
        try await withTestModel { model in
            let (preferences, suite) = try makeTestDefaults("ReaderDarkLifecycle")
            defer { discardTestDefaults(preferences, suite: suite) }
            preferences.set(ReaderPageAppearance.dark.rawValue, forKey: ReaderPageAppearance.key)
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 760, height: 560), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            let sweep = ReaderSweepLayout(windowWidth: 760, sidebarWidth: 0, preferredReaderWidth: nil, progress: 0)
            let reader = inSplit
                ? AnyView(ViewerSplit(sweep: sweep) { Color.clear })
                : AnyView(FileViewerHost(onToggleFull: {}))
            let host = NSHostingView(rootView: reader
                .environment(model)
                .defaultAppStorage(preferences))
            window.contentView = host
            window.orderBack(nil)
            defer {
                model.closeViewer()
                window.orderOut(nil)
                window.contentView = nil
            }
            try await body(model, host)
        }
    }

    private func drawOffMain(page: LaerPDFPage, fill: UInt8, originalColors: Bool,
                             inheritsTaskLocals: Bool = false) async throws -> [UInt8] {
        let started = inheritsTaskLocals ? LaerPDFPage.mapBuildStartedForTesting : nil
        return try await Task.detached { try LaerPDFPage.$mapBuildStartedForTesting.withValue(started) {
            let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            let side = 64
            let context = try #require(CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            ))
            let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            memset(data, Int32(fill), side * side * 4)
            if originalColors {
                ReaderPDFPageStyle.originalColors { page.draw(with: .cropBox, to: context) }
            } else {
                page.draw(with: .cropBox, to: context)
            }
            return [UInt8](UnsafeBufferPointer(start: data, count: side * side * 4))
        } }.value
    }

    private func drain(_ queue: DispatchQueue, timeoutSeconds: Double = 10) async throws {
        let done = OSAllocatedUnfairLock(initialState: false)
        queue.async(flags: .barrier) { done.withLock { $0 = true } }
        let deadline = ContinuousClock.now + .seconds(timeoutSeconds)
        while !done.withLock({ $0 }) {
            if ContinuousClock.now >= deadline {
                Issue.record("Timed out draining \(queue.label)")
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func waitUntil(_ description: String, timeoutSeconds: Double = 10,
                           condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(timeoutSeconds)
        while !condition() {
            if ContinuousClock.now >= deadline {
                Issue.record("Timed out waiting for: \(description)")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
