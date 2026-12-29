import AppKit
import PDFKit
import Testing
@testable import Laer

@MainActor
struct ReaderMarkupTests {
    /// The page view places the marks as it is laid out, and AppKit lays a view out again when observed state it read
    /// there changes. A placement that changed any asked for the next one, until AppKit ended Laer.
    @Test func placingMarksDoesNotAskForAnotherLayout() async throws {
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appending(component: "reading.pdf")
        let document = PDFDocument()
        document.insert(PDFPage(), at: 0)
        #expect(document.write(to: source))
        let store = ReaderMarkupStore(accountDirectory: root, fileID: "reading")
        var seeded = try ReaderMarkup(store: store)
        try seeded.add([.highlight(page: 0, lines: [CGRect(x: 42, y: 520, width: 120, height: 14)], color: .yellow),
                        .note(page: 0, at: CGPoint(x: 60, y: 400), text: "A note")])

        let controller = PDFController(fileId: UUID().uuidString)
        let window = unshownWindow(controller.view, 540, 680, [])
        defer { window.contentView = nil }
        await controller.load(source)
        controller.markup.attach(source: source, store: store)
        controller.view.layoutSubtreeIfNeeded()

        var changes = 0
        withObservationTracking { controller.markup.layoutMarks() } onChange: { MainActor.assumeIsolated { changes += 1 } }
        let overlays = controller.view.subviews.compactMap { $0 as? PDFFindMarkOverlay }
        #expect(overlays.contains { !$0.rects.isEmpty }, "The highlight should be in view")
        controller.markup.layoutMarks()
        #expect(changes == 0)
    }

    @Test func storesMarksByAccountAndFileAcrossDownloads() throws {
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let account = root.appending(component: "first")
        let mark = ReaderMark.note(page: 0, at: CGPoint(x: 30, y: 80), text: "Check the sample size.")
        let store = ReaderMarkupStore(accountDirectory: account, fileID: "file:sample/notes")
        var markup = try ReaderMarkup(store: store)
        try markup.add([mark])

        let reopened = try ReaderMarkup(store: ReaderMarkupStore(accountDirectory: account, fileID: "file:sample/notes"))
        let anotherFile = try ReaderMarkup(store: ReaderMarkupStore(accountDirectory: account, fileID: "file:other"))
        let anotherAccount = try ReaderMarkup(store: ReaderMarkupStore(accountDirectory: root, fileID: "file:sample/notes"))
        #expect(reopened.marks == [mark])
        #expect(anotherFile.marks.isEmpty)
        #expect(anotherAccount.marks.isEmpty)
    }

    @Test func undoesAnEraseAndThenAHighlightGesture() throws {
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ReaderMarkupStore(accountDirectory: root, fileID: "reading")
        var markup = try ReaderMarkup(store: store)
        let first = ReaderMark.highlight(page: 0, lines: [CGRect(x: 24, y: 60, width: 80, height: 12)], color: .yellow)
        let second = ReaderMark.highlight(page: 1, lines: [CGRect(x: 24, y: 80, width: 80, height: 12)], color: .green)
        try markup.add([first, second])
        try markup.erase(first)
        #expect(markup.marks == [second])
        try markup.undo()
        #expect(markup.marks == [first, second])
        try markup.undo()
        #expect(markup.marks.isEmpty)
        #expect(try ReaderMarkup(store: store).marks.isEmpty)
        #expect(!markup.canUndo)
    }

    @Test func laysOutSavedMarksOnAnOffscreenPage() async throws {
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(component: "Reading.pdf")
        try readerFindFixture().write(to: source)
        let store = ReaderMarkupStore(accountDirectory: root, fileID: "reading")
        var saved = try ReaderMarkup(store: store)
        try saved.add([.highlight(page: 0, lines: [CGRect(x: 42, y: 520, width: 70, height: 14)], color: .yellow),
                       .note(page: 0, at: CGPoint(x: 450, y: 490), text: "Check the sample size."),
                       .note(page: 0, at: CGPoint(x: 450, y: 420), text: "Ask about the tides.")])

        let controller = PDFController(fileId: UUID().uuidString)
        let view = controller.view
        let bounds = CGRect(x: 0, y: 0, width: 540, height: 680)
        let window = unshownWindow(view, bounds.width, bounds.height, [], deferred: true)
        defer { window.contentView = nil }
        view.setPageAppearance(.light)
        await controller.load(source)
        controller.go(toPage: 0)
        view.layoutSubtreeIfNeeded()
        view.readerMarkup = controller.markup
        controller.markup.attach(source: source, store: store)
        view.layoutSubtreeIfNeeded()

        let highlight = try #require(view.subviews.compactMap { $0 as? PDFFindMarkOverlay }.first)
        #expect(highlight.rects.count == 1)
        #expect(view.bounds.intersects(try #require(highlight.rects.first)))
        let pins = view.subviews.flatMap(\.subviews).compactMap { ($0 as? NSButton)?.accessibilityLabel() }
        #expect(Set(pins) == ["Page note: Check the sample size.", "Page note: Ask about the tides."])
    }

    /// ⌘Z goes up from what has the keyboard on the page.
    @Test func undoInTheEditMenuTakesBackTheLastMark() async throws {
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(component: "Reading.pdf")
        try readerFindFixture().write(to: source)
        let controller = PDFController(fileId: UUID().uuidString)
        let view = controller.view
        let window = unshownWindow(view, 540, 680, [], deferred: true)
        defer { window.contentView = nil }
        await controller.load(source)
        view.readerMarkup = controller.markup
        controller.markup.attach(source: source, store: ReaderMarkupStore(accountDirectory: root, fileID: "reading"))
        let undo = #selector(LaerPDFView.undo(_:))
        let focused = try #require(view.documentView)
        #expect(!view.responds(to: undo), "nothing to take back")

        let page = try #require(view.document?.page(at: 0))
        view.setCurrentSelection(page.selection(for: NSRange(location: 0, length: 5)), animate: false)
        controller.markup.choose(.yellow)
        #expect(controller.markup.hasMarks)
        #expect(focused.tryToPerform(undo, with: nil))
        #expect(!controller.markup.hasMarks)
        #expect(!view.responds(to: undo))

        // Redo puts it back, saved, until another mark is made.
        let redo = #selector(LaerPDFView.redo(_:))
        let store = ReaderMarkupStore(accountDirectory: root, fileID: "reading")
        #expect(focused.tryToPerform(redo, with: nil))
        #expect(try store.read().count == 1)
        #expect(!view.responds(to: redo) && view.responds(to: undo))
        #expect(focused.tryToPerform(undo, with: nil))
        #expect(view.responds(to: redo))
        view.setCurrentSelection(page.selection(for: NSRange(location: 6, length: 5)), animate: false)
        controller.markup.choose(.green)
        #expect(!view.responds(to: redo), "a new mark leaves nothing to redo")
    }

    @Test func aFreshAttachClearsAnEarlierLoadFailure() throws {
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let broken = ReaderMarkupStore(accountDirectory: root, fileID: "broken")
        try saveUnreadableMarks(for: broken, in: root, fileID: "broken")
        let good = ReaderMarkupStore(accountDirectory: root, fileID: "good")
        var saved = try ReaderMarkup(store: good)
        try saved.add([.note(page: 0, at: CGPoint(x: 40, y: 40), text: "Example note.")])

        let markup = PDFController(fileId: UUID().uuidString).markup
        markup.attach(source: root.appending(component: "Old.pdf"), store: broken)
        #expect(markup.loadFailed)
        markup.attach(source: root.appending(component: "New.pdf"), store: good)
        #expect(!markup.loadFailed)
        #expect(markup.hasMarks)
    }

    private func saveUnreadableMarks(for store: ReaderMarkupStore, in root: URL, fileID: String) throws {
        var markup = try ReaderMarkup(store: store)
        try markup.add([.note(page: 0, at: .zero, text: "x")])
        let folder = root.appending(component: "ReaderMarkup", directoryHint: .isDirectory)
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            try Data("not json".utf8).write(to: file)
        }
    }

    @Test func exportsAnAnnotatedPDFWithoutChangingTheDownload() throws {
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(component: "Reading.pdf")
        let original = readerFindFixture()
        try original.write(to: source)
        let marks: [ReaderMark] = [
            .highlight(page: 0, lines: [CGRect(x: 34, y: 68, width: 82, height: 13)], color: .blue),
            .note(page: 0, at: CGPoint(x: 440, y: 420), text: "Review this method.")
        ]

        let bytes = try ReaderMark.annotatedPDF(from: source, marks: marks, rotations: [90, 0])
        let exported = try #require(PDFDocument(data: bytes))
        let page = try #require(exported.page(at: 0))
        #expect(page.rotation == 90)
        #expect(page.annotations.contains { $0.type == "Highlight" })
        #expect(page.annotations.contains { $0.type == "Text" && $0.contents == "Review this method." })
        #expect(try Data(contentsOf: source) == original)
    }

    /// The file on disk still asks for its password, and so does what is exported. More than once: PDFKit shared the
    /// first copy's marks with the open file only sometimes, the later ones' nearly always.
    @Test(arguments: [false, true, false, true]) func exportsAnAnnotatedPDFThatNeededAPassword(dark: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(component: "Locked.pdf"), destination = root.appending(component: "Annotated.pdf")
        let plain = try #require(PDFDocument(data: readerFindFixture(pages: 2)))
        try #require(plain.write(to: source, withOptions: [.userPasswordOption: "tide", .ownerPasswordOption: "tide"]))
        let controller = PDFController(fileId: UUID().uuidString)
        await controller.load(source)
        let open = try #require(controller.view.document)
        try #require(open.unlock(withPassword: "tide"))
        let citation = PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 40, height: 10), forType: .link, withProperties: nil)
        citation.url = URL(string: "laer-reading://synthetic")
        open.page(at: 0)?.addAnnotation(citation)
        try #require(open as? LaerPDFDocument).pageStyle.isDark = dark

        await FileExport.annotatedPDF(from: source, unlocked: UnlockedPDFCopy(of: open, source: source),
                                      marks: [.note(page: 1, at: CGPoint(x: 40, y: 42), text: "Review this method.")],
                                      rotations: [90, 0], to: destination)
        let exported = try #require(PDFDocument(url: destination))
        #expect(exported.isLocked, "the password was taken off")
        #expect(exported.unlock(withPassword: "tide"))
        #expect(exported.pageCount == 2 && exported.page(at: 0)?.rotation == 90)
        #expect(exported.page(at: 0)?.string == plain.page(at: 0)?.string)
        #expect(exported.page(at: 0)?.annotations.contains { $0.type == "Link" } == false)
        #expect(exported.page(at: 1)?.annotations.contains { $0.contents == "Review this method." } == true)
        let image = try #require(exported.page(at: 0)?.thumbnail(of: CGSize(width: 60, height: 60), for: .mediaBox).tiffRepresentation)
        let corner = try #require(NSBitmapImageRep(data: image)?.colorAt(x: 3, y: 3)?.usingColorSpace(.sRGB))
        #expect(corner.brightnessComponent > 0.95, "the paper is not white")
        #expect(open.page(at: 1)?.annotations.isEmpty == true && open.page(at: 0)?.annotations.count == 1, "the open file was changed")
        #expect(open.page(at: 0)?.rotation == 0)
    }

    /// Turned pages of a file that needed a password leave with the turn and the password, without the links to a plan's
    /// readings, which only Laer can follow.
    @Test func exportsTurnedPagesThatNeededAPasswordWithoutLaersLinks() async throws {
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(component: "Locked.pdf"), destination = root.appending(component: "Turned.pdf")
        let plain = try #require(PDFDocument(data: readerFindFixture(pages: 2)))
        try #require(plain.write(to: source, withOptions: [.userPasswordOption: "tide", .ownerPasswordOption: "tide"]))
        let controller = PDFController(fileId: UUID().uuidString)
        await controller.load(source)
        let open = try #require(controller.view.document)
        try #require(open.unlock(withPassword: "tide"))
        let citation = PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 40, height: 10), forType: .link, withProperties: nil)
        citation.url = URL(string: "laer-reading://synthetic")
        open.page(at: 0)?.addAnnotation(citation)
        open.page(at: 1)?.rotation = 90

        await FileExport.write(open, from: source, to: destination)
        let exported = try #require(PDFDocument(url: destination))
        #expect(exported.isLocked, "the password was taken off")
        #expect(exported.unlock(withPassword: "tide"))
        #expect(exported.pageCount == 2 && exported.page(at: 0)?.rotation == 0 && exported.page(at: 1)?.rotation == 90)
        #expect(exported.page(at: 0)?.string == plain.page(at: 0)?.string)
        #expect(exported.page(at: 0)?.annotations.contains { $0.type == "Link" } == false)
        #expect(open.page(at: 0)?.annotations.count == 1, "the open file was changed")
    }

    @Test func layoutMarksOnlyTransformsVisiblePagesAndUpdatesOnScroll() async throws {
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(component: "Long.pdf")
        try readerFindFixture(pages: 120).write(to: source)
        let store = ReaderMarkupStore(accountDirectory: root, fileID: "long")
        var seeded = try ReaderMarkup(store: store)
        let marks: [ReaderMark] = (0..<100).map { page in
            let ink: ReaderMark.Ink = page == 50 ? .green : .yellow
            let rect = page == 0
                ? CGRect(x: 42, y: 24, width: 120, height: 14)
                : CGRect(x: 42, y: 520, width: 120, height: 14)
            return .highlight(page: page, lines: [rect], color: ink)
        }
        try seeded.add(marks)

        let controller = PDFController(fileId: UUID().uuidString)
        let view = controller.view
        let bounds = CGRect(x: 0, y: 0, width: 540, height: 680)
        let window = unshownWindow(view, bounds.width, bounds.height, [])
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        view.setPageAppearance(.light)
        await controller.load(source)
        view.readerMarkup = controller.markup
        controller.markup.attach(source: source, store: store)
        controller.go(toPage: 10)
        view.layoutSubtreeIfNeeded()

        /// Whether the highlight of this very page is drawn where the page is, inside the view.
        func showsMark(ofPage index: Int) throws -> Bool {
            let page = try #require(view.document?.page(at: index))
            guard case let .highlight(lines, _) = marks[index].content else { return false }
            let expected = try #require(lines.first).applying(view.transform(from: page))
            try #require(view.bounds.intersects(expected), "Page \(index)'s mark should be inside the view")
            return view.subviews.compactMap { $0 as? PDFFindMarkOverlay }.contains { overlay in
                overlay.rects.contains { rect in
                    let shown = view.convert(rect, from: overlay)
                    return abs(shown.midX - expected.midX) < 1 && abs(shown.midY - expected.midY) < 1
                }
            }
        }

        let beforeAt10 = controller.markup.layoutTransformCount
        controller.markup.layoutMarks()
        let transformsAt10 = controller.markup.layoutTransformCount - beforeAt10
        #expect(transformsAt10 > 0)
        #expect(transformsAt10 <= 6)

        // Scrolling to page 50 must show page 50's green highlight immediately while staying bounded.
        controller.go(toPage: 50)
        view.layoutSubtreeIfNeeded()
        let beforeAt50 = controller.markup.layoutTransformCount
        controller.markup.layoutMarks()
        #expect(controller.markup.layoutTransformCount - beforeAt50 <= 6)
        #expect(try showsMark(ofPage: 50))

        // Scrolling into unmarked pages must clear all highlight overlays (no stale rects lingering).
        controller.go(toPage: 110)
        view.layoutSubtreeIfNeeded()
        controller.markup.layoutMarks()
        #expect(view.subviews.compactMap { $0 as? PDFFindMarkOverlay }.isEmpty)

        /// Scrolls until `peek` points of the first page show at the view's top edge, above the second page.
        func showFirstPage(peek: CGFloat) throws {
            let scroll = try #require(view.documentScrollView)
            let page = try #require(view.document?.page(at: 0))
            let clip = scroll.contentView
            let dy = view.bounds.maxY - peek - view.convert(page.bounds(for: view.displayBox), from: page).minY
            let delta = abs(clip.convert(CGSize(width: 0, height: 1), from: view).height) * dy
            var origin = clip.bounds.origin
            origin.y += view.documentView?.isFlipped == true ? delta : -delta
            clip.scroll(to: origin)
            scroll.reflectScrolledClipView(clip)
            view.layoutSubtreeIfNeeded()
            controller.markup.layoutMarks()
        }
        view.topContentInset = 64
        controller.go(toPage: 1)
        view.layoutSubtreeIfNeeded()
        // With a sliver of the first page in view, PDFKit's visiblePages leaves out the second, which fills the view.
        try showFirstPage(peek: 2)
        #expect(try showsMark(ofPage: 1))
        // A page that shows only under the top controls keeps its mark.
        try showFirstPage(peek: 48)
        #expect(try showsMark(ofPage: 0))
    }

    /// PDFKit gives the pages it does not show the place of the one it does.
    @Test(arguments: [PDFDisplayMode.singlePage, .twoUp]) func marksStayOnTheirOwnPageWithoutContinuousScrolling(_ mode: PDFDisplayMode) async throws {
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(component: "Reading.pdf")
        try readerFindFixture(pages: 8).write(to: source)
        let store = ReaderMarkupStore(accountDirectory: root, fileID: "reading")
        var saved = try ReaderMarkup(store: store)
        try saved.add([.highlight(page: 2, lines: [CGRect(x: 42, y: 520, width: 70, height: 14)], color: .yellow)])
        let controller = PDFController(fileId: UUID().uuidString)
        let view = controller.view
        let window = unshownWindow(view, 540, 680, [])
        defer { window.contentView = nil }
        await controller.load(source)
        view.displayMode = mode
        view.readerMarkup = controller.markup
        controller.markup.attach(source: source, store: store)
        func marks(onPage index: Int) -> Int {
            controller.go(toPage: index)
            view.layoutSubtreeIfNeeded()
            controller.markup.layoutMarks()
            return view.subviews.compactMap { $0 as? PDFFindMarkOverlay }.reduce(0) { $0 + $1.rects.count }
        }
        #expect(marks(onPage: 0) == 0)
        #expect(marks(onPage: 2) == 1)
        #expect(marks(onPage: 4) == 0)
    }

    /// Turning the page in Single Page moved nothing on the way that places the marks, so page 1 came back without them.
    /// It shows with pages of one size only: for a page of another shape PDFKit lays out again.
    @Test(arguments: [PDFDisplayMode.singlePage, .twoUp], [false, true])
    func marksComeBackWithTheirPage(_ mode: PDFDisplayMode, besideATurnedPage: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(component: "Reading.pdf")
        try readerFindFixture(pages: 8).write(to: source)
        let store = ReaderMarkupStore(accountDirectory: root, fileID: "reading")
        var saved = try ReaderMarkup(store: store)
        try saved.add([
            .highlight(page: 0, lines: [CGRect(x: 42, y: 520, width: 70, height: 14)], color: .yellow),
            .note(page: 0, at: CGPoint(x: 200, y: 400), text: "Look here"),
        ])
        let controller = PDFController(fileId: UUID().uuidString)
        let view = controller.view
        let window = unshownWindow(view, 540, 680, [])
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        await controller.load(source)
        view.displayMode = mode
        view.readerMarkup = controller.markup
        controller.markup.attach(source: source, store: store)
        if besideATurnedPage { try #require(view.document?.page(at: mode == .twoUp ? 2 : 1)).rotation = 90 }
        view.layoutSubtreeIfNeeded()
        func strayBy() throws -> CGFloat {
            let page = try #require(view.document?.page(at: 0))
            let wanted = CGRect(x: 42, y: 520, width: 70, height: 14).applying(view.transform(from: page))
            let overlay = try #require(view.subviews.compactMap { $0 as? PDFFindMarkOverlay }.first { !$0.rects.isEmpty })
            let drawn = view.convert(try #require(overlay.rects.first), from: overlay)
            return max(abs(drawn.midX - wanted.midX), abs(drawn.midY - wanted.midY))
        }
        func shown() -> [Int] {
            [view.subviews.compactMap { $0 as? PDFFindMarkOverlay }.reduce(0) { $0 + $1.rects.count },
             view.views(NSButton.self).filter { $0.accessibilityLabel()?.contains("Look here") == true }.count]
        }
        await waitUntil { shown() == [1, 1] }
        try #require(shown() == [1, 1])
        for turn in 1...3 {
            view.goToNextPage(nil)
            await waitUntil(timeout: .seconds(2)) { shown() == [0, 0] }
            #expect(shown() == [0, 0], "turn \(turn): page 1's marks stand on the next page")
            view.goToPreviousPage(nil)
            await waitUntil(timeout: .seconds(2)) { shown() == [1, 1] }
            #expect(shown() == [1, 1], "turn \(turn): page 1 came back without its marks")
            #expect(try strayBy() < 1, "turn \(turn): the highlight is not on its words")
        }
    }

    /// PDFKit's answer for such a page is the largest number there is, and counting on from it ended Laer.
    @Test func aPageTakenOutOfTheDocumentHasNoNumber() throws {
        let document = try #require(PDFDocument(data: readerFindFixture(pages: 3)))
        let page = try #require(document.page(at: 2))
        #expect(document.number(of: page) == 2)
        document.removePage(at: 2)
        #expect(document.number(of: page) == nil)
    }

    // MARK: Highlighter

    /// The page with its tools open, in a window on screen (all but see-through) so PDFKit follows a drag.
    private func withOpenTools(_ body: (LaerPDFView, ReaderPDFMarkup, () throws -> [ReaderMark]) throws -> Void) throws {
        let url = try writeFindFixturePDF(pages: 2)
        let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: root) }
        let view = LaerPDFView(frame: CGRect(x: 0, y: 0, width: 600, height: 700))
        view.document = LaerPDFDocument(data: try Data(contentsOf: url))
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0.02
        window.ignoresMouseEvents = true
        window.contentView = view
        window.orderBack(nil)
        defer { window.contentView = nil; window.close() }
        view.layoutSubtreeIfNeeded()
        let markup = ReaderPDFMarkup(view: view)
        view.readerMarkup = markup
        let store = ReaderMarkupStore(accountDirectory: root, fileID: "drag")
        markup.attach(source: url, store: store)
        markup.toggle()
        try body(view, markup, store.read)
    }

    /// Presses at one letter of the first page, drags to another and lets go.
    private func drag(in view: LaerPDFView, from: Int, to: Int) throws {
        let page = try #require(view.document?.page(at: 0)), window = try #require(view.window)
        // PDFKit puts a letter the page doesn't have in the page's corner. A press there marks something only when the
        // window touches the bottom of the screen, because the page then scrolls under it.
        try #require(max(from, to) < page.numberOfCharacters, "the page has no such letter")
        func event(_ type: NSEvent.EventType, _ letter: Int) throws -> NSEvent {
            let box = page.characterBounds(at: letter)
            let place = view.convert(view.convert(CGPoint(x: box.midX, y: box.midY), from: page), to: nil)
            return try NSEvent.mouse(type, at: place, in: window)
        }
        // PDFKit reads the rest of a drag from the queue until the button is up, so all of it waits there.
        for letter in [from + 2, (from + to) / 2, to] { NSApp.postEvent(try event(.leftMouseDragged, letter), atStart: false) }
        for _ in 0..<3 { NSApp.postEvent(try event(.leftMouseUp, to), atStart: false) }
        window.sendEvent(try event(.leftMouseDown, from))
        // A release left over would end the next drag as it starts.
        NSApp.discardEvents(matching: [.leftMouseDragged, .leftMouseUp], before: nil)
    }

    private func select(in view: LaerPDFView, _ range: NSRange) throws {
        view.setCurrentSelection(try #require(view.document?.page(at: 0)?.selection(for: range)), animate: false)
    }

    /// While a colour shows as chosen, dragging over text marks it in that colour. With the pointer chosen no colour
    /// shows as chosen, and a drag selects text to copy.
    @Test(.timeLimit(.minutes(1))) func draggingMarksOnlyWhileAColourShowsAsChosen() throws {
        try withOpenTools { view, markup, saved in
            #expect(!ReaderMark.Ink.allCases.contains(where: markup.isChosen))
            try drag(in: view, from: 0, to: 11)
            let selected = view.currentSelection?.string
            #expect(selected?.isEmpty == false, "the drag selected nothing")
            #expect(!markup.hasMarks)

            // Choosing a colour marks what was selected, and stays chosen for the next drags.
            markup.choose(.green)
            #expect(ReaderMark.Ink.allCases.filter(markup.isChosen) == [.green])
            #expect(try saved().count == 1)
            try drag(in: view, from: 20, to: 31)
            markup.choose(.blue)
            #expect(try saved().count == 2, "with nothing selected, choosing a colour marks nothing")
            try drag(in: view, from: 33, to: 38)
            #expect(view.currentSelection == nil)
            let colours = try saved().compactMap { mark -> ReaderMark.Ink? in
                if case let .highlight(_, colour) = mark.content { colour } else { nil }
            }
            #expect(colours == [.green, .green, .blue])

            markup.select(.select)
            #expect(!ReaderMark.Ink.allCases.contains(where: markup.isChosen))
            try drag(in: view, from: 0, to: 11)
            #expect(view.currentSelection?.string == selected)
            #expect(try saved().count == 3)
        }
    }

    /// The marker button marks the selection and leaves the pointer chosen, as before.
    @Test func theMarkerButtonMarksTheSelection() throws {
        try withOpenTools { view, markup, saved in
            try select(in: view, NSRange(location: 0, length: 12))
            markup.highlightSelection()
            #expect(try saved().count == 1)
            #expect(markup.tool == .select)
        }
    }
}
