import AppKit
import Dispatch
import PDFKit
import SwiftUI
import Testing
@testable import Laer

@MainActor
struct ReaderFindTests {
    @Test func nativePageFindHighlightsInReadingOrderAndWraps() throws {
        let first = NSTextView(usingTextLayoutManager: false)
        first.string = "🌊 Tide and tide"
        let second = NSTextView(usingTextLayoutManager: false)
        second.string = "The evening tide"
        let find = PageTextFind()
        find.updateSection(second, order: [1])
        find.updateSection(first, order: [0])
        find.open()
        find.search("tide")

        let tokens = NewUITokens(scheme: .light)
        func ink(in view: NSTextView, at index: Int) -> NSColor? {
            view.layoutManager?.temporaryAttribute(.backgroundColor, atCharacterIndex: index, effectiveRange: nil) as? NSColor
        }
        #expect(find.countText == "1 of 3")
        #expect(ink(in: first, at: 3) == NSColor(tokens.findCurrentMatch))
        #expect(ink(in: second, at: 12) == NSColor(tokens.findMatch))
        find.step(.previous)
        #expect(find.countText == "3 of 3")
        #expect(ink(in: first, at: 3) == NSColor(tokens.findMatch))
        #expect(ink(in: second, at: 12) == NSColor(tokens.findCurrentMatch))
        find.step(.next)
        #expect(find.countText == "1 of 3")
        find.close()
        #expect(ink(in: first, at: 3) == nil)
        #expect(ink(in: second, at: 12) == nil)
    }

    @Test func searchesPDFAndWrapsInBothDirections() async throws {
        let document = try #require(PDFDocument(data: readerFindFixture()))
        let find = ReaderFind()
        find.open(in: document)
        find.search("tide", in: document)
        try await finish(find)

        #expect(find.matches.compactMap(\.string) == ["Tide", "tide", "tide"])
        #expect(find.countText == "1 of 3")
        find.step(.previous)
        #expect(find.countText == "3 of 3")
        let selection = try #require(find.currentMatch)
        #expect(selection.pages.first === document.page(at: 1))
        find.step(.next)
        #expect(find.countText == "1 of 3")
        find.step(.next)
        #expect(find.countText == "2 of 3")
    }

    /// The fixture has "tide" on each of its pages.
    @Test func findStartsFromThePageOnScreen() async throws {
        let document = try #require(PDFDocument(data: readerFindFixture(pages: 6)))
        func page(_ find: ReaderFind) throws -> Int {
            document.index(for: try #require(find.currentMatch?.pages.first))
        }
        let find = ReaderFind()
        find.open(in: document, from: 3)
        find.search("ti", in: document, from: 3)
        try await finish(find)
        #expect(try page(find) == 3)
        find.step(.previous)
        #expect(try page(find) == 2)
        // More typing goes on from the match shown.
        find.search("tide", in: document, from: 2)
        try await finish(find)
        #expect(try page(find) == 2)

        // Nothing further on: the search goes round to the top.
        find.search("Page 1:", in: document, from: 5)
        try await finish(find)
        #expect(try page(find) == 0)
    }

    /// Reports nothing by itself, so a test decides which matches arrive and when the search ends.
    private final class SilentDocument: PDFDocument {
        override func beginFindString(_ string: String, withOptions options: NSString.CompareOptions = []) {}
    }

    /// Holds Find's pause between batches until the test asks for the next batch.
    @MainActor
    private final class BatchClock {
        private var waiting: CheckedContinuation<Void, Never>?
        private var settled: CheckedContinuation<Void, Never>?
        private var ticks = 0

        var isWaiting: Bool { waiting != nil }

        func pause() async {
            await withCheckedContinuation {
                waiting = $0
                settle()
            }
        }

        /// Ends the pause, and returns once `batches` has taken its batch and paused again, or has ended.
        func tick(_ batches: Task<Void, Never>) async {
            if waiting == nil { await withCheckedContinuation { settled = $0 } }
            waiting?.resume()
            waiting = nil
            ticks += 1
            let tick = ticks
            Task {
                await batches.value
                if tick == ticks { settle() }
            }
            await withCheckedContinuation { settled = $0 }
        }

        private func settle() {
            settled?.resume()
            settled = nil
        }
    }

    @Test func aLongSearchGrowsItsCountEveryBatchAndItsHighlightsEverMoreRarely() async throws {
        let document = try #require(SilentDocument(data: readerFindFixture(pages: 40)))
        let all = document.findString("e", withOptions: .caseInsensitive)
        try #require(all.count > 200)
        let clock = BatchClock()
        let find = ReaderFind(pause: { _ in await clock.pause() })
        find.open(in: document)
        find.search("e", in: document)
        let generation = find.generation
        find.receiveMatch(all[0], generation: generation)
        #expect(find.countText == "1 of 1", "The first match should show at once")
        let batches = try #require(find.batchTask)

        // The batches after which the page view was sent the list.
        var published = [0], sent = 1, batch = 0
        while sent < all.count {
            for match in all[sent..<min(sent + 5, all.count)] {
                find.receiveMatch(match, generation: generation)
                sent += 1
            }
            let before = find.highlightPublications
            await clock.tick(batches)
            batch += 1
            #expect(find.countText == "1 of \(sent)", "The count should grow with every batch")
            if find.highlightPublications > before { published.append(batch) }
        }
        #expect(find.isSearching)
        try #require(batch >= 40 && published.count > 2)
        let gaps = zip(published.dropFirst(), published).map { $0 - $1 }
        #expect(gaps == gaps.sorted() && gaps[0] < gaps[gaps.count - 1], "Highlights should become rarer: \(gaps)")
        #expect(published.count <= 8, "The page view was sent the list after batches \(published) of \(batch)")
        #expect(find.matchingPages == Set(0..<40))
        #expect(find.pageLookups <= 40, "Looked up \(find.pageLookups) pages for \(all.count) matches on 40 pages")

        find.receiveEnd(generation: generation)
        #expect(find.matches == all)
        #expect(find.highlighted.count == all.count)
        await clock.tick(batches)
        #expect(!clock.isWaiting, "Batches went on after the search ended")
    }

    @Test func aSearchFromALaterPageMarksItsFirstMatchThereWhileItRuns() async throws {
        let document = try #require(SilentDocument(data: readerFindFixture(pages: 40)))
        let all = document.findString("e", withOptions: .caseInsensitive)
        let later = try #require(all.firstIndex { $0.pages.first === document.page(at: 25) })
        let find = ReaderFind()
        find.open(in: document, from: 25)
        find.search("e", in: document, from: 25)
        for match in all[..<later] { find.receiveMatch(match, generation: find.generation) }
        await waitUntil { find.matches.count == later }
        #expect(find.currentIndex == nil)

        for match in all[later...] { find.receiveMatch(match, generation: find.generation) }
        await waitUntil { find.currentIndex != nil }
        #expect(find.isSearching)
        #expect(find.currentIndex == later)
        #expect(find.highlighted.count > later, "The page view was not given the match it should mark")
    }

    @Test func steppingDuringASearchReachesMatchesThatJustArrived() throws {
        let document = try #require(SilentDocument(data: readerFindFixture(pages: 6)))
        let all = document.findString("tide", withOptions: .caseInsensitive)
        let find = ReaderFind()
        find.open(in: document)
        find.search("tide", in: document)
        for match in all.prefix(4) { find.receiveMatch(match, generation: find.generation) }
        find.step(.previous)
        #expect(find.countText == "4 of 4")
        #expect(find.highlighted.count == 4, "The page view was not given the match it should mark")
        for match in all.dropFirst(4) { find.receiveMatch(match, generation: find.generation) }
        find.step(.next)
        #expect(find.countText == "5 of 6")
        find.receiveEnd(generation: find.generation)
        #expect(find.countText == "5 of 6")
    }

    /// Matches wait for the next batch, and must go with the search they came from.
    @Test(arguments: [false, true])
    func aBatchStillWaitingIsDroppedWithItsSearch(closing: Bool) async throws {
        let document = try #require(SilentDocument(data: readerFindFixture(pages: 6)))
        let all = document.findString("tide", withOptions: .caseInsensitive)
        let clock = BatchClock()
        let find = ReaderFind(pause: { _ in await clock.pause() })
        find.open(in: document)
        find.search("tide", in: document)
        for match in all { find.receiveMatch(match, generation: find.generation) }
        #expect(find.matches.count == 1)
        try #require(find.arrived.count == 5, "No matches were waiting when the search was cancelled")
        let batches = try #require(find.batchTask)

        if closing { find.close() } else { find.search("evening", in: document) }
        // The batch they were waiting for comes due after the cancel.
        await clock.tick(batches)
        #expect(!clock.isWaiting, "The cancelled search still takes batches")
        #expect(find.arrived.isEmpty && find.matches.isEmpty && find.highlighted.isEmpty && find.matchingPages.isEmpty)
    }

    @Test func findMarksEachMatchingPageOnceAndClearsOnQueryChange() async throws {
        let document = try #require(PDFDocument(data: readerFindFixture()))
        let find = ReaderFind()
        find.open(in: document)
        find.search("tide", in: document)
        try await finish(find)

        #expect(find.matchingPages == [0, 1])
        find.search("quartz", in: document)
        #expect(find.matchingPages.isEmpty)
        try await finish(find)
        #expect(find.matchingPages.isEmpty)
        find.search("evening", in: document)
        try await finish(find)
        #expect(find.matchingPages == [1])
        find.close()
        #expect(find.matchingPages.isEmpty)
    }

    /// "No results" in a scan told the student that the word is not in it.
    @Test func aDocumentWithoutTextSaysThatInsteadOfNoResults() async throws {
        let scan = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: scan) }
        try ReaderScanFixture.spreads(pages: 3).write(to: scan)
        let document = try #require(PDFDocument(url: scan))
        let find = ReaderFind()
        find.open(in: document)
        find.search("tide", in: document)
        try await finish(find)
        // Until the pages have been read, neither is known.
        #expect(find.countText != "No results")
        await waitUntil { find.countText != nil }
        #expect(find.countText == "No searchable text")
        find.search("tides", in: document)
        try await finish(find)
        #expect(find.countText == "No searchable text")
    }

    /// Text on a later page is enough, as in a scan with a printed cover or notes.
    @Test func aDocumentWithTextOnOnePageStillSaysNoResults() async throws {
        let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try pdf(size: CGSize(width: 400, height: 300), pages: 4, words: [(page: 3, text: "Harbour", down: 60)]).write(to: url)
        let document = try #require(PDFDocument(url: url))
        let find = ReaderFind()
        find.open(in: document)
        find.search("tide", in: document)
        try await finish(find)
        await waitUntil { find.countText != nil }
        #expect(find.countText == "No results")
    }

    /// macOS can recognise a scan's text while Find is open: the word is then looked for in it.
    @Test func textAddedToAScanIsSearched() async throws {
        let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try ReaderScanFixture.spreads(pages: 2).write(to: url)
        let document = try #require(PDFDocument(url: url))
        let find = ReaderFind()
        find.open(in: document)
        find.search("tide", in: document)
        await waitUntil { find.countText != nil }
        try #require(find.countText == "No searchable text")
        let words = try #require(PDFDocument(data: pdf(size: CGSize(width: 400, height: 300), pages: 1, words: [(page: 0, text: "The tide", down: 60)])))
        let page = try #require(words.page(at: 0))
        document.insert(page, at: 0)
        ReaderPDFScanText.adding(to: page) {}
        await waitUntil { find.countText == "1 of 1" }
        #expect(find.countText == "1 of 1")
    }

    /// A scan's pages get their text one by one. "No results" about the first ones must not stand once a later page has
    /// the word, whether Find was opened before or after the first page was read.
    @Test(arguments: [false, true]) func eachPageOfAScanIsSearchedOnceItHasText(openedAfterFirstPage: Bool) async throws {
        let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        try ReaderScanFixture.spreads(pages: 2).write(to: url)
        let document = try #require(PDFDocument(url: url))
        var sources: [PDFDocument] = []
        @MainActor func addPage(_ text: String, at index: Int) throws {
            let words = try #require(PDFDocument(data: pdf(size: CGSize(width: 400, height: 300), pages: 1, words: [(page: 0, text: text, down: 60)])))
            sources.append(words)
            let page = try #require(words.page(at: 0))
            document.insert(page, at: index)
            ReaderPDFScanText.adding(to: page) {}
        }
        let find = ReaderFind()
        if !openedAfterFirstPage {
            find.open(in: document)
            find.search("tide", in: document)
            await waitUntil { find.countText != nil }
            try #require(find.countText == "No searchable text")
        }
        try addPage("The harbour", at: 0)
        await waitUntil { ReaderPDFScanText.documentsWithAddedText.contains(document) }
        if openedAfterFirstPage {
            find.open(in: document)
            find.search("tide", in: document)
        }
        await waitUntil { find.countText == "No results" }
        try #require(find.countText == "No results")

        try addPage("The tide", at: 1)
        await waitUntil { find.countText == "1 of 1" }
        #expect(find.countText == "1 of 1")
        #expect(find.currentPage == 1)
    }

    @Test func replacingQueryAndClosingClearMatches() async throws {
        let document = try #require(PDFDocument(data: readerFindFixture()))
        let find = ReaderFind()
        find.open(in: document)
        find.search("tide", in: document)
        find.search("quartz", in: document)
        try await finish(find)
        #expect(find.matches.isEmpty)
        #expect(find.countText == "No results")

        find.search("tide", in: document)
        try await finish(find)
        find.close()
        #expect(find.matches.isEmpty)
        #expect(find.currentMatch == nil)
        #expect(find.countText == nil)
        #expect(find.query == "tide")

        // Reopening repeats the last query at once; only typing waits for a pause.
        find.open(in: document)
        #expect(document.isFinding)
        try await finish(find)
        #expect(find.countText == "1 of 3")

        find.search("", in: document)
        #expect(find.matches.isEmpty)
        #expect(find.countText == nil)
    }

    @Test func findStaysOpenAcrossReloadAndClosesOnTabSwitch() async throws {
        try await withTestModel { model in
            let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
            try readerFindFixture().write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }

            let item = ViewerItem(id: "reader-reload", title: "Estuary field notes.pdf", fileURL: url)
            model.reader.item = item
            let find = ReaderFind()
            find.open(in: nil)
            find.search("tide", in: nil)

            let bounds = CGRect(x: 0, y: 0, width: 680, height: 760)
            let host = NSHostingView(rootView: FileViewerHost(find: find).environment(model))
            let window = unshownWindow(host, bounds.width, bounds.height, .borderless, deferred: true)
            defer { window.contentView = nil }

            @MainActor func waitUntil(_ condition: () -> Bool) async throws {
                try #require(try await host.layOut(200, every: 10, until: condition()), "Reader state did not settle")
            }

            @MainActor func findField(in view: NSView) -> NSTextField? {
                if let field = view as? NSTextField, field.stringValue == "tide" { return field }
                return view.subviews.lazy.compactMap { findField(in: $0) }.first
            }

            try await waitUntil { find.countText == "1 of 3" }
            let field = try #require(findField(in: host))

            var reloading = item
            reloading.fileURL = nil
            model.reader.item = reloading
            try await waitUntil { find.matches.isEmpty }
            #expect(find.isOpen)
            #expect(findField(in: host) === field)
            #expect(find.query == "tide")

            model.reader.item = item
            try await waitUntil { find.countText == "1 of 3" }
            #expect(findField(in: host) === field)

            model.reader.item = ViewerItem(id: "reader-other", title: "Other.pdf", fileURL: url)
            try await waitUntil { !find.isOpen }
            #expect(findField(in: host) == nil)
        }
    }

    /// Rotating redraws the pages but changes no text, so it must not start the search again.
    @Test func rotatingKeepsTheMatchFindWasOn() async throws {
        try await withTestModel { model in
            let url = try writeFindFixturePDF(pages: 12)
            defer { try? FileManager.default.removeItem(at: url) }
            let (preferences, suite) = try makeTestDefaults("LaerFindRotation")
            defer { discardTestDefaults(preferences, suite: suite) }

            model.reader.item = ViewerItem(id: "find-rotation-\(UUID())", title: "Estuary.pdf", fileURL: url)
            let find = ReaderFind()
            find.open(in: nil)
            find.search("tide", in: nil)
            let updates = RotationUpdates()
            let host = NSHostingView(rootView: FileViewerHost(find: find)
                .background { RotationWatch(updates: updates) }
                .environment(model).defaultAppStorage(preferences))
            let window = unshownWindow(host, 680, 760, .borderless, deferred: true)
            defer { window.contentView = nil }
            await waitUntil {
                host.layoutSubtreeIfNeeded()
                return find.countText == "1 of 12"
            }
            let controller = try #require(PDFControllers.controller(for: url))
            defer { controller.resetRotation() }
            updates.controller = controller
            @MainActor func rotationReachedTheReader() async {
                await waitUntil {
                    host.layoutSubtreeIfNeeded()
                    return updates.delivered == controller.revision
                }
            }
            await rotationReachedTheReader()

            for _ in 0..<6 { find.step(.next) }
            await waitUntil {
                host.layoutSubtreeIfNeeded()
                return controller.pageIndex == 6
            }
            let match = try #require(find.currentMatch)
            let search = find.generation

            let turns: [(String, () -> Void)] = [
                ("the page", { controller.rotate(pages: controller.view.currentPage.map { [$0] }, by: 90) }),
                ("every page", { controller.rotate(pages: nil, by: 90) }),
                ("reset", { controller.resetRotation() })
            ]
            for (name, turn) in turns {
                let revision = controller.revision
                turn()
                #expect(controller.revision > revision, "\(name) rotated nothing")
                await rotationReachedTheReader()
                try #require(updates.delivered == controller.revision, "\(name) never reached the reader")
                #expect(find.generation == search, "\(name) started the search again")
                #expect(find.countText == "7 of 12", "\(name)")
                #expect(find.currentMatch === match, "\(name)")
                #expect(controller.pageIndex == 6, "\(name) left the page of the match")
            }
        }
    }

    @Test func onlyTheCurrentSearchGenerationUpdatesState() async throws {
        let document = try #require(PDFDocument(data: readerFindFixture()))
        let selection = try #require(document.findString("tide", withOptions: .caseInsensitive).first)
        let find = ReaderFind()
        find.open(in: document)
        find.search("tide", in: document)
        let earlier = find.generation
        find.search("quartz", in: document)
        #expect(find.generation != earlier)

        find.receiveMatch(selection, generation: earlier)
        find.receiveEnd(generation: earlier)
        #expect(find.isSearching)
        #expect(find.matches.isEmpty)
        #expect(find.countText == nil)

        find.receiveMatch(selection, generation: find.generation)
        #expect(find.isSearching)
        #expect(find.countText == "1 of 1")
        find.receiveEnd(generation: find.generation)
        #expect(!find.isSearching)
    }

    /// A long search reaches every page. That the count shows while it still runs is
    /// `onlyTheCurrentSearchGenerationUpdatesState`; polling a live PDFKit search for it raced the search's end.
    @Test func aLongSearchFindsEveryMatch() async throws {
        let document = try #require(PDFDocument(data: readerFindFixture(pages: 400)))
        let find = ReaderFind()
        find.open(in: document)
        find.search("tide", in: document)

        try await finish(find)
        #expect(find.matches.count == 400)
        #expect(find.countText == "1 of 400")
    }

    // MARK: In the reader

    @MainActor private struct Reader {
        let host: NSView, controller: PDFController, view: LaerPDFView, find: ReaderFind

        /// How far below the reader's top the current match is.
        func distanceFromTop() throws -> CGFloat {
            let match = try #require(find.currentMatch), page = try #require(match.pages.first)
            let rect = host.convert(view.convert(match.bounds(for: page), from: page), from: view)
            return host.isFlipped ? rect.minY : host.bounds.height - rect.maxY
        }

        var marksOnScreen: [CGRect] {
            view.currentFindMark.superview === view ? view.currentFindMark.rects.filter { $0.intersects(view.bounds) } : []
        }

        /// Until the reader has shown what Find found.
        func shown(_ count: String?) async throws {
            await waitUntil { host.layoutSubtreeIfNeeded(); return !find.isSearching && find.countText == count }
            try #require(find.countText == count)
            try await pass()
        }

        /// One update of the reader's views, and the page view's own work after it.
        func pass() async throws {
            try await host.layOut(5, every: 5)
        }

        /// Types in the Find bar's field.
        func type(_ text: String) async throws {
            var field: NSTextField?
            await waitUntil { host.layoutSubtreeIfNeeded(); field = host.views(NSTextField.self).first { $0.isEditable }; return field != nil }
            let query = try #require(field)
            query.stringValue = text
            NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: query)
            query.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: query))
        }

    }

    /// PDFKit lists the pages in view only in a window that is on screen, so this one is, all but see-through.
    /// With `preview` the reader opens on that one-page stand-in, and the file arrives once `opened` is through.
    private func withReader(_ pdf: Data, size: CGSize, preview: Data? = nil, opened: (NSView) async throws -> Void = { _ in },
                            _ body: (Reader) async throws -> Void) async throws {
        let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
        try pdf.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        try await withTestModel { model in
            let (preferences, suite) = try makeTestDefaults("LaerReaderFind")
            defer { discardTestDefaults(preferences, suite: suite) }
            var item = ViewerItem(id: "find-\(UUID())", title: "Example.pdf", fileURL: preview == nil ? url : nil)
            item.firstPDFPage = preview
            model.reader.item = item
            let find = ReaderFind()
            let host = NSHostingView(rootView: FileViewerHost(find: find).environment(model).defaultAppStorage(preferences))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0.02
            window.ignoresMouseEvents = true
            window.contentView = host
            window.orderBack(nil)
            defer { window.contentView = nil; window.close() }
            try await opened(host)
            item.fileURL = url
            if model.reader.item != item { model.reader.item = item }
            await waitUntil {
                host.layoutSubtreeIfNeeded()
                return (PDFControllers.controller(for: url)?.pageCount ?? 0) > 1
            }
            let controller = try #require(PDFControllers.controller(for: url))
            let reader = Reader(host: host, controller: controller, view: controller.view, find: find)
            await waitUntil { host.layoutSubtreeIfNeeded(); return !reader.view.visiblePages.isEmpty }
            let listed = reader.view.visiblePages.count
            try #require(listed > 0, "PDFKit never listed a page in view")
            try await reader.pass()
            try await body(reader)
        }
    }

    /// `words`: a page (from 0), what it says, and how far down the page.
    private func pdf(size: CGSize, pages: Int, words: [(page: Int, text: String, down: CGFloat)]) -> Data {
        let output = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        let context = CGContext(consumer: CGDataConsumer(data: output)!, mediaBox: &box, nil)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for page in 0..<pages {
            context.beginPDFPage(nil)
            for word in words where word.page == page {
                (word.text as NSString).draw(at: CGPoint(x: 42, y: size.height - word.down),
                                             withAttributes: [.font: NSFont.systemFont(ofSize: 16), .foregroundColor: NSColor.black])
            }
            context.endPDFPage()
        }
        NSGraphicsContext.restoreGraphicsState()
        context.closePDF()
        return output as Data
    }

    /// A search result marks every word typed. The text the search read may break its lines elsewhere, as an Office file's does.
    @Test(arguments: ["marginal rate of transformation", "marginal rate of\ntransformation"])
    func aSearchResultMarksItsWholePhraseAcrossLines(phrase: String) {
        let data = pdf(size: CGSize(width: 540, height: 760), pages: 2, words: [
            (page: 1, text: "The marginal cost of a firm.", down: 60),
            (page: 1, text: "The marginal rate", down: 90), (page: 1, text: "of transformation.", down: 110),
        ])
        let controller = PDFController(fileId: "phrase")
        controller.view.document = PDFDocument(data: data)
        controller.showSearchMatch(phrase, onPage: 1)
        let marked = controller.view.highlightedSelections?.first?.string?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(marked == "marginal rate of transformation")
    }

    /// The finished PDF of slides or a text converted just now replaces the pages shown meanwhile. Find kept the old
    /// document and sent the view to a page that is not in it: no word was marked, and until the file was opened again new
    /// highlights, the page it was left on and the fit to the width were lost (QA, 29 Dec 2026).
    @Test func findInAFileConvertedJustNowSearchesThePagesOnScreen() async throws {
        let source = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).docx")
        let filler = String(repeating: "Some words about the tides at the coast. ", count: 90)
        let text = NSAttributedString(string: (1...40).map { "Part \($0). " + filler }.joined(separator: "The lighthouse stands here.\n"),
                                      attributes: [.font: NSFont.systemFont(ofSize: 14)])
        try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
            .write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        try await withTestModel { model in
            let item = ViewerItem(id: "converted-\(UUID())", title: "Example.docx", fileURL: source)
            defer { model.office.invalidate(item.id) }
            model.reader.item = item
            let find = ReaderFind()
            let host = NSHostingView(rootView: FileViewerHost(find: find).environment(model))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 780), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0.02
            window.ignoresMouseEvents = true
            window.contentView = host
            window.orderBack(nil)
            defer { window.contentView = nil; window.close() }
            @MainActor func shown() -> PDFDocument? { host.views(LaerPDFView.self).first?.document }
            await waitUntil { host.layoutSubtreeIfNeeded(); return shown() is OfficePreviewDocument }
            try #require(shown() is OfficePreviewDocument, "the pages did not show while they arrived")
            await waitUntil { host.layoutSubtreeIfNeeded(); return shown()?.documentURL != nil }
            let pdf = try #require(shown()?.documentURL, "the finished file never came")
            let controller = try #require(PDFControllers.controller(for: pdf))
            try await host.layOut(5, every: 5)

            let reader = Reader(host: host, controller: controller, view: controller.view, find: find)
            find.open(in: shown())
            try await host.layOut(5, every: 5)
            try await reader.type("lighthouse")
            try await reader.shown("1 of 39")
            #expect(find.currentMatch?.pages.first?.document === shown())
            #expect(!reader.marksOnScreen.isEmpty, "the word is not marked")
            #expect(controller.view.currentPage != nil && controller.pageIndex > 0, "the view has no page of its own")
        }
    }

    /// The bar covered a match that landed under it, and most jumps left the match without its mark.
    @Test(arguments: [CGSize(width: 720, height: 405), CGSize(width: 540, height: 760)], [374, 700] as [CGFloat])
    func everyMatchIsMarkedClearOfTheFindBar(page: CGSize, width: CGFloat) async throws {
        // Far apart and at different heights, the first page's top line among them.
        let places: [(Int, CGFloat)] = [(0, 24), (4, 0.5), (9, 40), (13, 0.95), (18, 60), (23, 0.3), (28, 30), (33, 0.8)]
            .map { ($0.0, $0.1 <= 1 ? $0.1 * page.height : $0.1) }
        let words = places.map { (page: $0.0, text: "Here is the lighthouse.", down: $0.1) }
        try await withReader(pdf(size: page, pages: 36, words: words), size: CGSize(width: width, height: 780)) { reader in
            reader.find.open(in: reader.view.document)
            reader.find.search("lighthouse", in: reader.view.document)
            try await reader.shown("1 of 8")
            let barBottom = ReaderChrome.findTop + ReaderChrome.findHeight
            var unmarked: [String] = [], covered: [String] = []
            for step in 0..<16 {
                if step > 0 { reader.find.step(step < 9 ? .next : .previous) }
                try await reader.pass()
                let name = "\(reader.find.countText ?? "-")"
                if reader.marksOnScreen.isEmpty { unmarked.append(name) }
                let top = try reader.distanceFromTop()
                #expect(top < reader.host.bounds.height, "\(name) is not on screen")
                if top < barBottom { covered.append("\(name) at \(Int(top))") }
            }
            #expect(unmarked.isEmpty, "no mark: \(unmarked)")
            #expect(covered.isEmpty, "under the bar, which ends at \(barBottom): \(covered)")
        }
    }

    /// Typing "quxz" went to a page with "qu" and stayed there, though the word is nowhere. Without continuous
    /// scrolling, going back takes a page turn too.
    @Test(arguments: [false, true], [PDFDisplayMode.singlePageContinuous, .singlePage, .twoUp])
    func aWordThatIsNowhereLeavesThePageWhereTheSearchBegan(stepped: Bool, mode: PDFDisplayMode) async throws {
        let words = (0..<12).map { (page: $0, text: $0 == 1 ? "The quay at dawn." : "Slide \($0): tide and shore.", down: CGFloat(200)) }
        try await withReader(pdf(size: CGSize(width: 720, height: 405), pages: 12, words: words), size: CGSize(width: 600, height: 500)) { reader in
            reader.view.displayMode = mode
            reader.controller.go(toPage: 8)
            try await reader.pass()
            let barButton = try #require(AccessibilityTree.identified("viewer.find", in: reader.host))
            _ = barButton.accessibilityPerformPress?()
            if stepped {
                // The match stepped to is where the search goes on from.
                try await reader.type("tide")
                try await reader.shown("8 of 11")
                reader.host.window?.makeFirstResponder(nil)
                let next = try #require(AccessibilityTree.first(in: reader.host) { AccessibilityTree.label(of: $0) == "Next match" })
                _ = next.accessibilityPerformPress?()
                try await reader.shown("9 of 11")
            }
            let view = reader.view
            let start = try #require(view.topPlace), page = try #require(view.document).index(for: start.page)
            for text in ["q", "qu"] {
                try await reader.type(text)
                await waitUntil { reader.find.query == text }
                try await reader.shown("1 of 1")
                #expect(!view.isShowing(page: page), "the shorter word never left the page, so this proves nothing")
            }
            try await reader.type("quxz")
            await waitUntil { reader.find.query == "quxz" }
            try await reader.shown("No results")
            // Measured on the page it began on: the top of a spread is as near to its one page as to the other.
            let top = try #require(view.topPlace)
            let end = view.convert(view.convert(top.point, from: top.page), to: start.page)
            #expect(view.isShowing(page: page), "page \(page), where it began, is not shown")
            #expect(abs(end.y - start.point.y) < 2, "began at \(start.point), ended at \(end) on page \(page)")
        }
    }

    /// Stepping to the word's only match did nothing once it had been scrolled away from.
    @Test func steppingToTheOnlyMatchBringsItBack() async throws {
        let words = (0..<12).map { (page: $0, text: $0 == 1 ? "The quay at dawn." : "Slide \($0): tide and shore.", down: CGFloat(200)) }
        try await withReader(pdf(size: CGSize(width: 720, height: 405), pages: 12, words: words), size: CGSize(width: 600, height: 500)) { reader in
            let barButton = try #require(AccessibilityTree.identified("viewer.find", in: reader.host))
            _ = barButton.accessibilityPerformPress?()
            try await reader.type("quay")
            try await reader.shown("1 of 1")
            #expect(reader.view.isShowing(page: 1))
            reader.controller.go(toPage: 8)
            try await reader.pass()
            try #require(!reader.view.isShowing(page: 1))
            let next = try #require(AccessibilityTree.first(in: reader.host) { AccessibilityTree.label(of: $0) == "Next match" })
            _ = next.accessibilityPerformPress?()
            try await reader.pass()
            #expect(reader.view.isShowing(page: 1))
        }
    }

    /// Find opened on the one-page stand-in of a download kept searching only that page once the file was there.
    @Test func findOpenedBeforeTheDownloadEndsSearchesTheWholeFile() async throws {
        let size = CGSize(width: 720, height: 405)
        let words = (0..<8).map { (page: $0, text: $0 == 4 ? "Here is the lighthouse." : "Slide \($0): tide.", down: CGFloat(200)) }
        try await withReader(
            pdf(size: size, pages: 8, words: words), size: CGSize(width: 600, height: 500),
            preview: pdf(size: size, pages: 1, words: [words[0]]),
            opened: { host in
                await waitUntil {
                    host.layoutSubtreeIfNeeded()
                    return AccessibilityTree.identified("viewer.find", in: host) != nil
                }
                let button = try #require(AccessibilityTree.identified("viewer.find", in: host))
                _ = button.accessibilityPerformPress?()
            }
        ) { reader in
            try #require(reader.find.isOpen)
            let start = try #require(reader.view.topPlace?.point.y)
            try await reader.type("light")
            await waitUntil { reader.find.query == "light" }
            try await reader.shown("1 of 1")
            #expect(reader.find.currentPage == 4)
            #expect(!reader.marksOnScreen.isEmpty)
            try await reader.type("lightning")
            await waitUntil { reader.find.query == "lightning" }
            try await reader.shown("No results")
            #expect(reader.view.currentPage === reader.view.document?.page(at: 0))
            #expect(abs(try #require(reader.view.topPlace?.point.y) - start) < 2)
        }
    }

    /// Each page in view has its marks and no other page does: with the pages side by side and only the left ones in
    /// view, and with one page or spread shown at a time.
    @Test(arguments: [PDFDisplayMode.twoUpContinuous, .singlePage, .twoUp])
    func exactlyThePagesInViewAreMarked(mode: PDFDisplayMode) async throws {
        let words = (0..<8).map { (page: $0, text: "Here is the lighthouse.", down: CGFloat(60)) }
        try await withReader(pdf(size: CGSize(width: 720, height: 405), pages: 8, words: words), size: CGSize(width: 600, height: 700)) { reader in
            let view = reader.view
            view.displayMode = mode
            if mode == .twoUpContinuous {
                view.autoScales = false
                view.scaleFactor = 0.85
            }
            try await reader.pass()
            reader.find.open(in: view.document)
            reader.find.search("lighthouse", in: view.document)
            try await reader.shown("1 of 8")
            if mode == .twoUpContinuous, let page = view.document?.page(at: 0) {
                view.scroll(to: CGPoint(x: 0, y: 405), on: page, x: -1000)
                try await reader.pass()
            }
            let shown: [Int] = mode == .singlePage ? [0] : mode == .twoUp ? [0, 1] : Array(0..<8)
            let expected = shown.filter { index in
                guard let match = reader.find.matches.first(where: { $0.pages.first === view.document?.page(at: index) }),
                      let page = match.pages.first else { return false }
                return view.convert(match.bounds(for: page), from: page).intersects(view.bounds)
            }
            if mode == .twoUpContinuous { #expect(expected.count > 1 && expected.allSatisfy { $0 % 2 == 0 }, "\(expected) proves nothing") }
            let marks = reader.marksOnScreen + view.findMarks.rects.filter { $0.intersects(view.bounds) }
            #expect(marks.count == expected.count, "pages \(expected) show the word; marks at \(marks)")
        }
    }

    private func finish(_ find: ReaderFind) async throws {
        for _ in 0..<200 where find.isSearching {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(!find.isSearching)
    }
}

@MainActor
@Observable
private final class RotationUpdates {
    var controller: PDFController?
    /// The last controller revision that has been through the reader's views.
    @ObservationIgnored var delivered: Int?
}

/// Passes a rotation on in the two steps that would restart Find: the panel sees the controller change and tells the
/// reader, and the reader's own update then searches again. Once it is through here, a restart has happened too.
private struct RotationWatch: View {
    let updates: RotationUpdates

    var body: some View {
        if let controller = updates.controller { Relay(updates: updates, controller: controller) }
    }

    private struct Relay: View {
        let updates: RotationUpdates
        @ObservedObject var controller: PDFController
        @State private var told: Int?

        var body: some View {
            Color.clear
                .onChange(of: controller.revision, initial: true) { told = controller.revision }
                .onChange(of: told) { updates.delivered = told }
        }
    }
}

/// The fixture written to a new temporary `.pdf`; the caller removes it.
@MainActor
func writeFindFixturePDF(pages: Int? = nil, landscape: Bool = false, slideCitations: [String] = []) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(component: "\(UUID()).pdf")
    try readerFindFixture(pages: pages, landscape: landscape, slideCitations: slideCitations).write(to: url)
    return url
}

@MainActor
func readerFindFixture(pages: Int? = nil, landscape: Bool = false, slideCitations: [String] = []) -> Data {
    let output = NSMutableData()
    var bounds = CGRect(x: 0, y: 0, width: landscape ? 720 : 540, height: landscape ? 405 : 680)
    let consumer = CGDataConsumer(data: output)!
    let context = CGContext(consumer: consumer, mediaBox: &bounds, nil)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)

    func line(_ text: String, y: CGFloat, font: NSFont) {
        (text as NSString).draw(at: CGPoint(x: 42, y: y), withAttributes: [.font: font, .foregroundColor: NSColor.black])
    }
    let body = NSFont(name: "Times New Roman", size: 15) ?? .systemFont(ofSize: 15)

    if let pages {
        for number in 1...pages {
            context.beginPDFPage(nil)
            if landscape {
                line("Coastal survey", y: 280, font: .boldSystemFont(ofSize: 32))
                line("Slide \(number): the tide table for the estuary.", y: 230, font: body)
                if number == 1 {
                    for (index, citation) in slideCitations.enumerated() {
                        line(citation, y: 195 - CGFloat(index) * 24, font: body)
                    }
                }
            } else {
                line("Page \(number): the tide table for the estuary.", y: 520, font: body)
            }
            context.endPDFPage()
        }
        NSGraphicsContext.restoreGraphicsState()
        context.closePDF()
        return output as Data
    }

    context.beginPDFPage(nil)
    line("Estuary field notes", y: 579, font: .boldSystemFont(ofSize: 25))
    line("Tide measurements began at dawn, before the first crossing.", y: 520, font: body)
    line("We returned at low tide to compare the marks on the rocks.", y: 494, font: body)
    line("The remaining samples were collected from the shaded pools.", y: 468, font: body)
    context.endPDFPage()

    context.beginPDFPage(nil)
    line("The evening tide reached the lower trail.", y: 520, font: body)
    context.endPDFPage()

    NSGraphicsContext.restoreGraphicsState()
    context.closePDF()
    return output as Data
}
