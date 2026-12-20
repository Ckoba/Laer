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
}
