import AppKit
import PDFKit
import Testing
@testable import Laer

@MainActor
struct ReaderMarkupTests {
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
                       .note(page: 0, at: CGPoint(x: 450, y: 490), text: "Check the sample size.")])

        let controller = PDFController(fileId: UUID().uuidString)
        let view = controller.view
        let bounds = CGRect(x: 0, y: 0, width: 540, height: 680)
        let window = NSWindow(contentRect: bounds, styleMask: [], backing: .buffered, defer: true)
        window.contentView = view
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
        #expect(view.subviews.flatMap(\.subviews).contains { ($0 as? NSButton)?.accessibilityLabel() == "Open page note" })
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
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 540, height: 680), styleMask: [], backing: .buffered, defer: true)
        window.contentView = view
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
        let window = NSWindow(contentRect: bounds, styleMask: [], backing: .buffered, defer: false)
        window.contentView = view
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
        func event(_ type: NSEvent.EventType, _ letter: Int) throws -> NSEvent {
            let box = page.characterBounds(at: letter)
            let place = view.convert(view.convert(CGPoint(x: box.midX, y: box.midY), from: page), to: nil)
            return try #require(NSEvent.mouseEvent(
                with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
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
            try drag(in: view, from: 40, to: 51)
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
